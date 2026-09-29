# BSMP Session — connection stages, lifecycle events and world synchronization.
module BSMP
  def self.host?; Session.role == :host && Session.state != :connecting; end
  def self.guest?; Session.role == :guest && BSMP::Runtime.client.connected?; end

  # Handshake payloads + validation. The HELLO is a small ';'-delimited string the
  # guest sends right after entering the lobby; the host validates it (mutual
  # version acceptance + game + content hash) and answers WELCOME (+ world snapshot)
  # or REJECT. See spec section 4.
  module Handshake

    DELIM = ';'

    # Our HELLO: own version, the peer-version range we accept, game title, and a
    # local fingerprint of the gameplay database.
    def self.hello
      [
        Protocol::MAJOR_VERSION,
        Protocol::MINOR_VERSION,
        Protocol::ACCEPTED_MINOR_MIN,
        Protocol::ACCEPTED_MINOR_MAX,
        game_title,
        data_hash,
      ].join(DELIM)
    end

    def self.parse(data)
      a = data.dup.force_encoding("UTF-8").split(DELIM)
      {
        :major      => a[0].to_i,
        :minor      => a[1].to_i,
        :accept_min => a[2].to_i,
        :accept_max => a[3].to_i,
        :game_title => a[4].to_s,
        :data_hash  => a[5].to_i,
      }
    end

    # => [accepted(bool), reason(String)]
    def self.validate(peer)
      if peer[:major] != Protocol::MAJOR_VERSION
        return [false, "protocol major #{peer[:major]} != #{Protocol::MAJOR_VERSION}"]
      end
      # Mutual MINOR acceptance: peer must accept our minor AND we must accept theirs.
      peer_accepts_us = peer[:accept_min] <= Protocol::MINOR_VERSION && Protocol::MINOR_VERSION <= peer[:accept_max]
      we_accept_peer  = Protocol::ACCEPTED_MINOR_MIN <= peer[:minor] && peer[:minor] <= Protocol::ACCEPTED_MINOR_MAX
      if not (peer_accepts_us and we_accept_peer)
        return [false, "minor #{peer[:minor]} not mutually accepted (ours #{Protocol::MINOR_VERSION})"]
      end
      if peer[:major] != Protocol::MAJOR_VERSION || peer[:minor] != Protocol::MINOR_VERSION
        BSMP.debug_log { "BSMP handshake: minor differs (peer #{peer[:major]}.#{peer[:minor]}, us #{Protocol::MAJOR_VERSION}.#{Protocol::MINOR_VERSION}) but mutually accepted" }
      end
      if BSMP.settings.check_game and peer[:game_title] != game_title
        return [false, "different game (peer '#{peer[:game_title]}' vs '#{game_title}')"]
      end
      if BSMP.settings.check_data_hash and peer[:data_hash] != data_hash
        return [false, "content/mod mismatch (data hash)"]
      end
      [true, "ok"]
    end

    def self.game_title
      $data_system ? $data_system.game_title.to_s : ""
    end

    # crc32 of a local Marshal.dump of the gameplay-relevant database. Marshal is
    # used ONLY locally here (never load()ed from a peer); the wire carries just the
    # resulting integer. Cached — the database is constant for the session.
    def self.data_hash
      # NOT cached: some games (incl. BS2) patch $data_* at runtime on save-load /
      # new-game, so the fingerprint changes with game state. Caching it would make
      # a stale (e.g. title-screen) hash sticky and wrongly reject a later in-game
      # join.
      Zlib.crc32(Marshal.dump([
        $data_actors, $data_classes, $data_skills, $data_items,
        $data_weapons, $data_armors, $data_enemies, $data_troops,
        $data_states, $data_system, $data_common_events,
      ]))
    end

  end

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
      # :join_failed, :create_failed, :handshake_timeout. Rejection text is detail.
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

      def accepted(identity)
        return if @role != :guest || @accepted
        return unless identity =~ /\A[1-9]\d{0,19}\z/
        # The transport authenticates this peer's Steam ID on the host. The
        # native Ruby API has no local-ID getter, so WELCOME returns that ID.
        @local_id = identity.to_i
        @accepted = true
        transition(:synchronizing)
        emit(:connected)
        announce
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
        if server.banned?(user_id)
          BSMP.debug_log { "Rejecting kicked #{user_id}" }
          server.send_control(user_id, Protocol::HANDSHAKE_REJECT, "kicked")
          return
        end
        peer = Handshake.parse(packet.data)
        ok, reason = Handshake.validate(peer)
        if not ok
          BSMP.debug_log { "Rejecting #{user_id}: #{reason}" }
          server.send_control(user_id, Protocol::HANDSHAKE_REJECT, reason)
          return
        end
        BSMP.debug_log { "Accepting #{user_id}" }
        server.send_control(user_id, Protocol::HANDSHAKE_WELCOME, user_id.to_s)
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
  :client => proc { |packet| BSMP::Session.disconnect(:rejected, packet.data) })
BSMP::Events.register(BSMP::Protocol::WORLD_SNAPSHOT,
  :client => proc { |packet| BSMP::Session.receive_world(packet.data) })
BSMP::Events.register(BSMP::Protocol::WORLD_REQUEST,
  :server => proc { |packet| BSMP::Session.send_world(packet.from_id) })
BSMP::Events.register(BSMP::Protocol::KICK,
  :client => proc { |packet| BSMP::Session.disconnect(:kicked) })
