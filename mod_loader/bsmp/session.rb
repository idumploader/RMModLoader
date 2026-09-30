# BSMP Session — connection stages, lifecycle events and world synchronization.
module BSMP
  def self.host?; Session.role == :host && Session.state != :connecting; end
  def self.guest?; Session.role == :guest && BSMP::Runtime.client.connected?; end

  module Session
    HELLO_RETRY_INTERVAL = 30
    HANDSHAKE_GIVEUP = 1800
    AWAIT_TIMEOUT = 600
    SYNC_PRE_FRAMES = 1
    @state = :disconnected
    @role = nil
    @generation = 0
    @listeners = Hash.new { |hash, event| hash[event] = [] }
    @peers = {}
    @deferred = []

    class << self
      attr_reader :state, :role, :reason, :detail, :generation

      # Lifecycle subscriptions (local events, NOT Protocol packet IDs).
      #
      # Event          Block arguments        When it runs / state already visible
      # :state_changed new_state, old_state   After each actual state transition.
      # :connected     none                   Host lobby created / guest WELCOME;
      #                                       guest world may still be pending.
      # :leaving       reason                 Before transport closes; final sends
      #                                       are allowed, role is still available.
      # :disconnected  reason                 Transport closed, role nil, peer list
      #                                       and pending sync cleared. Once per exit.
      # :peer_joined   steam_id, nickname     Remote peer added to Session's roster.
      # :peer_left     steam_id               Remote peer removed from that roster.
      # :version_difference mod_major, mod_minor  Compatible peer with another
      #                                       release; once per successful handshake.
      # :content_difference steam_id, issue, peer_hash  Different/unverified files; once per
      #                                       accepted handshake, even without strict checking.
      # :sync_frame    none                   Before snapshot apply, during blocking
      #                                       world sync and on exit;
      #                                       UI may repaint/dispose its overlay.
      #
      # Guest: disconnected -> connecting -> synchronizing -> ready.
      # Host: disconnected -> connecting -> ready. A reload returns a guest to
      # synchronizing; any active stage can end in disconnected. role is separately
      # :host / :guest / nil. ready means the snapshot was consumed (including a
      # skipped incompatible format, preserving the existing snapshot policy).
      #
      # Exit reasons: :left, :replaced, :rejected, :kicked, :host_left,
      # :join_failed, :create_failed, :handshake_timeout. For :rejected, detail is
      # a decoded Handshake result (code, host version, diagnostic message).
      #
      # Subscribe ONCE at module load, through Bootstrap. Do not subscribe
      # scenes or per-connection objects: subscriptions survive reconnects.
      # Handlers run synchronously and must not wait/yield or depend on another
      # subscriber's cleanup order. A StandardError is logged; others still run.
      # Clear feature state immediately; defer scene transitions to the next safe
      # Scene_Base update. Deferred work survives disconnect so cleanup can finish.
      #
      #   Session.on(:disconnected) { |reason| MyFeature.reset }
      #   Session.on(:peer_left) { |id| MyFeature.cancel_sender(id) }
      #   Session.on(:disconnected) { Session.defer { MyFeature.close_scene } }
      #
      # Session.peer_count reflects the new membership BEFORE peer notifications;
      # Players sprites/roster may not yet have processed the same event.
      # Long-lived waits capture generation and stop if it changes on reconnect.
      def on(event, &block)
        @listeners[event] << block
      end

      def emit(event, *args)
        @listeners[event].each do |listener|
          begin
            listener.call(*args)
          rescue StandardError => error
            BSMP.log("[Session] #{event}: #{error.class}: #{error.message}\n")
          end
        end
      end

      def transition(state)
        return if @state == state
        previous = @state
        @state = state
        emit(:state_changed, state, previous)
      end

      # Scene changes and window disposal requested by callbacks run on a scene update.
      def defer(&block)
        @deferred << block
      end

      def flush_deferred
        work, @deferred = @deferred, []
        work.each do |block|
          begin
            block.call
          rescue StandardError => error
            BSMP.log("[Session] deferred: #{error.class}: #{error.message}\n")
          end
        end
      end

      def peer_count; @peers.size; end
      def peer_ids; @peers.keys; end

      def local_id
        BSMP.host? ? Runtime.server.server_user_id : @local_id
      end

      def peer_joined(id, nickname)
        return if @peers.key?(id)
        @peers[id] = true
        emit(:peer_joined, id, nickname)
      end

      def peer_left(id)
        return unless @peers.delete(id)
        emit(:peer_left, id)
      end

      def prepare(role)
        disconnect(:replaced) unless @state == :disconnected
        @generation += 1
        @role, @reason, @detail = role, nil, nil
        @local_id = nil
        @hello_sent = @accepted = @announced = @world_synced = false
        @pending_world = nil
        @awaiting_world = false
        @handshake_frames = @await_frames = @sync_delay = 0
        @peers.clear
        transition(:connecting)
      end

      def join(lobby_id)
        prepare(:guest)
        @requested_lobby = lobby_id
        BSMP::Runtime.client.open_lobby(lobby_id)
      rescue StandardError
        disconnect(:join_failed)
        raise
      end

      def host(lobby_type, max_players)
        prepare(:host)
        BSMP::Runtime.server.open_lobby(lobby_type, max_players)
      rescue StandardError
        disconnect(:create_failed)
        raise
      end

      def expecting_lobby?(role, lobby_id = nil)
        @state == :connecting && @role == role &&
          (role == :host || @requested_lobby == lobby_id) && !@hello_sent
      end

      def host_created
        transition(:ready)
        emit(:connected)
      end

      def lobby_entered
        @hello_sent = true
        send_hello
      end

      def send_hello
        BSMP::Runtime.client.send_packet(BasicNetworkPacket.new(Protocol::HANDSHAKE_HELLO, 0, Handshake.hello))
      end

      def accepted(data)
        return if @role != :guest || @accepted
        peer = Handshake::Welcome.decode(data)
        return unless peer
        result = Handshake.validate_host(peer)
        return disconnect(:rejected, result) unless result[:accepted]
        # The transport authenticates this peer's Steam ID on the host. The
        # native Ruby API has no local-ID getter, so WELCOME returns that ID.
        @local_id = peer[:identity]
        @accepted = true
        transition(:synchronizing)
        emit(:connected)
        report_peer_version(peer)
        report_peer_content(peer, Runtime.client.server_user_id)
        announce
      end

      def report_peer_version(peer)
        return unless Handshake.mod_version_differs?(peer)
        BSMP.debug_log do
          "Compatible BSMP releases: peer #{peer[:mod_major]}.#{peer[:mod_minor]}, " +
            "local #{BSMP::VERSION}, protocol #{Protocol::PROTOCOL_VERSION}"
        end
        emit(:version_difference, peer[:mod_major], peer[:mod_minor])
      end

      def report_peer_content(peer, id)
        issue = Handshake.content_issue(peer)
        return unless issue
        BSMP.log("[Handshake] Content #{issue} with #{id}: local=#{Handshake.data_hash.inspect}, peer=#{peer[:data_hash].inspect}; connection accepted")
        emit(:content_difference, id, issue, peer[:data_hash])
      end

      def announce
        return unless @accepted
        @announced = BSMP::Runtime.client.update_player_data unless @announced
      end

      def disconnect(reason = :left, detail = nil)
        return false if @state == :disconnected || @closing
        @closing = true
        @reason, @detail = reason, detail
        # Subscribers can send final messages while the transport is still open.
        emit(:leaving, reason)
        [BSMP::Runtime.client, BSMP::Runtime.server].each do |transport|
          begin
            transport.close_lobby
          rescue StandardError => error
            BSMP.log("[Session] close: #{error.class}: #{error.message}\n")
          end
        end
        @role = nil
        @local_id = nil
        @hello_sent = @accepted = @announced = @world_synced = false
        @pending_world = nil
        @awaiting_world = false
        @requested_lobby = nil
        @peers.clear
        transition(:disconnected)
        emit(:disconnected, reason)
        true
      ensure
        @closing = false if @state == :disconnected
      end

      def update
        return unless @role == :guest && BSMP::Runtime.client.connected?
        unless @accepted
          @handshake_frames += 1
          return disconnect(:handshake_timeout) if @handshake_frames >= HANDSHAKE_GIVEUP
          send_hello if @handshake_frames % HELLO_RETRY_INTERVAL == 0
          return
        end
        announce
        if @awaiting_world
          @await_frames -= 1
          @awaiting_world = false if @await_frames <= 0
        end
        request_world if @announced && !@world_synced && !syncing?
        apply_pending_world
      end

      def request_world
        return unless @role == :guest && BSMP::Runtime.client.connected?
        @world_synced = false
        @awaiting_world = true
        @await_frames = AWAIT_TIMEOUT
        transition(:synchronizing) if @accepted
        BSMP::Runtime.client.send_packet(BasicNetworkPacket.new(Protocol::WORLD_REQUEST, 0, ""))
      end

      def receive_world(data)
        return unless @role == :guest && @accepted
        @pending_world = data
        @sync_delay = SYNC_PRE_FRAMES
        transition(:synchronizing)
      end

      def syncing?
        @awaiting_world || !@pending_world.nil?
      end

      def apply_pending_world
        return unless @pending_world && WorldSnapshot.ready?
        if @sync_delay > 0
          @sync_delay -= 1
          # Several network pumps may run before Scene_Base paints its overlay.
          # Present it now, before the next pump can begin the blocking load.
          emit(:sync_frame)
          Graphics.update
          return
        end
        applied = WorldSnapshot.load(@pending_world)
        BSMP.debug_log { "World snapshot #{applied ? 'applied' : 'skipped'} (#{@pending_world.bytesize} B)" }
        @pending_world = nil
        @awaiting_world = false
        @world_synced = true
        transition(:ready)
      end

      # Validate a guest's HELLO and either onboard it (WELCOME + world snapshot +
      # normal join) or reject it with a reason. Never relayed to other clients.
      def handle_hello(user_id, packet)
        server = BSMP::Runtime.server
        peer = Handshake.parse(packet.data)
        return unless peer
        if server.banned?(user_id)
          result = Handshake.reject(:kicked, 'kicked')
        else
          result = Handshake.validate(peer)
        end
        unless result[:accepted]
          BSMP.debug_log { "Rejecting #{user_id}: #{result[:code]} (#{result[:message]})" }
          payload = Handshake::Rejection.encode(result, peer[:reject_format])
          server.send_control(user_id, Protocol::HANDSHAKE_REJECT, payload)
          return
        end
        BSMP.debug_log { "Accepting #{user_id}" }
        server.send_control(user_id, Protocol::HANDSHAKE_WELCOME, Handshake::Welcome.encode(user_id))
        existing = server.find_client(user_id)
        if existing
          # Re-HELLO from an already-onboarded guest: its earlier WELCOME or our join
          # data was lost (or arrived before it finished loading). Re-push the host's
          # presence so it can complete — but DON'T re-announce the join to everyone
          # or re-send the world (the guest pulls that via WORLD_REQUEST; re-applying
          # a snapshot mid-play would stomp its live state).
          server.send_joined_data_to_client(existing)
        else
          send_world(user_id)
          # Admit last: registers the client, announces the join to everyone and
          # pushes the host's own player data to the newcomer.
          server.add_client(ServerClient.new(user_id, server.channel_id))
          report_peer_version(peer)
          report_peer_content(peer, user_id)
        end
      end

      def send_world(user_id)
        return unless WorldSnapshot.ready?
        blob = WorldSnapshot.dump
        BSMP::Runtime.server.send_control(user_id, Protocol::WORLD_SNAPSHOT, blob)
        BSMP.debug_log { "Sent world snapshot to #{user_id} (#{blob.bytesize} B raw)" }
      end

      # DataManager calls this before the newly loaded map can be displayed.
      def sync_world_blocking
        return unless @role == :guest && BSMP::Runtime.client.connected?
        @pending_world = nil # a snapshot from before this load must not win the race
        request_world
        guard = 0
        while syncing? && @role == :guest && guard < AWAIT_TIMEOUT
          Runtime.net_pump
          emit(:sync_frame)
          Graphics.update
          guard += 1
        end
      ensure
        @awaiting_world = false
        emit(:sync_frame)
      end
    end
  end
end

# Session control never enters the ordinary relay path.
BSMP::Events.register(BSMP::Protocol::HANDSHAKE_HELLO,
  :admission => :handshake,
  :server => proc { |packet| BSMP::Session.handle_hello(packet.from_id, packet) })
BSMP::Events.register(BSMP::Protocol::HANDSHAKE_WELCOME,
  :client => proc { |packet| BSMP::Session.accepted(packet.data) })
BSMP::Events.register(BSMP::Protocol::HANDSHAKE_REJECT,
  :client => proc { |packet|
    BSMP::Session.disconnect(:rejected, BSMP::Handshake::Rejection.decode(packet.data))
  })
BSMP::Events.register(BSMP::Protocol::WORLD_SNAPSHOT,
  :client => proc { |packet| BSMP::Session.receive_world(packet.data) })
BSMP::Events.register(BSMP::Protocol::WORLD_REQUEST,
  :server => proc { |packet| BSMP::Session.send_world(packet.from_id) })
BSMP::Events.register(BSMP::Protocol::KICK,
  :client => proc { |packet| BSMP::Session.disconnect(:kicked) })
