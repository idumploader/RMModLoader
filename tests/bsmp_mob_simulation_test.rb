require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
require_relative 'support/bsmp_mob_engine'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class Scene_Menu < Scene_MenuBase; end
class Scene_Item < Scene_MenuBase; end
class Scene_Equip < Scene_MenuBase; end
module SceneManager
  class << self
    attr_accessor :scene
    def goto(klass); self.scene = klass.new; end
    def call(klass); goto(klass); end
    def scene_is?(klass); scene.is_a?(klass); end
  end
end

class BSMPMobSimulationTest < Minitest::Test
  P = BSMP::Protocol
  class Map < Game_Map
    attr_accessor :interpreter
    def initialize
      @map_id, @events = 80, {}
      @interpreter = Struct.new(:running) { def running?; running; end }.new(false)
    end
    def display_name; 'Forest'; end
    def round_x_with_direction(x, d); x + (d == 6 ? 1 : d == 4 ? -1 : 0); end
    def round_y_with_direction(y, d); y + (d == 2 ? 1 : d == 8 ? -1 : 0); end
  end

  def setup
    BSMP.settings.reset
    BSMP::Battle.abort_sessions
    BSMP::Battle.pending_request = nil
    BSMP::Battle.pending_roster = nil
    BSMP::Battle.battle_origin = nil
    BSMP::Session.instance_variable_set(:@deferred, [])
    BSMP::Mobs.reset_simulation
    BSMP::Players.reset_visibility
    BSMP::StoryAdmission.reset
    BSMP::MapAuthority.map_owner_here = true
    $game_map, $game_player = Map.new, Game_Player.new
    $game_party = Struct.new(:in_battle).new(false)
    $game_temp = Struct.new(:battle_equip).new(false)
    $data_troops = [nil, Object.new]
    SceneManager.scene = Scene_Menu.new
    BSMP::Runtime.players = BSMP::Players.new
    BSMP::Runtime.players.add(42, 'Guest')
    @guest = BSMP::Runtime.players[42]
    @guest.map_id, @guest.x, @guest.y = 80, 2, 0
    $game_player.x = 10
    @mob = Game_Event.new
    $game_map.events[7] = @mob
    @packets = []
  end

  def connected
    BSMP::Runtime.stub(:network_running?, true) do
      BSMP::Runtime.stub(:send_packet, proc { |p| @packets << p }) { yield }
    end
  end

  def tick_menu
    BSMP::Players.update_visibility
    BSMP::Mobs.update_menu
    BSMP::Battle.update_menu_return
  end

  def test_invisible_owner_does_not_hide_visible_guest
    $game_player.stealth_count = 150
    connected do
      @mob.update_symbol_reaction
      assert @mob.forming
      assert_same @guest, @mob.bsmp_target_player
      @mob.reaction_movement
      assert_same @guest, @mob.last_target
    end
  end

  def test_continuous_remote_steps_keep_targets_current_while_owner_is_in_menu
    BSMP::Players.on_player_moved(BasicNetworkPacket.new(P::PLAYER_MOVED, 42, '6'))
    assert_equal [3, 0], [@guest.x, @guest.y]
    BSMP::Players.on_player_moved_diag(BasicNetworkPacket.new(P::PLAYER_MOVED_DIAG, 42, '6;2'))
    assert_equal [4, 1], [@guest.x, @guest.y]
    connected { assert_same @guest, @mob.bsmp_target_player }
    @guest.map_id = 81
    BSMP::Players.on_player_moved(BasicNetworkPacket.new(P::PLAYER_MOVED, 42, '6'))
    assert_equal [4, 1], [@guest.x, @guest.y]
    @guest.map_id = 0
    BSMP::Players.on_player_moved_diag(BasicNetworkPacket.new(P::PLAYER_MOVED_DIAG, 42, '6;2'))
    assert_equal [4, 1], [@guest.x, @guest.y]
  end

  def test_runtime_drives_menu_simulation_without_any_spriteset
    BSMP::MapAuthority.owned_map_id = $game_map.map_id
    connected do
      BSMP::Runtime.stub(:net_pump, proc {}) do
        BSMP::Runtime.stub(:update_ping, proc {}) do
          BSMP::Runtime.update
        end
      end
    end
    assert_equal 1, @mob.movement_ticks
    assert_equal ['255;0;0'], @packets.select { |p| p.type == P::PLAYER_VISIBILITY }.map(&:data)
  end

  def test_map_frame_has_one_broadcast_after_engine_update_and_no_background_tick
    scene = Scene_Map.new
    SceneManager.scene = scene
    order = []
    connected do
      scene.stub(:bsmp_mob_simulation_update, proc { order << :engine; BSMP::Mobs.update_menu }) do
        BSMP::Mobs.stub(:update_map, proc { order << :broadcast }) do
          scene.bsmp_battle_map_update
        end
      end
    end
    assert_equal [:engine, :broadcast], order
    assert_equal 0, @mob.movement_ticks
  end

  def test_handoff_to_guest_owner_uses_same_menu_simulation
    BSMP::MapAuthority.map_owner_here = false
    connected { tick_menu }
    assert_equal 0, @mob.movement_ticks
    BSMP::MapAuthority.map_owner_here = true
    BSMP.stub(:host?, false) { connected { tick_menu } }
    assert_equal 1, @mob.movement_ticks
  end

  def test_invisible_guest_is_skipped_before_selecting_nearest_target
    @guest.apply_visibility(128, false, true)
    $game_player.x = 5
    connected do
      assert_same $game_player, @mob.bsmp_target_player
      assert @mob.reaction?
      @mob.reaction_movement
      assert_same $game_player, @mob.last_target
    end
  end

  def test_everyone_invisible_ends_chase_and_restores_idle_speed
    connected do
      @mob.update_symbol_reaction
      assert_equal 5, @mob.move_speed
      $game_player.stealth_count = 150
      @guest.apply_visibility(255, false, true)
      @mob.update_symbol_reaction
      assert_nil @mob.bsmp_target_player
      refute @mob.forming
      assert_equal 3, @mob.move_speed
      refute @mob.reaction?
      @mob.reaction_movement
      assert @mob.wandered
      # Visibility-distance fading still has a real observer, even with no target.
      assert_equal 2, @mob.distance_from_player
      @mob.update_symbol_opacity
      assert_equal 305, @mob.opacity
      @guest.apply_visibility(255, false, false)
      @mob.update_symbol_reaction
      assert @mob.forming
    end
  end

  def test_opacity_is_not_used_as_the_stealth_flag_and_off_map_peers_are_not_targets
    @guest.apply_visibility(0, true, false)
    connected { assert_same @guest, @mob.bsmp_target_player }
    @guest.map_id = 81
    $game_player.stealth_count = 1
    connected { assert_nil @mob.bsmp_target_player }
  end

  def test_offline_ai_retains_original_stealth_and_interpreter_pause
    $game_player.stealth_count = 1
    BSMP::Runtime.stub(:network_running?, false) { refute @mob.active_symbol_encount? }
    $game_player.reset_stealth
    $game_map.interpreter.running = true
    connected { refute @mob.active_symbol_encount? }
  end

  def test_far_from_owner_camera_mob_keeps_chasing_guest_in_nested_menu
    SceneManager.scene = Scene_Item.new
    @mob.x, @guest.x = 30, 38
    $game_player.stealth_count = 1
    connected do
      BSMP::Config::MOB_SYNC_INTERVAL.times { tick_menu }
    end
    assert_operator @mob.x, :>, 30
    assert_operator @mob.movement_ticks, :>, 0
    assert_equal 0, @mob.event_ticks
    assert @packets.any? { |p| p.type == P::MOB_SYNC }
    assert_instance_of Scene_Item, SceneManager.scene
  end

  def test_contact_closes_owner_menu_then_leaves_event_for_map_interpreter
    @guest.x = 1
    connected do
      tick_menu
      assert @mob.starting?
      assert_instance_of Scene_Menu, SceneManager.scene # deferred, not mid-update
      assert_equal 0, @mob.event_ticks
      BSMP::Session.flush_deferred
      assert_instance_of Scene_Map, SceneManager.scene
      assert @mob.starting?
    end
  end

  def test_local_player_contact_also_closes_menu
    $game_player.x = 1
    @guest.x = 10
    connected do
      tick_menu
      BSMP::Session.flush_deferred
      assert_instance_of Scene_Map, SceneManager.scene
      assert @mob.starting?
    end
  end

  def test_invisible_guest_still_triggers_contact_as_in_original_game
    @guest.x = @mob.x
    @guest.apply_visibility(128, false, true)
    $game_player.stealth_count = 1
    connected do
      tick_menu
      assert @mob.starting?
      BSMP::Session.flush_deferred
      assert_instance_of Scene_Map, SceneManager.scene
    end
  end

  def test_menu_does_not_run_npc_or_parallel_or_erased_event_updates
    npc, parallel, erased = Game_Event.new(8), Game_Event.new(9), Game_Event.new(10)
    npc.instance_variable_set(:@symbol_encount, false)
    npc.instance_variable_set(:@move_type, 1)
    parallel.instance_variable_set(:@trigger, 4)
    erased.instance_variable_set(:@erased, true)
    $game_map.events.merge!({8 => npc, 9 => parallel, 10 => erased})
    @guest.x = 5
    connected { tick_menu }
    [npc, parallel, erased].each do |event|
      assert_equal 0, event.movement_ticks
      assert_equal 0, event.event_ticks
    end
  end

  def test_nonowner_offline_solo_story_pause_and_battle_equip_do_not_simulate
    connected do
      BSMP::MapAuthority.map_owner_here = false
      tick_menu
      BSMP::MapAuthority.map_owner_here = true
      @guest.map_id = 81
      tick_menu
      @guest.map_id = 80
      BSMP::StoryAdmission.stub(:blocked?, true) { tick_menu }
      $game_map.interpreter.running = true
      tick_menu
      $game_map.interpreter.running = false
      SceneManager.scene = Scene_Equip.new
      $game_temp.battle_equip = true
      BSMP::Battle.begin_host_session
      tick_menu
    end
    $game_temp.battle_equip = false
    BSMP::Battle.abort_sessions
    BSMP::Runtime.stub(:network_running?, false) { tick_menu }
    assert_equal 0, @mob.movement_ticks
    refute @packets.any? { |p| p.type == P::MOB_SYNC }
  end

  def test_visibility_changes_in_menu_and_stealth_expiry_send_once_each
    connected do
      BSMP::Players.update_visibility
      BSMP::Players.update_visibility
      $game_player.stealth_count = 1
      BSMP::Players.update_visibility
      BSMP::Players.update_visibility
      $game_player.increase_steps
      BSMP::Players.update_visibility
    end
    assert_equal ['255;0;0', '128;0;1', '255;0;0'], @packets.map(&:data)
    connected do
      BSMP::Players.reset_visibility
      BSMP::Players.update_visibility
    end
    assert_equal 4, @packets.size
  end

  def test_visibility_receive_works_without_map_scene_and_keeps_stealth_separate
    BSMP::Events.on_packet(BasicNetworkPacket.new(P::PLAYER_VISIBILITY, 42, '255;0;1'))
    assert_equal 255, @guest.opacity
    assert @guest.bsmp_stealth?
    BSMP::Events.on_packet(BasicNetworkPacket.new(P::PLAYER_VISIBILITY, 42, '128;1;0'))
    assert_equal 128, @guest.opacity
    assert @guest.transparent
    refute @guest.bsmp_stealth?
    BSMP::Events.on_packet(BasicNetworkPacket.new(P::PLAYER_VISIBILITY, 42, '999;0;0'))
    assert_equal 128, @guest.opacity
    BSMP::Events.on_packet(BasicNetworkPacket.new(P::PLAYER_VISIBILITY, 999, '255;0;0'))
    assert_nil BSMP::Runtime.players[999]
  end

  def test_late_join_replays_existing_peer_before_visibility_even_while_stationary
    @guest.apply_visibility(128, false, true)
    server = BSMP::Server.new
    server.instance_variable_set(:@server_user_id, 1)
    target = Struct.new(:user_id).new(99)
    packets = []
    server.stub(:send_packet_to, proc { |_, packet| packets << packet }) do
      server.send_joined_data_to_client(target)
    end
    peer_packets = packets.select { |p| p.from_id == 42 }
    assert_equal P::PLAYER_JOINED, peer_packets.first.type
    assert_equal '128;0;1', peer_packets.find { |p| p.type == P::PLAYER_VISIBILITY }.data
    assert_equal '80;', peer_packets.find { |p| p.type == P::PLAYER_CHANGED_MAP }.data
  end

  def test_battle_start_pulls_nonowner_client_out_of_nested_menu
    BSMP::MapAuthority.map_owner_here = false
    SceneManager.scene = Scene_Item.new
    connected do
      BSMP::Events.on_battle_start(BasicNetworkPacket.new(P::BATTLE_START, 1, '80;1;1'))
      tick_menu
      BSMP::Session.flush_deferred
      assert_instance_of Scene_Map, SceneManager.scene
      setup = []
      BattleManager.stub(:setup, proc { |*args| setup << args }) do
        SceneManager.scene.bsmp_consume_battle_start
      end
      assert_equal [[1, true, true]], setup
      assert BSMP::Battle.client_session?
      assert_instance_of Scene_Battle, SceneManager.scene
    end
  end

  def test_battle_that_ended_before_deferred_menu_return_does_not_close_menu
    connected do
      BSMP::Events.on_battle_start(BasicNetworkPacket.new(P::BATTLE_START, 1, '80;1;1'))
      tick_menu
      BSMP::Events.on_battle_end(BasicNetworkPacket.new(P::BATTLE_END, 1, '0'))
      BSMP::Session.flush_deferred
      assert_instance_of Scene_Menu, SceneManager.scene
    end
  end

  def test_host_receiving_guest_encounter_in_menu_defers_battle_setup_until_map
    connected do
      BSMP.stub(:host?, true) do
        setups = []
        BattleManager.stub(:setup, proc { |*args| setups << args }) do
          packet = BasicNetworkPacket.new(P::BATTLE_REQUEST, 42, "1;1;0;81;7\nactor")
          BSMP::Events.on_battle_request(packet)
          BSMP::Events.on_battle_request(packet)
          assert_empty setups
          tick_menu
          BSMP::Session.flush_deferred
          assert_instance_of Scene_Map, SceneManager.scene
          assert BSMP::Battle.consume_battle_request
          assert_equal [[1, true, false]], setups
          assert_equal [81, 7], BSMP::Battle.battle_origin
          assert_equal [42, ['actor']], BSMP::Battle.pending_roster
          assert_instance_of Scene_Battle, SceneManager.scene
          refute BSMP::Battle.consume_battle_request
        end
      end
    end
  end

  def test_menu_return_is_cancelled_when_session_generation_changes
    connected do
      BSMP::Battle.pending = {:troop_id => 1, :can_escape => true}
      tick_menu
      old = BSMP::Session.generation
      BSMP::Session.instance_variable_set(:@generation, old + 1)
      BSMP::Session.flush_deferred
      assert_instance_of Scene_Menu, SceneManager.scene
    end
  end

  def test_disconnected_session_clears_queued_battle_request
    BSMP::Battle.pending_request = {:sender => 42}
    BSMP::Battle.disconnect_session
    assert_nil BSMP::Battle.pending_request
  end

  def test_local_battle_wins_over_request_received_in_same_frame
    BSMP::Battle.pending_request = {:sender => 42}
    BSMP::Battle.begin_host_session
    assert_nil BSMP::Battle.pending_request
    BSMP::Battle.end_host_session
    connected { refute BSMP::Battle.consume_battle_request }
  end

  def test_lobby_host_drops_request_when_requester_leaves_before_scene_entry
    BSMP::Battle.pending_request = {:sender => 42}
    BSMP::Session.instance_variable_set(:@peers, {42 => true})
    BSMP::Session.peer_left(42)
    assert_nil BSMP::Battle.pending_request
  end
end
