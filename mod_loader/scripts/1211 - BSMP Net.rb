#==============================================================================
# BSMP Net — Steam lobbies, packet delivery and host relay.
# Session owns connection stages, handshake retries and world synchronization.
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
    end

    def join_lobby(lobby_id)
      Session.join(lobby_id)
    end

    def open_lobby(lobby_id)
      SteamAPI.join_lobby(lobby_id, @lobby_joined_callresult)
    end

    # Console-only loopback: the process already owns this Steam lobby. There is
    # one host Session; the secondary channel exercises local packet delivery.
    def connect_loopback(server)
      @server_user_id = server.owner_id
      @channel_id = server.channel_id
      @read_channel_id = 1
    end

    def leave_lobby
      Session.disconnect(:left)
    end

    # Transport teardown is separate from the public session exit.
    def close_lobby
      SteamAPI.leave_lobby(@lobby_id) if @lobby_id
    ensure
      @lobby_id = @server_user_id = nil
      @read_channel_id = 0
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
    # map yet. Session retries until this goes through.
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

    private

    def on_lobby_enter(result, lobby_id, failure)
      unless Session.expecting_lobby?(:guest, lobby_id)
        SteamAPI.leave_lobby(lobby_id) if result == 1 && !failure && lobby_id != @lobby_id
        return
      end
      if failure || result != 1
        Session.disconnect(:join_failed)
        return
      end
      @lobby_id = lobby_id
      @server_user_id = SteamAPI.get_lobby_owner(lobby_id)
      Session.lobby_entered
    end

    def on_lobby_chat_update(lobby_id, update_enum, user_id, failure)
      return if failure or not connected?
      return unless lobby_id == @lobby_id
      return if update_enum <= 1 or user_id != @server_user_id
      p "Server owner left"

      Session.disconnect(:host_left)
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
        return Session.accepted
      when Protocol::HANDSHAKE_REJECT
        return Session.disconnect(:rejected, packet.data)
      when Protocol::WORLD_SNAPSHOT
        return Session.receive_world(packet.data) # binary blob — don't log its data
      when Protocol::KICK
        return Session.disconnect(:kicked)         # host kicked us: leave the lobby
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
      Session.host(lobby_type, max_players)
    end

    def open_lobby(lobby_type, max_players)
      SteamAPI.create_lobby(lobby_type, max_players, @lobby_created_callresult)
    end

    def leave_lobby
      Session.disconnect(:left)
    end

    def close_lobby
      SteamAPI.leave_lobby(@lobby_id) if @lobby_id
    ensure
      @lobby_id = @server_user_id = nil
      @running = false
      @clients.clear
      @kicked = []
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

    # Send a point-to-point control packet to a user that may not be a client yet.
    def send_control(user_id, type, data)
      return if not running?
      oid = owner_id
      return unless oid.is_a?(Integer)
      target = ServerClient.new(user_id, @channel_id)
      send_packet_to(target, BasicNetworkPacket.new(type, oid, data))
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
      unless Session.expecting_lobby?(:host)
        SteamAPI.leave_lobby(lobby_id) if result == 1 && !failure && lobby_id != @lobby_id
        return
      end
      if failure || result != 1
        Session.disconnect(:create_failed)
        return
      end
      @lobby_id = lobby_id
      @server_user_id = SteamAPI.get_lobby_owner(lobby_id)
      @running = true
      Session.host_created
    end

    def on_lobby_chat_update(lobby_id, update_enum, user_id, failure)
      return if failure or not running?
      return unless lobby_id == @lobby_id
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
        return Session.handle_hello(user_id, packet) # validates; REJECTs a kicked id
      end
      return if banned?(user_id)   # kicked this session: ignore all non-HELLO traffic
                                   #  (HELLO is handled above so we still send the REJECT)
      if packet.type == Protocol::WORLD_REQUEST
        # A guest that just loaded in wants the current world. Point-to-point, never relayed.
        Session.send_world(user_id) if find_client(user_id)
        return
      end
      return if MapAuthority.handle_control_packet(packet)
      # Battle request: point-to-point to the host (host is the single battle
      # authority). Never relayed — only the host runs the real Scene_Battle.
      if packet.type == Protocol::BATTLE_REQUEST
        Events.on_packet(packet)
        return
      end
      return unless MapAuthority.relay_allowed?(packet, self)
      BSMP.debug_packet_log { "Got packet from #{user_id}, type=#{packet.type}, data=#{packet.data}" }
      MapAuthority.observe_relay(packet)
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

end # module BSMP

end # if defined?(BSMP)

end # not $imported["IDL-BSMP-Net"]
