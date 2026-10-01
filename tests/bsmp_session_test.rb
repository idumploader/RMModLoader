require 'minitest/autorun'
require 'fiber'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

# Deterministic native boundary; the real Client/Server callbacks and wire framing run.
module SteamAPI
  def self.join_lobby(id, callback); $native << [:join, id]; end
  def self.create_lobby(type, limit, callback); $native << [:create, type, limit]; end
  def self.leave_lobby(id); $native << [:leave, id]; true; end
  def self.get_lobby_owner(id); id == 800 ? 1 : 99; end
  def self.run_callbacks
    callback, $native_callback = $native_callback, nil
    callback.call if callback
  end
  def self.read_basic_packets(channel, limit, listener, method)
    queue, $incoming = $incoming, []
    queue.each { |sender, packet| listener.send(method, sender, packet) }
  end
  def self.send_basic_packet(*args); $sent << args; end
end
module Input
  def self.trigger?(*); false; end
end
module Graphics
  def self.update; $painted += 1; end
end

class BSMPSessionTest < Minitest::Test
  S = BSMP::Session
  P = BSMP::Protocol
  LISTENERS = S.instance_variable_get(:@listeners).transform_values(&:dup)

  def setup
    S.instance_variable_set(:@listeners, Hash.new { |h, k| h[k] = [] }.merge(LISTENERS.transform_values(&:dup)))
    $native, $sent, $incoming, $painted = [], [], [], 0
    $native_callback = nil
    $game_map = $game_party = $game_troop = $game_temp = $game_message = nil
    BSMP::Runtime.client, BSMP::Runtime.server, BSMP::Runtime.players = BSMP::Client.new, BSMP::Server.new, BSMP::Players.new
    S.disconnect(:test_cleanup)
    S.flush_deferred
    BSMP.settings.reset
    BSMP.settings.check_game = BSMP.settings.check_data_hash = false
    $announce_available, $announcements = true, 0
    BSMP::Runtime.client.define_singleton_method(:update_player_data) do
      $announcements += 1
      $announce_available
    end
    BSMP::Battle.abort_sessions
    BSMP::BattleInput.reset
    BSMP::BattleMsg.reset
  end

  def teardown
    S.disconnect(:test_cleanup)
    S.flush_deferred
  end

  def guest(accepted = true)
    BSMP::Runtime.client.join_lobby(77)
    BSMP::Runtime.client.send(:on_lobby_enter, 1, 77, false)
    receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{BSMP::Handshake.data_hash_field}") if accepted
  end

  def host
    BSMP::Runtime.server.create_lobby(1, 4)
    BSMP::Runtime.server.send(:on_lobby_created, 1, 800, false)
  end

  def receive(type, data = '', sender = 99, from = 99)
    BSMP::Runtime.client.send(:on_packet_read, sender, BasicNetworkPacket.new(type, from, BSMP::Wire.pack(data)))
  end

  def sent_types; $sent.map { |args| args[2].type }; end

  def test_guest_transitions_and_world_apply_before_ready
    changes = []
    S.on(:state_changed) { |state, previous| changes << [state, previous, S.state, S.role] }
    guest(false)
    assert_equal :connecting, S.state
    assert_equal :guest, S.role
    assert_equal 0, $announcements
    30.times { S.update }
    assert_equal [P::HANDSHAKE_HELLO] * 2, sent_types
    receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{BSMP::Handshake.data_hash_field}")
    assert_equal :synchronizing, S.state
    assert_equal 20, S.local_id
    assert_equal 1, $announcements
    applied = []
    BSMP::WorldSnapshot.stub(:ready?, true) do
      BSMP::WorldSnapshot.stub(:load, proc { |data| applied << data.b; true }) do
        receive(P::WORLD_SNAPSHOT, "\x04\xff".b)
        assert_empty applied # overlay gets a frame before apply
        S.update
        assert_empty applied
        S.update
      end
    end
    assert_equal ["\x04\xff".b], applied
    assert_equal :ready, S.state
    refute S.syncing?
    assert_equal [:connecting, :synchronizing, :ready], changes.map(&:first)
    assert changes.all? { |state, previous, observed, role| observed == state && role == :guest }
  end

  def test_title_join_defers_announcement_and_snapshot_until_world_exists
    $announce_available = false
    guest
    BSMP::WorldSnapshot.stub(:ready?, false) do
      receive(P::WORLD_SNAPSHOT, 'world')
      S.update
      assert_equal :synchronizing, S.state
      assert S.syncing?
    end
    $announce_available = true
    BSMP::WorldSnapshot.stub(:ready?, true) do
      BSMP::WorldSnapshot.stub(:load, true) { 2.times { S.update } }
    end
    assert_equal :ready, S.state
    refute S.syncing?
  end

  def test_handshake_timeout_closes_once_and_does_not_announce_before_welcome
    guest(false)
    ended = []
    S.on(:disconnected) { |reason| ended << reason }
    S::HANDSHAKE_GIVEUP.times { S.update }
    assert_equal [:handshake_timeout], ended
    assert_equal :disconnected, S.state
    assert_equal 0, $announcements
    assert_equal [[:leave, 77]], $native.select { |entry| entry[0] == :leave }
    refute S.disconnect
    refute BSMP::Runtime.client.connected?
  end

  def test_reject_kick_and_host_loss_use_same_cleanup
    [:rejected, :kicked, :host_left].each do |reason|
      guest(reason != :rejected)
      S.peer_joined(99, 'Host')
      BSMP::MapAuthority.server_map_mob_cache[80] = {7 => :cached}
      case reason
      when :rejected then receive(P::HANDSHAKE_REJECT, 'different game')
      when :kicked then receive(P::KICK)
      else BSMP::Runtime.client.send(:on_lobby_chat_update, 77, 2, 99, false)
      end
      assert_equal :disconnected, S.state
      assert_equal reason, S.reason
      assert_nil S.role
      assert_equal 0, S.peer_count
      assert_equal 0, BSMP::Runtime.players.size
      assert_empty BSMP::MapAuthority.server_map_mob_cache
      refute S.syncing?
      S.flush_deferred
    end
  end

  def test_reject_route_decodes_structured_and_legacy_results_from_the_host_only
    ['reject_v1;minor_mismatch;2;5;diagnostic', 'minor 6 not mutually accepted (ours 5)'].each do |payload|
      guest(false)
      receive(P::HANDSHAKE_REJECT, payload, 777)
      assert_equal :connecting, S.state
      receive(P::HANDSHAKE_REJECT, payload)
      assert_equal :disconnected, S.state
      assert_equal :rejected, S.reason
      assert_equal :protocol_mismatch, S.detail[:code]
      assert_equal(payload.start_with?('reject_v1') ? '2.5' : '?.5', S.detail[:host_protocol])
      S.flush_deferred
    end
  end

  def test_host_negotiates_rejection_format_without_admitting_the_guest
    host
    ['reject_v1', nil, 'reject_v99'].each do |format|
      hello = ['1', '0', '0', '0', 'Game', '123', format].compact.join(';')
      packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 999, BSMP::Wire.pack(hello))
      BSMP::Runtime.server.send(:on_packet_read, 20, packet)
      args = $sent.last
      assert_equal 20, args[0]
      assert_equal P::HANDSHAKE_REJECT, args[2].type
      expected = format == 'reject_v1' ? 'reject_v1;major_mismatch;9;0;protocol major 1 != 9' : 'protocol major 1 != 9'
      assert_equal expected, BSMP::Wire.unpack(args[2].data)
      assert_empty BSMP::Runtime.server.clients
      assert_equal 0, S.peer_count
    end
    refute_includes sent_types, P::HANDSHAKE_WELCOME
    refute_includes sent_types, P::WORLD_SNAPSHOT
  end

  def test_host_rejects_other_protocols_before_welcome_or_world_transfer
    host
    BSMP::WorldSnapshot.stub(:ready?, true) do
      ['3;2;7;Game;123', '4;2;7;Game;123', '5;2;7;Game;123', '6;2;7;Game;123', '99;2;7;Game;123'].each do |hello|
        packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 999, BSMP::Wire.pack(hello))
        BSMP::Runtime.server.send(:on_packet_read, 20, packet)
        reply = $sent.last[2]
        assert_equal P::HANDSHAKE_REJECT, reply.type
        protocol = hello.split(';')[0]
        assert_equal "reject_v2;protocol_mismatch;9;2;7;protocol #{protocol} != 9",
          BSMP::Wire.unpack(reply.data)
        assert_empty BSMP::Runtime.server.clients
      end
    end
    refute_includes sent_types, P::HANDSHAKE_WELCOME
    refute_includes sent_types, P::WORLD_SNAPSHOT
  end

  def test_malformed_hello_is_not_admitted_even_with_optional_checks_disabled
    host
    ['5;2;7;Game', '5;bad;7;Game;123', '5;2;7;Game;bad'].each do |hello|
      packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack(hello))
      BSMP::Runtime.server.send(:on_packet_read, 20, packet)
    end
    assert_empty BSMP::Runtime.server.clients
    assert_empty $sent
  end

  def test_guest_rejects_mismatched_welcome_before_announcement_or_snapshot
    [3, 5].each do |protocol|
      guest(false)
      receive(P::HANDSHAKE_WELCOME, "20;#{protocol};2;7")
      assert_equal :disconnected, S.state
      assert_equal :rejected, S.reason
      assert_equal :protocol_mismatch, S.detail[:code]
      assert_equal protocol, S.detail[:host_protocol]
      assert_equal [2, 7], S.detail.values_at(:host_mod_major, :host_mod_minor)
      assert_nil S.local_id
      assert_equal 0, $announcements
      receive(P::WORLD_SNAPSHOT, 'world')
      refute S.syncing?
    end
  end

  def test_new_guest_understands_legacy_host_refusal
    guest(false)
    receive(P::HANDSHAKE_REJECT, 'protocol major 3 != 2')
    assert_equal :disconnected, S.state
    assert_equal :protocol_mismatch, S.detail[:code]
    assert_equal '2.x', S.detail[:host_protocol]
    assert_equal 0, $announcements
  end

  def test_different_release_is_accepted_once_on_guest_and_host
    [[1, 0], [2, 8], [9, 12]].each do |major, minor|
      guest(false)
      2.times { receive(P::HANDSHAKE_WELCOME, "20;9;#{major};#{minor};#{BSMP::Handshake.data_hash_field}") }
      assert_equal :synchronizing, S.state
      assert_equal 20, S.local_id
      assert_equal 1, BSMP::Chat.history.size
      assert_includes BSMP::Chat.history.first[1], "peer: #{major}.#{minor}"
      refute_includes sent_types, P::CHAT
      S.disconnect

      host
      BSMP::WorldSnapshot.stub(:ready?, false) do
        2.times do
          hello = "9;#{major};#{minor};Game;#{BSMP::Handshake.data_hash_field}"
          packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack(hello))
          BSMP::Runtime.server.send(:on_packet_read, 20, packet)
        end
      end
      assert_equal [20], BSMP::Runtime.server.clients.map(&:user_id)
      assert_equal 1, BSMP::Chat.history.size
      assert_includes BSMP::Chat.history.first[1], "peer: #{major}.#{minor}"
      refute_includes sent_types, P::CHAT
      S.disconnect
    end
  end

  def test_file_mismatch_warns_once_on_each_side_and_again_after_reconnect
    different = BSMP::Handshake.data_hash ^ 1
    2.times do
      guest(false)
      2.times { receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{different}") }
      assert_equal :synchronizing, S.state
      assert_equal [['BSMP', BSMP.t('bsmp.notice_content_difference') % '99']], BSMP::Chat.history
      refute_includes sent_types, P::CHAT
      S.disconnect

      host
      BSMP::WorldSnapshot.stub(:ready?, false) do
        2.times do
          packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack("9;2;7;Game;#{different}"))
          BSMP::Runtime.server.send(:on_packet_read, 20, packet)
        end
      end
      assert_equal [20], BSMP::Runtime.server.clients.map(&:user_id)
      assert_equal [['BSMP', BSMP.t('bsmp.notice_content_difference') % '20']], BSMP::Chat.history
      refute_includes sent_types, P::CHAT
      S.disconnect
    end
  end

  def test_strict_host_refuses_different_or_unknown_files_before_world_transfer
    [BSMP::Handshake.data_hash ^ 1, '-'].each do |fingerprint|
      host
      BSMP.settings.check_data_hash = true
      $sent.clear
      packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack("9;2;7;Game;#{fingerprint}"))
      BSMP::WorldSnapshot.stub(:ready?, true) { BSMP::Runtime.server.send(:on_packet_read, 20, packet) }
      assert_equal [P::HANDSHAKE_REJECT], sent_types
      result = BSMP::Handshake::Rejection.decode(BSMP::Wire.unpack($sent.last[2].data))
      assert_equal :content_mismatch, result[:code]
      assert_empty BSMP::Runtime.server.clients
      assert_empty BSMP::Chat.history
      S.disconnect
    end
  end

  def test_unknown_files_warn_and_equal_files_are_silent
    guest
    assert_empty BSMP::Chat.history
    S.disconnect
    guest(false)
    2.times { receive(P::HANDSHAKE_WELCOME, '20;9;2;7;-') }
    assert_equal :synchronizing, S.state
    assert_equal [['BSMP', BSMP.t('bsmp.notice_content_unverified') % '99']], BSMP::Chat.history
    S.disconnect
    host
    2.times do
      packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack('9;2;7;Game;-'))
      BSMP::Runtime.server.send(:on_packet_read, 20, packet)
    end
    assert_equal [['BSMP', BSMP.t('bsmp.notice_content_unverified') % '20']], BSMP::Chat.history
    assert_equal [20], BSMP::Runtime.server.clients.map(&:user_id)
  end

  def test_peer_without_file_details_does_not_block_either_admission_direction
    different = BSMP::Handshake.data_hash ^ 1
    # A compatible host sends the same WELCOME but no diagnostic packet.
    guest(false)
    receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{different}")
    assert_equal 1, sent_types.count(P::CONTENT_MANIFEST)
    BSMP::WorldSnapshot.stub(:ready?, true) do
      BSMP::WorldSnapshot.stub(:load, true) do
        receive(P::WORLD_SNAPSHOT, 'world')
        2.times { S.update }
      end
    end
    assert_equal :ready, S.state
    assert_equal 1, BSMP::Chat.history.size # Generic warning remains useful.
    S.disconnect

    # A compatible guest sends HELLO only and ignores the extra packet.
    host
    $sent.clear
    hello = "9;2;7;Game;#{different}"
    BSMP::WorldSnapshot.stub(:ready?, false) do
      2.times do
        packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack(hello))
        BSMP::Runtime.server.send(:on_packet_read, 20, packet)
      end
    end
    assert_equal :ready, S.state
    assert_equal [20], BSMP::Runtime.server.clients.map(&:user_id)
    assert_equal 2, sent_types.count(P::HANDSHAKE_WELCOME)
    assert_equal 1, sent_types.count(P::CONTENT_MANIFEST)
    assert_equal 1, BSMP::Chat.history.size
  end

  def test_banned_guest_receives_kicked_code_in_its_supported_format
    host
    BSMP::Runtime.server.kick_player(20)
    ['2;6;6;6;Game;123;reject_v1', '2;6;6;6;Game;123', '9;2;7;Game;123'].each do |hello|
      packet = BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack(hello))
      BSMP::Runtime.server.send(:on_packet_read, 20, packet)
      reply = $sent.last[2]
      assert_equal P::HANDSHAKE_REJECT, reply.type
      expected = hello.end_with?('reject_v1') ? 'reject_v1;kicked;9;0;kicked' : 'kicked'
      expected = 'reject_v2;kicked;9;2;7;kicked' if hello.start_with?('9;')
      assert_equal expected, BSMP::Wire.unpack(reply.data)
      assert_empty BSMP::Runtime.server.clients
    end
  end

  def test_callbacks_for_cancelled_lobbies_cannot_revive_session
    BSMP::Runtime.client.join_lobby(77)
    S.disconnect
    BSMP::Runtime.client.send(:on_lobby_enter, 1, 77, false)
    assert_equal :disconnected, S.state
    refute BSMP::Runtime.client.connected?
    assert_includes $native, [:leave, 77]
    BSMP::Runtime.server.create_lobby(1, 4)
    S.disconnect
    BSMP::Runtime.server.send(:on_lobby_created, 1, 800, false)
    refute BSMP::Runtime.server.running?
    assert_equal :disconnected, S.state
  end

  def test_failure_callbacks_and_old_lobby_departure
    BSMP::Runtime.client.join_lobby(77)
    BSMP::Runtime.client.send(:on_lobby_enter, 2, 77, false)
    assert_equal :join_failed, S.reason
    BSMP::Runtime.server.create_lobby(1, 4)
    BSMP::Runtime.server.send(:on_lobby_created, 2, 800, false)
    assert_equal :create_failed, S.reason
    guest
    BSMP::Runtime.client.send(:on_lobby_chat_update, 55, 2, 99, false)
    assert BSMP::Runtime.client.connected?
  end

  def test_host_lifecycle_claims_map_and_sends_final_messages_before_close
    $game_map = Game_Map.new
    $game_map.map_id, $game_map.events = 80, {}
    host
    assert_equal :host, S.role
    assert_equal :ready, S.state
    assert_equal 1, BSMP::MapAuthority.server_map_owners[80]
    state = []
    S.on(:leaving) { |reason| state << [BSMP::Runtime.server.running?, S.role] }
    S.on(:disconnected) { |reason| state << [BSMP::Runtime.server.running?, S.role] }
    BSMP::Runtime.server.leave_lobby
    assert_equal [[true, :host], [false, nil]], state
    assert_empty BSMP::MapAuthority.server_map_owners
    assert_nil BSMP::MapAuthority.owned_map_id
  end

  def test_error_in_subscriber_does_not_skip_other_cleanup_and_reconnect_does_not_subscribe
    guest
    log, seen = [], []
    S.on(:disconnected) { raise 'broken cleanup' }
    S.on(:disconnected) { |reason| seen << [reason, S.state, S.role] }
    counts = S.instance_variable_get(:@listeners).transform_values(&:size)
    BSMP.stub(:log, proc { |line| log << line }) do
      S.disconnect(:left)
      refute S.disconnect(:left)
      guest
      S.disconnect(:kicked)
    end
    assert_equal [[:left, :disconnected, nil], [:kicked, :disconnected, nil]], seen
    assert_equal 2, log.grep(/broken cleanup/).size
    assert_equal counts, S.instance_variable_get(:@listeners).transform_values(&:size)
  end

  def test_native_close_failure_still_cleans_local_state
    guest
    logs = []
    BSMP.stub(:log, proc { |line| logs << line }) do
      SteamAPI.stub(:leave_lobby, proc { |id| raise 'native close failed' }) { S.disconnect }
    end
    refute BSMP::Runtime.client.connected?
    assert_equal :disconnected, S.state
    assert_equal 1, logs.size
  end

  def test_peer_departure_is_order_independent_for_ownership_and_gates
    host
    S.peer_joined(10, 'A')
    S.peer_joined(20, 'B')
    BSMP::Runtime.players[10].map_id = BSMP::Runtime.players[20].map_id = 80
    BSMP::Runtime.server.clients = [BSMP::ServerClient.new(10, 0), BSMP::ServerClient.new(20, 0)]
    BSMP::MapAuthority.server_map_owners[80] = 10
    BSMP::ReadyGate.host_add('gate', 1)
    BSMP::ReadyGate.host_add('gate', 20)
    run = {:source => 10}
    BSMP::AutorunMirror.instance_variable_set(:@runs, {:run => run})
    S.instance_variable_get(:@listeners)[:peer_left].reverse!
    BSMP::Runtime.server.delete_client(BSMP::Runtime.server.find_client(10))
    assert_nil BSMP::Runtime.players[10]
    assert_equal 20, BSMP::MapAuthority.server_map_owners[80]
    assert BSMP::ReadyGate.done?('gate')
    assert run[:cancelled]
    assert_equal 1, S.peer_count
    count = $sent.size
    S.peer_left(10)
    assert_equal count, $sent.size
  end

  def test_disconnect_clears_pending_battle_and_caches_even_on_title
    guest
    battle = BSMP::Battle
    battle.pending = {:troop_id => 7}
    battle.pending_roster = [99, []]
    battle.pending_mirror_ce = 12
    battle.cache_battle_win(80, 7)
    BSMP::ReadyGate.mark_completed('gate')
    BSMP::WorldPolicy.applied_mode = :blacklist
    S.disconnect
    assert_nil battle.pending
    assert_nil battle.pending_roster
    assert_nil battle.pending_mirror_ce
    refute battle.battle_won?(80, 7)
    refute BSMP::ReadyGate.completed?('gate')
    assert_nil BSMP::WorldPolicy.instance_variable_get(:@applied_mode)
  end

  def test_guest_disconnect_during_equip_aborts_on_safe_update_without_waiting_for_result
    guest
    BSMP::Battle.begin_client_session
    $game_temp = Game_Temp.new
    class << $game_temp; attr_accessor :battle_equip; end
    $game_temp.battle_equip = true
    cleared, destinations = [], []
    $game_party = Object.new
    $game_party.define_singleton_method(:on_battle_end) { cleared << :party }
    $game_troop = Object.new
    $game_troop.define_singleton_method(:on_battle_end) { cleared << :troop }
    scene = Scene_Base.new # a non-battle subscene, with the game's equip flag
    SceneManager.stub(:scene, scene) do
      SceneManager.stub(:goto, proc { |klass| destinations << klass }) do
        S.disconnect(:host_left)
        refute BSMP::Battle.client_session?
        assert_empty destinations
        assert_empty cleared
        S.flush_deferred
      end
    end
    assert_equal [Scene_Map], destinations
    assert_equal [:party, :troop], cleared
    refute $game_temp.battle_equip
  end

  def test_disconnect_unblocks_remote_input_and_peer_departure_autoresolves_only_its_owner
    host
    proxy = Struct.new(:bsmp_owner).new(10)
    input = BSMP::BattleInput
    input.instance_variable_set(:@awaiting, proxy)
    choices = []
    input.stub(:fallback_auto, proc { |actor| choices << actor }) do
      input.peer_left(20)
      assert_empty choices
      input.peer_left(10)
      assert_equal [proxy], choices
      S.disconnect
    end
    refute input.awaiting?
    scene = Object.new
    scene.define_singleton_method(:next_command) { choices << :next }
    input.resume_local(scene)
    input.resume_local(scene)
    assert_equal :next, choices.last
    assert_equal 1, choices.count(:next)
  end

  def test_blocking_sync_stops_immediately_when_host_disappears
    guest
    frames = []
    S.on(:sync_frame) { frames << S.state }
    $native_callback = proc { BSMP::Runtime.client.send(:on_lobby_chat_update, 77, 2, 99, false) }
    BSMP::UI.stub(:update_sync_overlay, nil) { S.sync_world_blocking }
    assert_equal :disconnected, S.state
    assert_equal 1, $painted
    refute S.syncing?
    assert_equal [:disconnected, :disconnected], frames
  end

  def test_blocking_sync_requests_fresh_snapshot_and_applies_it_with_overlay_frame
    guest
    applied = []
    $incoming << [99, BasicNetworkPacket.new(P::WORLD_SNAPSHOT, 99, BSMP::Wire.pack('fresh'))]
    BSMP::UI.stub(:update_sync_overlay, nil) do
      BSMP::WorldSnapshot.stub(:ready?, true) do
        BSMP::WorldSnapshot.stub(:load, proc { |blob| assert_operator $painted, :>=, 1; applied << blob; true }) { S.sync_world_blocking }
      end
    end
    assert_equal ['fresh'], applied
    assert_equal :ready, S.state
    assert_includes sent_types, P::WORLD_REQUEST
    refute S.syncing?
  end

  def test_blocking_sync_timeout_clears_overlay_and_keeps_retry_possible
    guest
    BSMP::UI.stub(:update_sync_overlay, nil) { S.sync_world_blocking }
    assert_equal S::AWAIT_TIMEOUT, $painted
    refute S.syncing?
    assert_equal :synchronizing, S.state
    S.update
    assert S.syncing?
  end

  def test_duplicate_hello_does_not_duplicate_presence_or_snapshot
    host
    BSMP::WorldSnapshot.stub(:ready?, true) do
      BSMP::WorldSnapshot.stub(:dump, 'world') do
        2.times { BSMP::Runtime.server.send(:on_packet_read, 20, BasicNetworkPacket.new(P::HANDSHAKE_HELLO, 0, BSMP::Wire.pack(BSMP::Handshake.hello))) }
      end
    end
    assert_equal 1, S.peer_count
    assert_equal 1, BSMP::Runtime.players.size
    assert_equal 1, BSMP::Runtime.server.clients.size
    assert_equal 1, sent_types.count(P::WORLD_SNAPSHOT)
    assert_equal 2, sent_types.count(P::HANDSHAKE_WELCOME)
    welcomes = $sent.select { |args| args[2].type == P::HANDSHAKE_WELCOME }
    assert_equal ["20;9;2;7;#{BSMP::Handshake.data_hash_field}", "20;9;2;7;#{BSMP::Handshake.data_hash_field}"], welcomes.map { |args| BSMP::Wire.unpack(args[2].data) }
    assert_empty BSMP::Chat.history
  end

  def test_local_identity_is_authenticated_by_welcome_and_cleared_on_exit
    guest(false)
    ['', '20', '0;5;2;7', '-20;9;2;7', '20garbage;5;2;7', '20;6;2;bad'].each { |data| receive(P::HANDSHAKE_WELCOME, data) }
    assert_nil S.local_id
    assert_equal :connecting, S.state
    receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{BSMP::Handshake.data_hash_field}", 777) # A non-host cannot assign our ID.
    assert_nil S.local_id
    receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{BSMP::Handshake.data_hash_field}")
    assert_equal 20, S.local_id
    receive(P::HANDSHAKE_WELCOME, "30;9;2;7;#{BSMP::Handshake.data_hash_field}") # Duplicate WELCOME cannot reassign it.
    assert_equal 20, S.local_id
    S.disconnect
    assert_nil S.local_id
    host
    assert_equal BSMP::Runtime.server.server_user_id, S.local_id
  end
  def test_pending_disconnect_never_runs_local_battle_actions_before_deferred_exit
    guest
    BSMP::Battle.begin_client_session
    scene = Scene_Battle.new
    acted, destinations = [], []
    SceneManager.stub(:scene, scene) do
      SceneManager.stub(:goto, proc { |klass| destinations << klass }) do
        scene.stub(:bsmp_battle_scene_update, proc { acted << :local_action }) do
          S.disconnect(:host_left)
          # Calls the actual Runtime safe point through Scene_Base#update.
          BSMP::Runtime.stub(:update, nil) { scene.update }
        end
      end
    end
    assert_empty acted
    assert_equal [Scene_Map], destinations
    refute BSMP::Battle.disconnect_pending?
  end

  def test_message_consensus_recounts_departure_independently_of_player_cleanup
    host
    BSMP::Battle.begin_host_session
    S.peer_joined(10, 'A')
    S.peer_joined(20, 'B')
    BSMP::BattleMsg.host_add('line', 1)
    BSMP::BattleMsg.host_add('line', 20)
    refute BSMP::BattleMsg.closed?('line')
    S.instance_variable_get(:@listeners)[:peer_left].reverse!
    S.peer_left(10)
    assert BSMP::BattleMsg.closed?('line')
  end

  def test_loopback_console_client_preserves_host_session
    host
    ExecutorEnvironment.make_test_client
    assert_equal :host, S.role
    assert_equal :ready, S.state
    assert BSMP::Runtime.server.running?
    assert BSMP::Runtime.client.connected?
    assert_equal 1, BSMP::Runtime.client.read_channel_id
    refute_includes $native, [:leave, 800]
    S.disconnect
    assert_equal 0, BSMP::Runtime.client.read_channel_id
    assert_equal [[:leave, 800]], $native.select { |entry| entry[0] == :leave }
  end

  class WaitWindow
    attr_accessor :text, :progress, :z, :waiting
    attr_reader :disposed
    def update; end
    def place_popup(*); self; end
    def dispose; @disposed = true; end
  end

  def test_gate_wait_cancels_even_if_reconnect_happens_before_fiber_resumes
    host
    S.peer_joined(10, 'A')
    window = WaitWindow.new
    BSMP::Progress_Window.stub(:new, window) do
      waiter = Fiber.new { Game_Interpreter.new.bsmp_ready_gate('old_gate', false) }
      waiter.resume
      assert waiter.alive?
      S.disconnect
      host
      S.peer_joined(20, 'B')
      assert_equal true, waiter.resume
      refute waiter.alive?
    end
    assert window.disposed
    refute BSMP::ReadyGate.completed?('old_gate')
  end

  def test_message_wait_cancels_on_reconnect_without_waiting_for_old_ack
    host
    BSMP::Battle.begin_host_session
    S.peer_joined(10, 'A')
    window = WaitWindow.new
    BSMP::Progress_Window.stub(:new, window) do
      waiter = Fiber.new { BSMP::BattleMsg.wait_consensus('old_line') }
      waiter.resume
      assert waiter.alive?
      S.disconnect
      host
      BSMP::Battle.begin_host_session
      S.peer_joined(20, 'B')
      waiter.resume
      refute waiter.alive?
    end
    assert window.disposed
  end

  def test_snapshot_overlay_is_painted_even_when_network_pumps_run_without_scene_update
    guest
    trace = []
    window = Object.new
    window.define_singleton_method(:refresh_caption) { |*| }
    window.define_singleton_method(:recenter) { }
    window.define_singleton_method(:update) { trace << :window }
    window.define_singleton_method(:dispose) { trace << :dispose }
    BSMP::Sync_Window.stub(:new, window) do
      Graphics.stub(:update, proc { trace << :paint }) do
        BSMP::WorldSnapshot.stub(:ready?, true) do
          BSMP::WorldSnapshot.stub(:load, proc { |data| trace << :load; true }) do
            receive(P::WORLD_SNAPSHOT, 'world')
            2.times { BSMP::Runtime.net_pump }
            BSMP::UI.update_sync_overlay
          end
        end
      end
    end
    assert_equal [:window, :paint, :window, :load, :dispose], trace
    assert_nil BSMP::UI.instance_variable_get(:@sync_window)
  end

  def test_join_overlay_appears_before_transport_and_closes_after_failed_sync
    window = Struct.new(:caption, :disposed).new
    def window.refresh_caption(text, waiting); self.caption = text; end
    def window.recenter; end
    def window.update; end
    def window.dispose; self.disposed = true; end
    BSMP::Sync_Window.stub(:new, window) do
      BSMP::Runtime.client.join_lobby(77)
      refute BSMP::Runtime.client.connected?
      BSMP::Runtime.net_pump
      assert_equal BSMP.t('bsmp.connect_caption'), window.caption
      BSMP::Runtime.client.send(:on_lobby_enter, 1, 77, false)
      BSMP::Runtime.net_pump
      assert_equal BSMP.t('bsmp.connect_caption'), window.caption
      receive(P::HANDSHAKE_WELCOME, "20;9;2;7;#{BSMP::Handshake.data_hash_field}")
      BSMP::Runtime.net_pump
      assert_equal BSMP.t('bsmp.sync_caption'), window.caption
      S.disconnect(:host_left)
      S.flush_deferred
      assert window.disposed
      assert_nil BSMP::UI.instance_variable_get(:@sync_window)
    end
  end

end
