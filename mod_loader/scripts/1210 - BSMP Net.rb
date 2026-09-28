#==============================================================================
# BSMP Net — part 2/5: lobby + transport. Client (joins a lobby, sends/reads on
# its channel), Server (owns the lobby, relays packets between clients) and the
# ServerClient record. See 1200 - BSMP Core.rb.
#==============================================================================

$imported ||= {}
if not $imported["IDL-BSMP-Net"]
$imported["IDL-BSMP-Net"] = "1.0"

if defined?(BSMP)

module BSMP

  class Callback

    def initialize(callback, method)
      @callback = callback
      @method = method
      @listener = nil
    end

    def on(listener)
      @listener = listener
    end

    def call(args)
      @method.call(*args)
      @listener.call
    end

  end

  # --- network role ---------------------------------------------------------

  def self.host?
    $bsmp_server and $bsmp_server.running?
  end

  def self.guest?
    $bsmp_client and $bsmp_client.connected? and not host?
  end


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

  class Client

    attr_reader :lobby_id
    attr_reader :server_user_id
    attr_accessor :channel_id
    attr_accessor :read_channel_id

    def initialize
      @lobby_joined_callresult = SteamCCallResult.new(Protocol::CALL_RESULT_LOBBY_JOINED)
      @lobby_joined_callresult.register(self, :on_lobby_enter)
      @lobby_join_requested_callback = SteamCCallback.new(Protocol::CALLBACK_JOIN_REQUESTED, self, :on_lobby_join_requested)
      @lobby_chat_update_callback = SteamCCallback.new(Protocol::CALLBACK_LOBBY_CHAT_UPDATE, self, :on_lobby_chat_update)

      @channel_id = 0
      @read_channel_id = 0
      @server_user_id = nil
      @max_read_packets = 10
      @handshake_state = :idle # :idle -> :hello_sent -> :accepted / :rejected
      @handshake_frames = 0    # frames since the HELLO was (re)sent; drives retry/giveup
      @world_synced = false    # set once we've actually applied a host world snapshot
      @pending_world = nil     # host snapshot awaiting a moment when we're in-game
      @awaiting_world = false  # WORLD_REQUEST sent, snapshot not yet back (drives the sync overlay)
      @await_frames = 0        # timeout so a lost request doesn't pin the overlay forever
      @sync_delay = 0          # frames to hold before the blocking apply (lets the overlay paint)
    end

    def join_lobby(lobby_id)
      SteamAPI.join_lobby(lobby_id, @lobby_joined_callresult)
    end

    def leave_lobby
      return false if not @lobby_id
      return if not SteamAPI.leave_lobby(@lobby_id)
      @lobby_id = nil
      @server_user_id = nil
      BSMP::AutorunMirror.reset if defined?(BSMP::AutorunMirror)
      @handshake_state = :idle
      @handshake_frames = 0
      @world_synced = false
      @pending_world = nil
      @awaiting_world = false # drop any in-flight sync state so the overlay hides
      $bsmp_players.clear # drop everyone's sprites when we leave the session
    end

    def send_packet(packet)
      return if not connected?
      Wire.send_framed(@server_user_id, @channel_id, packet, Protocol::SEND_FLAG_RELIABLE)
    end

    def read_packets
      return if not connected?
      SteamAPI.read_basic_packets(@read_channel_id, @max_read_packets, self, :on_packet_read)
    end

    def connected?
      return @server_user_id != nil
    end

    # Announce our full state to the host. Returns false (didn't send) until we're
    # actually in-game — a guest that joined from the title has no actor / no loaded
    # map yet. ensure_announced retries until this goes through.
    def update_player_data
      return false if not $game_player.actor
      char_packet = BasicNetworkPacket.new(Protocol::PLAYER_CHANGED_CHARACTER, 0, "#{$game_player.character_name};#{$game_player.character_index};#{$game_player.actor.name}")
      send_packet(char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_POS
      char_packet.data = "#{$game_player.x};#{$game_player.y}"
      send_packet(char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_MAP
      char_packet.data = BSMP.current_map_payload
      send_packet(char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_SPEED
      char_packet.data = "#{$game_player.move_speed}"
      send_packet(char_packet)
      true
    end

    # Per-frame upkeep after joining: announce ourselves once we load in, and
    # apply the host's world snapshot once we're actually in-game. Both are
    # retried each frame because a guest that accepted the handshake from the
    # title has no actor / no world objects yet.
    def ensure_announced
      return if not connected?
      tick_handshake
      @handshake_state = :ready if @handshake_state != :ready and update_player_data
      tick_await_timeout
      resync_world_if_missing
      apply_pending_world
    end

    # Re-send HELLO until the host acknowledges it (WELCOME or REJECT). Our packets
    # are reliable once the Steam P2P session exists, so the only droppable one is
    # the very first HELLO that opens that session — if it's lost (cold session, or
    # the host was busy in a blocking load and hadn't pumped callbacks), the
    # handshake never completes and both peers show "1 online" until a rejoin.
    # Retrying that one packet closes the race. Throttled, and capped so we stop
    # pestering a host that never answers. The host treats a duplicate HELLO
    # idempotently (re-sends WELCOME + presence), so an extra retry is harmless.
    HELLO_RETRY_INTERVAL = 30    # ~0.5s between retries
    HANDSHAKE_GIVEUP     = 1800  # ~30s waiting for WELCOME, then give up

    def tick_handshake
      return if @handshake_state != :hello_sent   # only until WELCOME/REJECT lands
      @handshake_frames += 1
      return if @handshake_frames > HANDSHAKE_GIVEUP
      resend_hello if @handshake_frames % HELLO_RETRY_INTERVAL == 0
    end

    # If we're in-game and accepted but never actually got a world (e.g. the host
    # was loading when we joined, so the initial snapshot was skipped and the
    # blocking sync timed out), ask again. Self-throttling: request_world arms
    # @awaiting_world for AWAIT_TIMEOUT, so this fires at most once per timeout.
    def resync_world_if_missing
      return if @world_synced or @awaiting_world or @pending_world
      return if @handshake_state != :ready
      request_world
    end

    # Ask the host for a fresh world snapshot, and arm the sync overlay until it
    # comes back. World adoption itself is driven by the load_game / setup_new_game
    # hooks (which call sync_world_blocking) and by the WELCOME snapshot.
    def request_world
      @awaiting_world = true
      @await_frames = AWAIT_TIMEOUT
      send_packet(BasicNetworkPacket.new(Protocol::WORLD_REQUEST, 0, ""))
    end

    # Block until the host's current world arrives and is applied, behind the
    # "Syncing game..." overlay. Called right after a save-load / new-game, BEFORE
    # the scene transitions to the map, so the map is never shown with the stale
    # save world (an overlay driven from Scene#update can't help: no scene update
    # runs during the load's Graphics.transition). Pumps Steam + our packet read +
    # Graphics each iteration so the round-trip completes and the overlay paints.
    # Bounded by AWAIT_TIMEOUT so a gone host can't hang the load.
    def sync_world_blocking
      return if not connected?
      request_world
      guard = 0
      while syncing? and guard < AWAIT_TIMEOUT
        SteamAPI.run_callbacks
        read_packets        # may set @pending_world via handle_world_snapshot
        tick_handshake      # keep retrying HELLO if the host hasn't admitted us yet
        apply_pending_world
        BSMP::UI.update_sync_overlay
        Graphics.update     # paint the overlay and pace the loop to the frame rate
        guard += 1
      end
      # Exiting on the local guard (timeout: host never answered, e.g. joined mid-load
      # before the handshake settled) leaves @awaiting_world set, so syncing? stays true
      # and the overlay never disposes. Give up cleanly so the overlay always clears.
      @awaiting_world = false
      BSMP::UI.update_sync_overlay # dispose the overlay once we're done / timed out
    end

    # Frames to hold a ready snapshot before the blocking World.load, so the sync
    # overlay paints at least one frame first instead of the load freezing on a
    # blank screen.
    SYNC_PRE_FRAMES = 1
    # Give up waiting on a requested snapshot after ~10s (host gone / dropped) so a
    # lost WORLD_REQUEST doesn't pin the overlay on screen forever.
    AWAIT_TIMEOUT = 600

    # True while we're pulling or applying the host's world — drives Sync_Window.
    def syncing?
      @awaiting_world or not @pending_world.nil?
    end

    def tick_await_timeout
      return if not @awaiting_world
      @await_frames -= 1
      @awaiting_world = false if @await_frames <= 0
    end

    # Adopt the host's world. Deferred until World.ready? so it lands AFTER any
    # DataManager.load_game (a guest joining from the menu then loading a save
    # would otherwise have the save's load() overwrite an early-applied world).
    # Re-attempted every frame from ensure_announced until we're in-game, then
    # consumed once (success, or a format-mismatch skip).
    def apply_pending_world
      return if not @pending_world
      return if not World.ready? # not in-game yet — keep pending, retry next frame
      # Hold a frame so the sync overlay is on screen before the blocking load.
      if @sync_delay > 0
        @sync_delay -= 1
        return
      end
      applied = World.load(@pending_world)
      BSMP.debug_log { "World snapshot #{applied ? 'applied' : 'skipped'} (#{@pending_world.bytesize} B)" }
      @pending_world = nil
      @awaiting_world = false
      @world_synced = true   # consumed a snapshot (applied, or skipped as incompatible);
                             # either way stop resync_world_if_missing from re-asking
    end

    private

    def on_lobby_enter(result, lobby_id, failure)
      return p "Failed to enter lobby: #{lobby_id}" if failure and result != 1
      if result != 1
        @lobby_id = nil
        return
      end

      BSMP.debug_log { "Entered lobby, result: #{result}, id: #{lobby_id}" }
      @lobby_id = lobby_id
      @server_user_id = SteamAPI.get_lobby_owner(lobby_id)

      # Don't announce ourselves yet — first do the handshake. We send player data
      # only once the host accepts and we've adopted its world (see handle_welcome).
      send_hello
    end

    def send_hello
      @handshake_state = :hello_sent
      @handshake_frames = 0
      resend_hello
    end

    # Just put a HELLO on the wire (no state change) — used by the retry, which
    # must not knock @handshake_state back to :hello_sent after WELCOME arrived.
    def resend_hello
      send_packet(BasicNetworkPacket.new(Protocol::HANDSHAKE_HELLO, 0, Handshake.hello))
    end

    def handle_welcome(packet)
      @handshake_state = :accepted
      BSMP.debug_log { "Handshake accepted by host" }
      # Announce now if we're already in-game; otherwise ensure_announced retries
      # each frame until we load in (joined from the title).
      @handshake_state = :ready if update_player_data
      # Now that we're an acknowledged guest, (re)claim our current map's ownership.
      # Covers the load-game-then-join path where Game_Map.setup ran offline and so
      # didn't send a request, and the in-game-then-join path where we never re-setup.
      # Do NOT gate on owned_map_id: the offline Game_Map.setup already set it (under the
      # then-offline role, so no MAP_OWNERSHIP_REQUEST was ever sent). on_map_setup is
      # idempotent on the same map, so this just fires the now-correct guest request.
      BSMP::World.on_map_setup($game_map.map_id) if $game_map
    end

    def handle_world_snapshot(packet)
      # Cache the blob; apply now if we're already in-game, otherwise ensure_announced
      # applies it once we load in (and so AFTER any save-load that would clobber it).
      @pending_world = packet.data
      @sync_delay = SYNC_PRE_FRAMES # paint the overlay before the blocking apply
      apply_pending_world
    end

    def handle_reject(packet)
      @handshake_state = :rejected
      p "Connection rejected by host: #{packet.data}"
      leave_lobby
    end

    # Host kicked us mid-session (point-to-point KICK). Leave the lobby cleanly; the host
    # also bans our id, so a re-join would just get REJECTed this session.
    def handle_kicked(packet)
      p "You were kicked by the host."
      leave_lobby
    end

    def on_lobby_chat_update(lobby_id, update_enum, user_id, failure)
      return if failure or not connected?
      return if update_enum <= 1 or user_id != @server_user_id
      p "Server owner left"

      leave_lobby
    end

    def on_lobby_join_requested(lobby_id, requestor_id, failure)
      return if failure
      BSMP.debug_log { "User #{requestor_id} requested to join to #{lobby_id}" }
      join_lobby(lobby_id)
    end

    def on_packet_read(user_id, packet)
      # Host-relay model: ONLY the host talks to us. Every legit packet (relayed peer data,
      # WELCOME / SNAPSHOT / KICK, ownership replies) arrives with the host as the Steam-level
      # sender. Drop anything a peer P2Ps to us directly — otherwise a malicious client could
      # forge a KICK (force us out), world facts, or battle packets straight to us, bypassing
      # the host. @server_user_id is the lobby owner, set on lobby-enter before any packet.
      return unless user_id == @server_user_id
      packet.data = Wire.unpack(packet.data)
      case packet.type
      when Protocol::HANDSHAKE_WELCOME
        return handle_welcome(packet)
      when Protocol::HANDSHAKE_REJECT
        return handle_reject(packet)
      when Protocol::WORLD_SNAPSHOT
        return handle_world_snapshot(packet) # binary blob — don't log its data
      when Protocol::KICK
        return handle_kicked(packet)         # host kicked us: leave the lobby
      end
      BSMP.debug_packet_log { "Client got packet from #{packet.from_id}, type=#{packet.type}, data=#{packet.data}" }
      Events.on_packet(packet)
    end

  end

  class ServerClient

    attr_accessor :user_id
    attr_accessor :channel_id

    def initialize(user_id, channel_id)
      @user_id = user_id
      @channel_id = channel_id
    end

  end

  class Server

    attr_accessor :channel_id
    attr_reader :lobby_id
    attr_reader :server_user_id   # our OWN steam id (= lobby owner); tags host actors

    attr_accessor :clients

    def initialize
      @lobby_created_callresult = SteamCCallResult.new(Protocol::CALL_RESULT_LOBBY_CREATED)
      @lobby_created_callresult.register(self, :on_lobby_created)
      @lobby_chat_update_callback = SteamCCallback.new(Protocol::CALLBACK_LOBBY_CHAT_UPDATE, self, :on_lobby_chat_update)
      @lobby_join_requested_callback = SteamCCallback.new(Protocol::CALLBACK_JOIN_REQUESTED, self, :on_lobby_join_requested)

      @channel_id = 0
      @server_user_id = nil
      @clients = []
      @kicked = []   # steam ids kicked this session: packets ignored + REJECTed on rejoin
      @max_read_packets = 10
      @running = false
    end

    def create_lobby(lobby_type, max_players)
      return SteamAPI.create_lobby(lobby_type, max_players, @lobby_created_callresult)
    end

    def leave_lobby
      return false if not @lobby_id
      return if not SteamAPI.leave_lobby(@lobby_id)
      @lobby_id = nil
      @server_user_id = nil
      BSMP::AutorunMirror.reset if defined?(BSMP::AutorunMirror)
      @running = false
      @clients.clear
      @kicked = []   # ban-list is per lobby session
      $bsmp_players.clear
    end

    def get_lobby_owner
      return nil if not @lobby_id
      return SteamAPI.get_lobby_owner(@lobby_id)
    end

    # Our steam id (= lobby owner). SteamAPI.get_lobby_owner can briefly return nil right
    # after a lobby is created (Steam timing); a host broadcast fired in that window (e.g. a
    # parallel map event) would otherwise build a packet with a nil from_id and crash. Re-
    # resolve lazily so a later frame fills it in.
    def owner_id
      @server_user_id ||= (SteamAPI.get_lobby_owner(@lobby_id) rescue nil) if @lobby_id
      @server_user_id
    end

    def send_packet(packet)
      return if not running?
      oid = owner_id
      return unless oid.is_a?(Integer)   # owner not resolved yet -> skip (no clients yet anyway)
      packet.from_id = oid
      send_packet_to_all(packet)
    end

    def send_packet_to(client, packet)
      return if not running?
      Wire.send_framed(client.user_id, client.channel_id, packet, Protocol::SEND_FLAG_RELIABLE)
    end

    def send_packet_to_all(packet)
      return if not running?
      @clients.each do |client|
        send_packet_to(client, packet)
      end
    end

    def send_packet_to_all_except(packet, except_client)
      return if not running?
      @clients.each do |client|
        next if client.user_id == except_client.user_id
        send_packet_to(client, packet)
      end
    end

    def read_packets
      return if not running?
      SteamAPI.read_basic_packets(@channel_id, @max_read_packets, self, :on_packet_read)
    end

    def running?
      return @running
    end

    def add_client(client)
      @clients.push(client)
      send_client_joined(client)
      send_joined_data_to_client(client)
    end

    # Validate a guest's HELLO and either onboard it (WELCOME + world snapshot +
    # normal join) or reject it with a reason. Never relayed to other clients.
    def handle_hello(user_id, packet)
      if banned?(user_id)
        BSMP.debug_log { "Rejecting kicked #{user_id}" }
        send_control(user_id, Protocol::HANDSHAKE_REJECT, "kicked")
        return
      end
      peer = Handshake.parse(packet.data)
      ok, reason = Handshake.validate(peer)
      if not ok
        BSMP.debug_log { "Rejecting #{user_id}: #{reason}" }
        send_control(user_id, Protocol::HANDSHAKE_REJECT, reason)
        return
      end
      BSMP.debug_log { "Accepting #{user_id}" }
      send_control(user_id, Protocol::HANDSHAKE_WELCOME, "")
      existing = find_client(user_id)
      if existing
        # Re-HELLO from an already-onboarded guest: its earlier WELCOME or our join
        # data was lost (or arrived before it finished loading). Re-push the host's
        # presence so it can complete — but DON'T re-announce the join to everyone
        # or re-send the world (the guest pulls that via WORLD_REQUEST; re-applying
        # a snapshot mid-play would stomp its live state).
        send_joined_data_to_client(existing)
      else
        send_world_snapshot(user_id)
        # Admit last: registers the client, announces the join to everyone and
        # pushes the host's own player data to the newcomer.
        add_client(ServerClient.new(user_id, @channel_id))
      end
    end

    # Send a point-to-point control packet to a user that may not be a client yet.
    def send_control(user_id, type, data)
      return if not running?
      oid = owner_id
      return unless oid.is_a?(Integer)
      target = ServerClient.new(user_id, @channel_id)
      send_packet_to(target, BasicNetworkPacket.new(type, oid, data))
    end

    def send_world_snapshot(user_id)
      return if not World.ready?
      blob = World.dump
      target = ServerClient.new(user_id, @channel_id)
      send_packet_to(target, BasicNetworkPacket.new(Protocol::WORLD_SNAPSHOT, @server_user_id, blob))
      BSMP.debug_log { "Sent world snapshot to #{user_id} (#{blob.bytesize} B raw)" }
    end

    def send_joined_data_to_client(client)
      # Host not in-game yet (still loading / at the title): skip — there's no
      # actor/position to announce. The guest's HELLO retry re-asks until we can.
      return if not ($game_player and $game_player.actor)
      char_packet = BasicNetworkPacket.new(Protocol::PLAYER_JOINED, @server_user_id, $game_player.actor.name)
      send_packet_to(client, char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_CHARACTER
      char_packet.data = "#{$game_player.character_name};#{$game_player.character_index};#{$game_player.actor.name}"
      send_packet_to(client, char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_POS
      char_packet.data = "#{$game_player.x};#{$game_player.y}"
      send_packet_to(client, char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_MAP
      char_packet.data = BSMP.current_map_payload
      send_packet_to(client, char_packet)

      char_packet.type = Protocol::PLAYER_CHANGED_SPEED
      char_packet.data = "#{$game_player.move_speed}"
      send_packet_to(client, char_packet)
    end

    def delete_client(client)
      @clients.delete(client)
      send_client_leaved(client)
    end

    def find_client(user_id)
      return @clients.find do |client|
        client.user_id == user_id
      end
    end

    def send_client_joined(client)
      packet = BasicNetworkPacket.new(Protocol::PLAYER_JOINED, client.user_id, "")
      send_packet_to_all_except(packet, client)
      Events.on_packet(packet)
    end

    def send_client_leaved(client)
      packet = BasicNetworkPacket.new(Protocol::PLAYER_LEAVED, client.user_id, "")
      send_packet_to_all_except(packet, client)
      Events.on_packet(packet)
    end

    # Host kick (from the Players menu). Steam has no forcible lobby eject, so we enforce
    # it ourselves: ban the id for this session (its packets are ignored and a re-HELLO is
    # REJECTed), drop it locally + tell the other peers. The courtesy KICK lets a
    # cooperating client leave the lobby cleanly; a non-cooperating one is still cut off.
    def kick_player(user_id)
      return unless running?
      return if user_id.nil? or user_id == @server_user_id
      @kicked ||= []
      @kicked << user_id unless @kicked.include?(user_id)
      send_control(user_id, Protocol::KICK, "")
      client = find_client(user_id)
      delete_client(client) if client
    end

    def banned?(user_id)
      @kicked and @kicked.include?(user_id)
    end

    private

    def on_lobby_created(result, lobby_id, failure)
      return p "Failed to create lobby" if failure
      BSMP.debug_log { "Created lobby, result: #{result}, id: #{lobby_id}" }
      @lobby_id = lobby_id
      @server_user_id = SteamAPI.get_lobby_owner(lobby_id)
      @running = true
      # We may already be in-game (host started playing before opening the lobby); in
      # that case Game_Map.setup ran while offline and the ownership table never got
      # our own claim. Re-claim the current map so its mobs/battles stream to guests.
      # (World logic — this is just the trigger from the network layer.) Do NOT gate on
      # owned_map_id being nil: the offline Game_Map.setup already set it (under the
      # then-offline role, so host_claim_map never ran), so it's non-nil here even though
      # the registrar has no entry for us. on_map_setup is idempotent on the same map.
      if $game_map
        BSMP::World.on_map_setup($game_map.map_id)
      end
    end

    def on_lobby_chat_update(lobby_id, update_enum, user_id, failure)
      return if failure or not running?
      BSMP.debug_log { "User #{user_id} changed lobby #{lobby_id}: #{update_enum}" }

      return if update_enum == 0
      if update_enum == Protocol::LOBBY_CHAT_UPDATE_JOINED
        # Admission is deferred to the handshake: the client is added only after a
        # valid HELLO (see handle_hello). Here we just note the lobby join.
        BSMP.debug_log { "User #{user_id} entered the lobby; awaiting handshake" }
      else
        client = find_client(user_id)
        return if not client
        delete_client(client)
      end
    end

    def on_lobby_join_requested(lobby_id, requestor_id, failure)
      return if failure or not running?
      BSMP.debug_log { "User #{requestor_id} requested to join to #{lobby_id}. Closing lobby..." }
      leave_lobby
    end

    def on_packet_read(user_id, packet)
      packet.from_id = user_id
      packet.data = Wire.unpack(packet.data)
      if packet.type == Protocol::HANDSHAKE_HELLO
        return handle_hello(user_id, packet) # validates; REJECTs a kicked id
      end
      return if banned?(user_id)   # kicked this session: ignore all non-HELLO traffic
                                   #  (HELLO is handled above so we still send the REJECT)
      if packet.type == Protocol::WORLD_REQUEST
        # A guest that just loaded in wants the current world. Point-to-point, never relayed.
        send_world_snapshot(user_id) if find_client(user_id)
        return
      end
      # Map-ownership registrar: point-to-point with the host, never relayed. The
      # world logic (claim rules, reassign, snapshot cache) lives in BSMP::World.
      if packet.type == Protocol::MAP_OWNERSHIP_REQUEST
        BSMP::World.handle_ownership_request(user_id, packet.data.to_i)
        return
      end
      if packet.type == Protocol::MAP_OWNERSHIP_RELEASE
        BSMP::World.handle_ownership_release(user_id, packet.data.to_i)
        return
      end
      # Battle request: point-to-point to the host (host is the single battle
      # authority). Never relayed — only the host runs the real Scene_Battle.
      if packet.type == Protocol::BATTLE_REQUEST
        Events.on_packet(packet)
        return
      end
      # Only the registered map owner may announce autoruns and their results.
      if [Protocol::AUTORUN_START, Protocol::AUTORUN_BATTLE_RESULT].include?(packet.type)
        map_id = packet.data.to_s.split(';', 2)[0].to_i
        return unless find_client(user_id) && BSMP::World.server_map_owners[map_id] == user_id
      end
      BSMP.debug_packet_log { "Got packet from #{user_id}, type=#{packet.type}, data=#{packet.data}" }
      # Cache the latest mob snapshot from the map owner before relaying — used as the
      # initial state when ownership is reassigned (release / disconnect).
      BSMP::World.cache_mob_snapshot_from_packet(packet) if packet.type == Protocol::MOB_SYNC
      # Relay carries the plaintext data; send_packet_to re-frames per hop.
      client = find_client(user_id)
      if client
        send_packet_to_all_except(packet, client)
      else
        send_packet_to_all(packet)
      end
      Events.on_packet(packet)
    end

  end

  module Manager

  end

end # module BSMP

end # if defined?(BSMP)

end # not $imported["IDL-BSMP-Net"]
