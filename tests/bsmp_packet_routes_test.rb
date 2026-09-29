require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPPacketRoutesTest < Minitest::Test
  P = BSMP::Protocol
  E = BSMP::Events
  R = BSMP::Runtime
  def setup
    R.server = BSMP::Server.new
    R.client = BSMP::Client.new
    R.players = BSMP::Players.new
    R.players.add(42, 'Peer')
    R.server.clients << BSMP::ServerClient.new(42, 0) << BSMP::ServerClient.new(77, 0)
    R.server.instance_variable_set(:@running, true)
    R.server.instance_variable_set(:@server_user_id, 1)
    R.client.instance_variable_set(:@server_user_id, 1)
    BSMP::MapAuthority.server_map_owners.clear
    @sent = []
  end
  def from_guest(type, data = '', sender = 42)
    R.server.stub(:send_packet_to, proc { |client, packet| @sent << [client.user_id, packet.type, packet.from_id, packet.data] }) do
      R.server.send(:on_packet_read, sender, BasicNetworkPacket.new(type, 999, BSMP::Wire.pack(data)))
    end
  end
  def from_host(type, data = '', sender = 1)
    R.client.send(:on_packet_read, sender, BasicNetworkPacket.new(type, 42, BSMP::Wire.pack(data)))
  end
  def test_standard_route_relays_except_sender_applies_locally_and_authenticates_id
    from_guest(P::PLAYER_PING, '37')
    assert_equal [[77, P::PLAYER_PING, 42, '37']], @sent
    assert_equal 37, R.players[42].ping
    from_host(P::PLAYER_PING, '52')
    assert_equal 52, R.players[42].ping
    from_host(P::PLAYER_PING, '999', 77)
    assert_equal 52, R.players[42].ping
  end
  def test_unknown_unadmitted_and_banned_packets_never_relay_or_apply
    original = R.players[42].ping
    from_guest(9999, 'unknown')
    R.server.clients.clear
    from_guest(P::PLAYER_PING, '200')
    R.server.clients << BSMP::ServerClient.new(42, 0)
    R.server.instance_variable_set(:@kicked, [42])
    from_guest(P::PLAYER_PING, '300')
    assert_empty @sent
    assert_equal original, R.players[42].ping
  end
  def test_hello_reaches_session_even_for_banned_or_unadmitted_sender
    calls = []
    R.server.clients.clear
    BSMP::Session.stub(:handle_hello, proc { |id, packet| calls << [id, packet.from_id, packet.data] }) do
      from_guest(P::HANDSHAKE_HELLO, 'hello')
      R.server.instance_variable_set(:@kicked, [42])
      from_guest(P::HANDSHAKE_HELLO, 'again')
    end
    assert_equal [[42, 42, 'hello'], [42, 42, 'again']], calls
    assert_empty @sent
  end
  def test_world_request_is_server_only_and_requires_admission
    calls = []
    BSMP::Session.stub(:send_world, proc { |id| calls << id }) do
      from_guest(P::WORLD_REQUEST)
      from_host(P::WORLD_REQUEST)
      from_guest(P::WORLD_REQUEST, '', 88)
    end
    assert_equal [42], calls
    assert_empty @sent
  end
  def test_guest_cannot_inject_host_only_control_or_roster_events
    calls = []
    BSMP::Session.stub(:disconnect, proc { |*args| calls << args }) do
      [P::HANDSHAKE_WELCOME, P::HANDSHAKE_REJECT, P::WORLD_SNAPSHOT,
       P::MAP_OWNERSHIP_REPLY, P::KICK, P::PLAYER_JOINED, P::PLAYER_LEAVED].each do |type|
        from_guest(type, 'forged')
      end
      assert R.players[42]
      assert_empty calls
      assert_empty @sent
      from_host(P::KICK)
      assert_equal [[:kicked]], calls
    end
  end
  def test_autorun_only_relays_from_owner_and_preserves_payload
    $game_map = nil # No local map to execute; relay still serves other maps.
    from_guest(P::AUTORUN_START, '80;7;0;run')
    assert_empty @sent
    BSMP::MapAuthority.server_map_owners[80] = 42
    from_guest(P::AUTORUN_START, '80;7;0;run')
    from_guest(P::AUTORUN_BATTLE_RESULT, '80;run;1;0')
    assert_equal [[77, P::AUTORUN_START, 42, '80;7;0;run'],
                  [77, P::AUTORUN_BATTLE_RESULT, 42, '80;run;1;0']], @sent
  end
  def test_every_control_route_has_explicit_direction_and_no_automatic_relay
    server_only = [P::HANDSHAKE_HELLO, P::WORLD_REQUEST, P::MAP_OWNERSHIP_REQUEST,
                   P::MAP_OWNERSHIP_RELEASE, P::BATTLE_REQUEST, P::EVENT_LOCK_REQUEST,
                   P::EVENT_LOCK_RELEASE, P::EVENT_LOCK_CANCEL]
    client_only = [P::HANDSHAKE_WELCOME, P::HANDSHAKE_REJECT, P::WORLD_SNAPSHOT,
                   P::KICK, P::MAP_OWNERSHIP_REPLY, P::PLAYER_JOINED, P::PLAYER_LEAVED,
                   P::EVENT_LOCK_REPLY]
    server_only.each do |type|
      assert E::HANDLERS[type][:server], type
      assert_nil E::HANDLERS[type][:client], type
    end
    client_only.each do |type|
      assert E::HANDLERS[type][:client], type
      assert_nil E::HANDLERS[type][:server], type
    end
    (server_only + client_only + [P::CHAT, P::HEARTBEAT]).each do |type|
      assert_equal :none, E::HANDLERS[type][:relay], type
    end
    assert_equal [P::HANDSHAKE_HELLO], E::HANDLERS.keys.select { |id| E::HANDLERS[id][:admission] == :handshake }
  end
  def test_registration_rejects_duplicates_and_misspelled_options
    handler = proc { |packet| }
    assert_raises(ArgumentError) { E.register(P::CHAT, handler) }
    assert_raises(ArgumentError) { E.register(9999, handler, :realay => :none) }
    assert_raises(ArgumentError) { E.register(9999, :relay => :others, :client => handler) }
    assert_raises(ArgumentError) { E.register(9999, :server => handler, :admission => :everyone) }
    refute E::HANDLERS.key?(9999)
  end
end
