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
    BSMP::StoryInterpreter.reset
    BSMP::StoryVotes.reset
    BSMP::StorySequence.reset
    BSMP::StoryAdmission.reset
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

  def test_content_details_are_authenticated_admitted_and_never_relayed
    calls = []
    BSMP::ContentDiagnostics.stub(:receive, proc { |id, data| calls << [id, data] }) do
      from_guest(P::CONTENT_MANIFEST, 'guest files')
      from_guest(P::CONTENT_MANIFEST, 'unadmitted', 88)
      from_host(P::CONTENT_MANIFEST, 'host files')
      from_host(P::CONTENT_MANIFEST, 'forged host', 77)
    end
    assert_equal [[42, 'guest files'], [1, 'host files']], calls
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
                   P::EVENT_LOCK_RELEASE, P::EVENT_LOCK_CANCEL, P::LOOT_CLAIM, P::TRADE_ACTION]
    client_only = [P::HANDSHAKE_WELCOME, P::HANDSHAKE_REJECT, P::WORLD_SNAPSHOT,
                   P::KICK, P::MAP_OWNERSHIP_REPLY, P::PLAYER_JOINED, P::PLAYER_LEAVED,
                   P::EVENT_LOCK_REPLY, P::TRADE_STATE]
    server_only.each do |type|
      assert E::HANDLERS[type][:server], type
      assert_nil E::HANDLERS[type][:client], type
    end
    client_only.each do |type|
      assert E::HANDLERS[type][:client], type
      assert_nil E::HANDLERS[type][:server], type
    end
    (server_only + client_only + [P::CHAT, P::HEARTBEAT, P::CONTENT_MANIFEST, P::LOOT_GAIN]).each do |type|
      assert_equal :none, E::HANDLERS[type][:relay], type
    end
    assert_equal [P::HANDSHAKE_HELLO], E::HANDLERS.keys.select { |id| E::HANDLERS[id][:admission] == :handshake }
  end

  def test_story_steps_follow_the_authenticated_run_after_map_ownership_changes
    $game_map = nil
    s = BSMP::StoryInterpreter
    payload = s.encode('story', 'root:2:battle:1', 'battle', 2)
    from_guest(P::STORY_STEP, payload) # No admitted start yet.
    assert_empty @sent
    BSMP::MapAuthority.server_map_owners[93] = 42
    from_guest(P::AUTORUN_START, '93;48;1;story')
    @sent.clear
    BSMP::MapAuthority.server_map_owners[93] = 77
    from_guest(P::STORY_STEP, payload, 77) # New owner cannot take over this run.
    assert_empty @sent
    from_guest(P::STORY_STEP, payload)
    assert_equal [[77, P::STORY_STEP, 42, payload]], @sent
    @sent.clear
    from_guest(P::STORY_STEP, s.encode('story', '', 'end', nil))
    assert_equal 1, @sent.size
    @sent.clear
    from_guest(P::STORY_STEP, payload)
    assert_empty @sent
  end

  def test_story_codec_rejects_truncated_and_oversized_steps
    s = BSMP::StoryInterpreter
    data = s.encode('run', 'root:2:battle:1', 'battle', 2)
    assert_equal ['run', 'root:2:battle:1', 'battle', 2], s.decode(BasicNetworkPacket.new(P::STORY_STEP, 42, data))
    (0...data.bytesize).each do |size|
      assert_nil s.decode(BasicNetworkPacket.new(P::STORY_STEP, 42, data[0, size]))
    end
    ["\x02\xff\xff\xff\x7f".b, "\x00" + "\xff" * 20,
     s.encode('run', 'step', 'transfer', [0, -1, 0, 0, 2, 2]),
     s.encode('run', 'step', 'branch', 123)].each do |bytes|
      assert_nil s.decode(BasicNetworkPacket.new(P::STORY_STEP, 42, bytes))
    end
  end

  def test_votes_relay_only_for_admitted_run_members_and_results_wait_for_votes
    $game_map = nil # The lobby host relays but is not a voter on this map.
    v = BSMP::StoryVotes
    key = 'root:2:choice:1'
    menu = v.encode('vote', key, 'open', [[42, 77], [['A', 0, true], ['B', 1, true]], -1])
    from_guest(P::STORY_VOTE, menu)
    assert_empty @sent
    BSMP::MapAuthority.server_map_owners[108] = 42
    from_guest(P::AUTORUN_START, '108;1;1;vote')
    @sent.clear
    from_guest(P::STORY_VOTE, menu)
    assert_equal [[77, P::STORY_VOTE, 42, menu]], @sent.map { |row| row[0, 3] + [row[3].b] }
    BSMP::MapAuthority.server_map_owners[108] = 77
    @sent.clear
    from_guest(P::STORY_VOTE, menu, 77) # Owning the map does not own this run.
    from_guest(P::STORY_VOTE, v.encode('vote', key, 'result', [42, 0]))
    from_guest(P::STORY_VOTE, v.encode('vote', key, 'cast', [42, 0]), 88)
    assert_empty @sent
    from_guest(P::STORY_VOTE, v.encode('vote', key, 'cast', [42, 0]))
    from_guest(P::STORY_VOTE, v.encode('vote', key, 'cast', [42, 1]), 77)
    assert_equal [77, 42], @sent.map(&:first)
    @sent.clear
    from_guest(P::STORY_VOTE, v.encode('vote', key, 'cast', [42, 1])) # Duplicate vote.
    from_guest(P::STORY_VOTE, v.encode('vote', key, 'result', [42, 0]), 77)
    assert_empty @sent
    result = v.encode('vote', key, 'result', [42, 1])
    from_guest(P::STORY_VOTE, result)
    assert_equal [[77, P::STORY_VOTE, 42, result]], @sent
    @sent.clear
    from_guest(P::STORY_VOTE, result)
    assert_empty @sent
  end
  def test_registration_rejects_duplicates_and_misspelled_options
    handler = proc { |packet| }
    assert_raises(ArgumentError) { E.register(P::CHAT, handler) }
    assert_raises(ArgumentError) { E.register(9999, handler, :realay => :none) }
    assert_raises(ArgumentError) { E.register(9999, :relay => :others, :client => handler) }
    assert_raises(ArgumentError) { E.register(9999, :server => handler, :admission => :everyone) }
    refute E::HANDLERS.key?(9999)
  end

  def test_story_sequence_roster_and_completion_are_bound_to_original_author
    $game_map = nil
    q = BSMP::StorySequence
    roster = q.encode('intro', 'open', [42, 77])
    from_guest(P::STORY_SEQUENCE, roster)
    assert_empty @sent
    BSMP::MapAuthority.server_map_owners[93] = 42
    from_guest(P::AUTORUN_START, '93;48;1;intro')
    @sent.clear
    from_guest(P::STORY_SEQUENCE, roster)
    assert_equal 1, @sent.size
    @sent.clear
    BSMP::MapAuthority.server_map_owners[93] = 77
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'release', [42]))
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'ready', [42]), 88)
    assert_empty @sent
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'ready', [42]), 77)
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'ready', [42]))
    assert_equal 2, @sent.size
    @sent.clear
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'release', [42]), 77)
    assert_empty @sent
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'release', [42]))
    assert_equal 1, @sent.size
    @sent.clear
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'ready', [42]))
    from_guest(P::STORY_SEQUENCE, q.encode('intro', 'release', [42]))
    assert_empty @sent
  end

  def assert_admission_relay(recipient, sender, data)
    assert_equal [[recipient, P::STORY_ADMISSION, sender, data.bytes]],
      @sent.map { |peer, type, author, bytes| [peer, type, author, bytes.bytes] }
  end

  def test_admission_rejects_early_success_forged_results_and_duplicate_reports
    $game_map = nil # Relay must validate peers without having their map loaded.
    a = BSMP::StoryAdmission
    open = a.encode('check', '0', 'open', [[93, 48, 1], true, [[0, 12345]]])
    from_guest(P::STORY_ADMISSION, open)
    assert_empty @sent
    BSMP::MapAuthority.server_map_owners[93] = 42
    from_guest(P::AUTORUN_START, '93;48;1;check')
    from_guest(P::STORY_SEQUENCE, BSMP::StorySequence.encode('check', 'open', [42, 77]))
    @sent.clear
    from_guest(P::STORY_ADMISSION, open, 77)
    assert_empty @sent
    from_guest(P::STORY_ADMISSION, open)
    assert_admission_relay(77, 42, open)
    @sent.clear
    success = a.encode('check', '0', 'result', [42, 0, 0])
    from_guest(P::STORY_ADMISSION, success)
    from_guest(P::STORY_ADMISSION, open)
    from_guest(P::STORY_ADMISSION, a.encode('check', '0', 'report', [42, nil]), 42)
    assert_empty @sent
    R.server.clients << BSMP::ServerClient.new(88, 0)
    from_guest(P::STORY_ADMISSION, a.encode('check', '0', 'report', [42, nil]), 88)
    assert_empty @sent
    R.server.clients.pop
    report = a.encode('check', '0', 'report', [42, 155])
    from_guest(P::STORY_ADMISSION, report, 77)
    assert_admission_relay(42, 77, report)
    @sent.clear
    failure = a.encode('check', '0', 'result', [42, 77, 155])
    from_guest(P::STORY_ADMISSION, report, 77)
    from_guest(P::STORY_ADMISSION, success)
    from_guest(P::STORY_ADMISSION, failure, 77)
    from_guest(P::STORY_ADMISSION, a.encode('check', '0', 'result', [42, 77, 0]))
    assert_empty @sent
    from_guest(P::STORY_ADMISSION, failure)
    assert_admission_relay(77, 42, failure)
    @sent.clear
    from_guest(P::STORY_ADMISSION, failure)
    assert_empty @sent
  end

  def test_admission_success_requires_all_members_and_cannot_reopen_after_end
    $game_map = nil
    a = BSMP::StoryAdmission
    BSMP::MapAuthority.server_map_owners[93] = 42
    from_guest(P::AUTORUN_START, '93;48;1;check')
    from_guest(P::STORY_SEQUENCE, BSMP::StorySequence.encode('check', 'open', [42, 77]))
    from_guest(P::STORY_ADMISSION, a.encode('check', '0', 'open', [[93, 48, 1], true, [[0, 12345]]]))
    from_guest(P::STORY_ADMISSION, a.encode('check', '0', 'report', [42, nil]), 77)
    @sent.clear
    success = a.encode('check', '0', 'result', [42, 0, 0])
    from_guest(P::STORY_ADMISSION, success)
    assert_admission_relay(77, 42, success)
    from_guest(P::STORY_STEP, BSMP::StoryInterpreter.encode('check', '', 'end', nil))
    @sent.clear
    from_guest(P::STORY_ADMISSION, a.encode('check', '1', 'open', [[93, 48, 2], true, [[0, 54321]]]))
    assert_empty @sent
  end

  def test_named_gate_grant_authorizes_only_initiator_steps_and_never_relays_requests
    g = BSMP::GateSessions
    BSMP::Session.instance_variable_set(:@role, :host)
    BSMP::Session.instance_variable_set(:@peers, {42 => true, 77 => true})
    g.reset
    data = g.encode('1-1', '80:klein_intro', 'enter', [99, 0, -1, -1])
    from_guest(P::GATE_SESSION, data, 88) # Not admitted.
    from_guest(P::GATE_SESSION, g.encode('1-1', '80:klein_intro', 'start', [42, 99, 0, [[42, '1-1']]]))
    assert_empty @sent
    from_guest(P::GATE_SESSION, data)
    assert_equal [42], @sent.map(&:first)
    assert_equal ['waiting'], @sent.map { |row| g.decode(BasicNetworkPacket.new(*row[1..-1]))[2] }
    from_guest(P::GATE_SESSION, g.encode('1-1', '80:klein_intro', 'enter', [123, 0, -1, -1]), 77)
    request = g.request(BSMP::GateProfiles.find('80:klein_intro'), :event => 100, :page => 0)
    assert_equal :start, request[:status]
    assert_equal 42, request[:run][:author]
    token = request[:run][:token]
    @sent.clear
    step = BSMP::StoryInterpreter.encode(token, 'root:1:branch:1', 'branch', true)
    from_guest(P::STORY_STEP, step, 77)
    assert_empty @sent
    from_guest(P::STORY_STEP, step, 42)
    assert_equal [[77, P::STORY_STEP, 42, step]], @sent
  ensure
    g.reset
  end
end
