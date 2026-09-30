require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
require_relative 'support/bsmp_world_state'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPWorldTest < Minitest::Test
  W = BSMP::WorldSnapshot
  P = BSMP::WorldPolicy
  A = BSMP::MapAuthority
  EXTRAS = W.instance_variable_get(:@extras).dup
  AFTER_APPLY = W.instance_variable_get(:@after_apply).dup

  def setup
    BSMP.settings.reset
    BSMPWorldState.setup(:whitelist)
    P.applied_mode = nil
    W.instance_variable_set(:@extras, EXTRAS.dup)
    W.instance_variable_set(:@after_apply, AFTER_APPLY.dup)
    BSMP::BonfireRespawn.reset_session
    BSMP::WorldSync.applying_fact = false
    BSMP::Runtime.players = BSMP::Players.new
    A.server_map_owners.clear
    A.server_map_mob_cache.clear
    A.map_owner_here, A.owned_map_id = false, nil
  end

  # Captured from World at 704de79 before splitting it, using BSMPWorldState.
  def golden(mode)
    [File.read(File.expand_path("fixtures/bsmp_world_#{mode}.hex", __dir__)).strip].pack('H*')
  end

  def test_pre_refactor_bytes_and_roundtrip_in_both_modes
    # Keep the historical core fixture independent of new optional extensions.
    W.instance_variable_set(:@extras, EXTRAS.reject { |key, _| [:event_locks, :loot].include?(key) })
    [:whitelist, :blacklist].each do |mode|
      BSMPWorldState.setup(mode)
      assert_equal golden(mode), W.dump
      assert W.load(golden(mode))
      assert_equal golden(mode), W.dump
      assert_equal mode, P.sync_mode
      assert $game_map.need_refresh
      assert $game_variables.writes.all? { |write| write[2] }
      assert_equal false, BSMP::WorldSync.applying_fact
    end
  end

  def test_host_mode_and_personal_state_are_preserved
    BSMP.settings.world_sync_mode = :blacklist
    $game_variables[1] = 999
    $game_variables[7] = 123
    $game_variables[8] = 777
    $game_switches[2] = false
    $game_switches[8] = false
    assert W.load(golden(:whitelist))
    assert_equal :whitelist, P.sync_mode
    assert_equal 999, $game_variables[1]
    assert_equal 777, $game_variables[8]
    assert_equal 0, $game_variables[7]
    assert_equal false, $game_switches[2]
    assert_equal false, $game_switches[8]
    assert_equal [true, false, nil, 1.25, [128, 'x']], $game_variables[6]
    assert W.load(golden(:blacklist))
    assert_equal :blacklist, P.sync_mode
    assert_equal 999, $game_variables[1]
    assert_equal 999, $game_variables[8]
    assert_equal true, $game_switches[8]
  end

  def test_bonfire_extra_applies_after_guard_and_only_once_per_join
    $game_map.map_id = 99
    $game_variables[1], $game_variables[2], $game_variables[3] = 1, 2, 99
    $game_variables.writes.clear
    BSMP.stub(:guest?, true) do
      BSMP::Runtime.client.stub(:server_user_id, 77) do
        assert W.load(golden(:whitelist))
        assert_equal [12, 13, 80], [1, 2, 3].map { |id| $game_variables[id] }
        assert_equal [[80, 10, 11, 6]], $game_player.transfers
        personal_writes = $game_variables.writes.select { |write| [1, 2, 3].include?(write[0]) }
        assert_equal [false, false, false], personal_writes.map { |write| write[2] }
        assert W.load(golden(:whitelist))
        assert_equal 1, $game_player.transfers.size
        BSMP::BonfireRespawn.reset_session
        assert W.load(golden(:whitelist))
        assert_equal 2, $game_player.transfers.size
      end
    end
  end

  def test_extra_callbacks_unknown_keys_and_missing_legacy_section
    trace = []
    W.register_extra(:known, proc { "\x00\xff".b }, proc { |bytes| trace << [bytes, BSMP::WorldSync.applying_fact] })
    W.register_extra(:unknown, proc { 'future' }, proc { raise 'must be skipped' })
    blob = W.dump
    W.instance_variable_get(:@extras).delete(:unknown)
    W.after_apply { raise 'ignored callback failure' }
    W.after_apply { trace << BSMP::WorldSync.applying_fact }
    assert W.load(blob)
    assert_equal [["\x00\xff".b, true], false], trace
    W.instance_variable_set(:@extras, {})
    legacy = W.dump[0...-1] # omit the empty extras count (older sender)
    assert W.load(legacy)
  end

  def test_apply_failure_releases_guard_without_firing_after_apply
    fired = false
    W.after_apply { fired = true }
    W.stub(:load_variables, proc { |*| raise 'load failure' }) do
      assert_raises(RuntimeError) { W.load(golden(:whitelist)) }
    end
    assert_equal false, BSMP::WorldSync.applying_fact
    assert_equal false, fired
  end

  def test_live_variable_packet_uses_the_unchanged_value_codec
    bytes = [7, 2, 3, 0, 129, 1, 1, 2, 195, 169, 5].pack('C*')
    assert_equal bytes, BSMP::WorldSync.encode_variable_fact(7, [-65, 'é', nil])
    assert_equal [7, [-65, 'é', nil]], BSMP::WorldSync.decode_variable_fact(bytes)
  end

  def test_ownership_release_reassigns_lowest_peer_with_cached_mobs
    $game_map.map_id = 99
    peer = Struct.new(:map_id)
    BSMP::Runtime.players = Struct.new(:bsmp_players).new({30 => peer.new(80), 20 => peer.new(80)})
    delivered = []
    BSMP.stub(:host?, true) do
      BSMP::Runtime.server.stub(:server_user_id, 1) do
        BSMP::Runtime.server.stub(:find_client, proc { |id| id }) do
          BSMP::Runtime.server.stub(:send_packet_to, proc { |id, packet| delivered << [id, packet.type, packet.data] }) do
            assert A.claim_map(80, 10)
            refute A.claim_map(80, 20)
            assert A.claim_map(80, 10)
            A.cache_mob_snapshot_from_packet(BasicNetworkPacket.new(21, 10, '80;7,1,2,6,128,4,0,1'))
            A.handle_ownership_release(99, 80)
            assert_equal 10, A.server_map_owners[80]
            A.handle_player_leaved(10)
            assert_equal 20, A.server_map_owners[80]
            assert_equal [[20, 41, '80;1;7,1,2,6,128,4,0,1']], delivered
          end
        end
      end
    end
  end

  def test_autorun_authority_requires_map_owner
    A.server_map_owners[80] = 42
    assert A.sender_owns_map?(BasicNetworkPacket.new(57, 42, '80;7;0;run'))
    refute A.sender_owns_map?(BasicNetworkPacket.new(58, 99, '80;run;1;0'))
    refute A.sender_owns_map?(BasicNetworkPacket.new(57, 42, '81;7;0;run'))
  end

  def test_net_consumes_ownership_packets_without_relay_and_caches_before_mob_relay
    trace = []
    server = BSMP::Runtime.server
    peer = BSMP::ServerClient.new(42, 0)
    server.stub(:find_client, peer) do
      BSMP.stub(:host?, true) do
        A.stub(:handle_ownership_request, proc { |id, map| trace << [:claim, id, map] }) do
          server.stub(:send_packet_to_all_except, proc { |packet, excluded| trace << [:relay, packet.type, A.server_map_mob_cache.key?(80), excluded.user_id] }) do
            server.send(:on_packet_read, 42, BasicNetworkPacket.new(40, 0, BSMP::Wire.pack('80')))
            assert_equal [[:claim, 42, 80]], trace
            server.send(:on_packet_read, 42, BasicNetworkPacket.new(21, 0, BSMP::Wire.pack('80;7,1,2,6,128,4,0,1')))
            assert_equal [[:claim, 42, 80], [:relay, 21, true, 42]], trace
          end
        end
      end
    end
  end

  def test_gameover_suppression_retains_off_scene_nonowner_condition
    scene = Scene_Base.new
    trace = []
    scene.stub(:bsmp_world_check_gameover, proc { trace << :check }) do
      SceneManager.stub(:bsmp_world_goto, proc { |klass| trace << klass }) do
        BSMP::Runtime.stub(:network_running?, true) do
          A.map_owner_here = false
          scene.check_gameover
          SceneManager.goto(Scene_Gameover)
          assert_empty trace
          SceneManager.goto(Scene_Map)
          assert_equal [Scene_Map], trace
          A.map_owner_here = true
          scene.check_gameover
          SceneManager.goto(Scene_Gameover)
          assert_equal [Scene_Map, :check, Scene_Gameover], trace
        end
        A.map_owner_here = false
        BSMP::Runtime.stub(:network_running?, false) { scene.check_gameover }
        assert_equal :check, trace.last
      end
    end
  end

  def test_guest_waits_for_map_grant_and_ignores_reply_for_previous_map
    sent = []
    A.owned_map_id, A.map_owner_here = 93, true
    BSMP.stub(:host?, false) do
      BSMP.stub(:guest?, true) do
        BSMP::Runtime.stub(:send_packet, proc { |packet| sent << packet }) do
          A.on_map_setup(108)
          refute A.map_owner_here?
          A.on_map_ownership_reply(BasicNetworkPacket.new(23, 1, '93;1'))
          refute A.map_owner_here?
          assert_equal 108, A.owned_map_id
          A.on_map_ownership_reply(BasicNetworkPacket.new(23, 1, '108;0'))
          refute A.map_owner_here?
          A.on_map_ownership_reply(BasicNetworkPacket.new(23, 1, '108;1'))
          assert A.map_owner_here?
        end
      end
    end
    assert_equal [BSMP::Protocol::MAP_OWNERSHIP_RELEASE, BSMP::Protocol::MAP_OWNERSHIP_REQUEST], sent.map(&:type)
  end

  def test_latched_autorun_is_rechecked_before_start_and_unconditional_story_is_owned
    event = Game_Event.new
    event.instance_variable_set(:@id, 5)
    event.instance_variable_set(:@trigger, 3)
    event.instance_variable_set(:@bsmp_world_owned, false)
    event.instance_variable_set(:@starting, true)
    $game_map = Game_Map.new
    $game_map.map_id, $game_map.events = 169, {5 => event}
    consumed = []
    original = proc { consumed << event if event.instance_variable_get(:@starting) }
    BSMP::Runtime.stub(:network_running?, true) do
      $game_map.stub(:bsmp_world_setup_starting_map_event, original) do
        assert event.bsmp_profiled_story_event?
        assert BSMP::AutorunMirror.eligible?(event)
        $game_map.setup_starting_map_event
        assert_empty consumed
        A.map_owner_here = true
        event.instance_variable_set(:@starting, true)
        $game_map.setup_starting_map_event
        assert_equal [event], consumed
      end
    end
  end
end
