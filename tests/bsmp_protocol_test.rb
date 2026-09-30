require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require_relative 'support/bsmp_rgss'

BSMP_SCRIPTS = [File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)]
# Observe registration through the actual Bootstrap, before feature files execute.
REGISTRATION_WRITES = Hash.new(0)
registration_trace = TracePoint.new(:end) do |event|
  next unless event.path.end_with?('/bsmp/protocol.rb') && event.self.is_a?(Module) && event.self.name == 'BSMP::Events'
  BSMP::Events::HANDLERS.each_key { |id| REGISTRATION_WRITES[id] += 1 }
  class << BSMP::Events::HANDLERS
    def []=(id, handler)
      REGISTRATION_WRITES[id] += 1
      super
    end
  end
end
registration_trace.enable do
  BSMP_SCRIPTS.each { |path| load path }
end

class BSMPProtocolTest < Minitest::Test
  P = BSMP::Protocol
  def setup
    BSMP::WorldSync.applying_fact = BSMP::Loot.applying_loot = false
    $game_map = nil
    $game_party = Game_Party.new
    $gains, $spirits = [], []
    BSMP.settings.reset
  end

  def dispatch(type, data, from = 42)
    BSMP::Events.on_packet(BasicNetworkPacket.new(type, from, data))
  end

  def test_runtime_state_does_not_leak_into_kernel_or_globals
    assert_empty global_variables.grep(/^\$bsmp_/)
    helpers = [:bsmp_send_packet, :bsmp_network_running?, :bsmp_net_pump,
               :bsmp_read_packets, :bsmp_update_ping]
    assert_empty Object.private_instance_methods & helpers
    refute BSMP.const_defined?(:Packet, false)
  end

  def test_packet_ids_match_the_existing_wire_protocol
    names = %w[
      INVALID_PACKET PLAYER_JOINED PLAYER_MOVED PLAYER_CHANGED_POS PLAYER_CHANGED_NICK
      PLAYER_CHANGED_SPEED PLAYER_CHANGED_CHARACTER PLAYER_CHANGED_MAP PLAYER_MOVED_DIAG
      PLAYER_LEAVED SAVE_CONTENTS_PART HANDSHAKE_HELLO HANDSHAKE_WELCOME HANDSHAKE_REJECT
      WORLD_SNAPSHOT SWITCH_CHANGED VARIABLE_CHANGED SELF_SWITCH_CHANGED PLAYER_PING
      LOOT_GAIN WORLD_REQUEST MOB_SYNC MOB_BALLOON MOB_ERASE BATTLE_START BATTLE_END
      BATTLE_SYNC BATTLE_ANIM BATTLE_RESULT BATTLE_FLASH BATTLE_WHITEN BATTLE_SHAKE
      BATTLE_ACTOR BATTLE_PARTY_SYNC BATTLE_INPUT_REQUEST BATTLE_INPUT
      RESERVED RESERVED RESERVED RESERVED
      MAP_OWNERSHIP_REQUEST MAP_OWNERSHIP_REPLY MAP_OWNERSHIP_RELEASE BATTLE_REQUEST
      MIRROR_CE READY_GATE READY_GATE_CANCEL READY_GATE_SYNC BATTLE_MSG_SHOW BATTLE_MSG_ACK
      BATTLE_MSG_CLOSE BATTLE_LOG SPIRIT_GAIN BATTLE_BACK STORY_TRANSFER LOOT_CLAIM KICK
      AUTORUN_START AUTORUN_BATTLE_RESULT HEARTBEAT CHAT
      EVENT_LOCK_REQUEST EVENT_LOCK_REPLY EVENT_LOCK_RELEASE EVENT_LOCK_CANCEL
      STORY_STEP STORY_VOTE STORY_SEQUENCE
    ]
    names.each_with_index do |name, id|
      next if name == 'RESERVED'
      assert_equal id, P.const_get(name), name
    end
    assert_nil dispatch(9999, 'unknown')
    assert_nil dispatch(10, 'legacy no-op')
  end

  def test_registered_packet_set_and_single_registration
    expected = (1..67).to_a - [4, 36, 37, 38, 39]
    assert_equal expected, BSMP::Events::HANDLERS.keys.sort
    assert_equal({}, REGISTRATION_WRITES.select { |id, count| count != 1 })
    assert_same BSMP::Players, BSMP::Events::HANDLERS[1][:client].receiver
    assert_same BSMP::Loot, BSMP::Events::HANDLERS[19][:server].receiver
    assert_same BSMP::Mobs, BSMP::Events::HANDLERS[21][:server].receiver
    assert_same BSMP::WorldSync, BSMP::Events::HANDLERS[15][:server].receiver
    before = REGISTRATION_WRITES.dup
    listeners = BSMP::Session.instance_variable_get(:@listeners).transform_values(&:size)
    BSMP_SCRIPTS.each { |path| load path }
    assert_equal before, REGISTRATION_WRITES
    assert_equal listeners, BSMP::Session.instance_variable_get(:@listeners).transform_values(&:size)
  end

  def test_without_steam_all_scripts_skip_cleanly
    program = 'ARGV.each { |path| load path }; abort "BSMP was defined" if defined?(BSMP)'
    out, err, status = Open3.capture3(RbConfig.ruby, '-e', program, *BSMP_SCRIPTS)
    assert status.success?, out + err
  end

  def test_wire_bytes_and_native_copy
    assert_equal "\x00x;y".b, BSMP::Wire.pack('x;y')
    assert_equal 'x;y', BSMP::Wire.unpack("\x00x;y".b)
    payload = 'a' * 300
    assert_equal [1, 120, 218, 75, 76, 28, 5, 196, 2, 0, 216, 168, 113, 173].pack('C*'), BSMP::Wire.pack(payload)
    assert_equal payload, BSMP::Wire.unpack(BSMP::Wire.pack(payload))
    packet = BasicNetworkPacket.new(6, 42, 'Игрок')
    BSMP::Wire.send_framed(7, 0, packet, 8)
    assert_equal 'Игрок', packet.data
    assert_equal [7, 0, 8], [$wire_send[0], $wire_send[1], $wire_send[3]]
    assert_equal 'Игрок'.b, BSMP::Wire.unpack($wire_send[2].data)
  end

  def test_settings_and_handshake_defaults
    assert_equal 1, BSMP.settings.lobby_type
    assert_equal 300, BSMP.settings.battle_watchdog_frames
    assert_equal 7200, BSMP.settings.battle_input_timeout_frames
    peer = {:major => 2, :minor => 6, :accept_min => 6, :accept_max => 6}
    BSMP.settings.check_game = BSMP.settings.check_data_hash = false
    assert BSMP::Handshake.validate(peer)[0]
    assert_equal ['2', '6', '6', '6'], BSMP::Handshake.hello.split(';')[0, 4]
    refute BSMP::Handshake.validate(peer.merge(:minor => 5, :accept_min => 5, :accept_max => 5))[0]
    refute BSMP::Handshake.validate(peer.merge(:minor => 4, :accept_min => 4, :accept_max => 4))[0]
    refute BSMP::Handshake.validate(peer.merge(:minor => 3, :accept_min => 3, :accept_max => 3))[0]
    refute BSMP::Handshake.validate(peer.merge(:minor => 2, :accept_min => 2, :accept_max => 2))[0]
    refute BSMP::Handshake.validate(peer.merge(:minor => 1, :accept_min => 1, :accept_max => 1))[0]
    assert_equal [false, 'protocol major 1 != 2'], BSMP::Handshake.validate(peer.merge(:major => 1))
    refute BSMP::Handshake.validate(peer.merge(:major => 3))[0]
    refute BSMP::Handshake.validate(peer.merge(:minor => 0))[0]
    refute BSMP::Handshake.validate(peer.merge(:accept_min => 0, :accept_max => 0))[0]
  end

  def test_world_facts_and_guard_cleanup_on_exception
    $game_switches, $game_variables, $game_self_switches = {}, {}, {}
    dispatch(15, '73;1')
    dispatch(17, '80;123;A;1')
    data = BSMP::WorldSync.encode_variable_fact(77, [1, 'два'])
    dispatch(16, data)
    assert_equal true, $game_switches[73]
    assert_equal true, $game_self_switches[[80, 123, 'A']]
    assert_equal [1, 'два'], $game_variables[77]
    assert_raises(RuntimeError) { BSMP::WorldSync.apply_fact { raise 'failure' } }
    assert_equal false, BSMP::WorldSync.applying_fact
  end

  def test_loot_and_spirit_use_real_command_hooks_without_echo
    dispatch(19, '0;7;2')
    assert_equal [[126, [7, 0, 0, 2], true]], $gains
    assert_equal false, BSMP::Loot.applying_loot
    dispatch(19, '0;7;0')
    assert_equal 1, $gains.size
    dispatch(52, '9')
    assert_equal [[9, true]], $spirits
    assert_equal false, BSMP::WorldSync.applying_fact
  end

  def test_player_data_dispatch_and_departure_decorator
    BSMP::Runtime.players = BSMP::Players.new
    BSMP::AutorunMirror.reset
    BSMP::ReadyGate.reset
    dispatch(1, 'Игрок')
    dispatch(6, 'Actor;2;Новое имя')
    dispatch(7, '80;Локация')
    dispatch(18, '24')
    player = BSMP::Runtime.players[42]
    assert_equal ['Actor', 2, 'Новое имя', 80, 'Локация', 24],
                 [player.character_name, player.character_index, player.nickname, player.map_id, player.location_name, player.ping]
    run = {:source => 42}
    BSMP::AutorunMirror.instance_variable_set(:@runs, {'pending' => run})
    dispatch(9, '')
    assert run[:cancelled]
    assert_nil BSMP::Runtime.players[42]
  end

  def test_mob_packets_require_complete_state_and_keep_map_filter
    event = Object.new
    class << event
      attr_accessor :balloon_id, :received, :erased
      def bsmp_apply_sync(*args); self.received = args; end
      def erase; self.erased = true; end
    end
    event.instance_variable_set(:@forming, false)
    $game_map = Game_Map.new
    $game_map.map_id, $game_map.events = 80, {7 => event}
    BSMP::MapAuthority.instance_variable_set(:@map_owner_here, false)
    dispatch(21, '80;7,1,2,6')
    assert_nil event.received
    dispatch(21, '80;7,3,4,2,128,5,1,1')
    assert_equal [3, 4, 2, 128, 5, 1], event.received
    assert event.instance_variable_get(:@forming)
    dispatch(22, '81;7;3')
    assert_nil event.balloon_id
    dispatch(22, '80;7;3')
    assert_equal 3, event.balloon_id
    dispatch(23, '80;7')
    assert event.erased
  end
  def test_map_update_and_dispose_keep_feature_order
    trace = []
    map = Spriteset_Map.new
    map.stub(:bsmp_orig_update, proc { trace << :engine }) do
      map.stub(:bsmp_reconcile_players, proc { trace << :players }) do
        map.stub(:bsmp_broadcast_mobs, proc { trace << :mobs }) do
          map.stub(:update_bsmp_status, proc { trace << :windows }) do
            BSMP::PlayerMarkers.stub(:update, proc { |*| trace << :markers }) { map.update }
          end
        end
      end
    end
    assert_equal [:engine, :players, :mobs, :windows, :markers], trace
    trace.clear
    map.stub(:bsmp_orig_dispose, proc { trace << :engine }) do
      map.stub(:dispose_bsmp_windows, proc { trace << :windows }) do
        BSMP::PlayerMarkers.stub(:dispose_all, proc { |*| trace << :markers }) { map.dispose }
      end
    end
    assert_equal [:markers, :windows, :engine], trace
  end

  def test_runtime_keeps_host_heartbeat_outside_battle_scene
    trace = []
    old_variables = $game_variables
    $game_variables = Object.new
    $game_variables.define_singleton_method(:bsmp_poll_array_changes) { trace << :arrays }
    BSMP::Runtime.stub(:net_pump, proc { trace << :network }) do
      BSMP::Runtime.stub(:update_ping, proc { trace << :ping }) do
        BSMP::Battle.stub(:host_session?, true) do
          BSMP::Battle.stub(:host_broadcast_state, proc { trace << :heartbeat }) do
            BSMP::UI.stub(:update_sync_overlay, proc { trace << :overlay }) do
              BSMP::Runtime.update
            end
          end
        end
      end
    end
    assert_equal [:network, :arrays, :ping, :heartbeat, :overlay], trace
  ensure
    $game_variables = old_variables
  end

  def test_wait_pumps_network_before_heartbeat_and_party
    trace = []
    scene = Scene_Battle.new
    scene.stub(:bsmp_battle_scene_update_for_wait, proc { trace << :engine_wait }) do
      scene.stub(:bsmp_party_pump, proc { trace << :party }) do
        BSMP::Runtime.stub(:net_pump, proc { trace << :network }) do
          BSMP::Battle.stub(:host_session?, true) do
            BSMP::Battle.stub(:host_broadcast_state, proc { trace << :heartbeat }) do
              BSMP::Battle.stub(:host_reannounce_battle, proc { trace << :reannounce }) do
                scene.update_for_wait
              end
            end
          end
        end
      end
    end
    assert_equal [:engine_wait, :network, :heartbeat, :reannounce, :party], trace
  end

  def test_network_pump_reads_server_then_client_and_announces
    trace = []
    server, client = BSMP::Runtime.server, BSMP::Runtime.client
    server.stub(:running?, true) do
      client.stub(:connected?, true) do
        SteamAPI.stub(:run_callbacks, proc { trace << :callbacks }) do
          server.stub(:read_packets, proc { trace << :server }) do
            client.stub(:read_packets, proc { trace << :client }) do
              BSMP::Session.stub(:update, proc { trace << :announce }) { BSMP::Runtime.net_pump }
            end
          end
        end
      end
    end
    assert_equal [:callbacks, :server, :client, :announce], trace
  end

  def test_load_sync_precedes_gate_reset_and_preserves_failed_load_behavior
    [true, false].each do |result|
      trace = []
      DataManager.stub(:bsmp_orig_load_game, proc { |index| trace << [:load, index]; result }) do
        BSMP::Runtime.client.stub(:connected?, true) do
          BSMP::Session.stub(:sync_world_blocking, proc { trace << :sync }) do
            BSMP::ReadyGate.stub(:reset_map, proc { trace << :gate_reset }) do
              assert_equal result, DataManager.load_game(3)
            end
          end
        end
      end
      assert_equal(result ? [[:load, 3], :sync, :gate_reset] : [[:load, 3], :sync], trace)
    end
    trace = []
    DataManager.stub(:bsmp_orig_setup_new_game, proc { trace << :new_game }) do
      BSMP::Runtime.client.stub(:connected?, true) do
        BSMP::Session.stub(:sync_world_blocking, proc { trace << :sync }) do
          BSMP::ReadyGate.stub(:reset_map, proc { trace << :gate_reset }) { DataManager.setup_new_game }
        end
      end
    end
    assert_equal [:new_game, :sync, :gate_reset], trace
  end

end
