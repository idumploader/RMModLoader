require 'minitest/autorun'
require_relative 'support/bsmp_rgss'

# Positioning surface of RGSS: moveto wraps even on non-looping maps.
class Game_Character
  attr_reader :x, :y, :real_x, :real_y

  def initialize
    @x = @y = @real_x = @real_y = 0
  end

  def moveto(x, y)
    @x = @real_x = x % $game_map.width
    @y = @real_y = y % $game_map.height
  end
end

load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPPlayerPositionTest < Minitest::Test
  P = BSMP::Protocol

  def setup
    @old_player, @old_map, @old_party = $game_player, $game_map, $game_party
    @old_players = BSMP::Runtime.players
    $game_map = Struct.new(:map_id, :width, :height).new(1, 20, 15)
    $game_party = nil
    $game_player = Object.new
    def $game_player.reserve_transfer(*args); @transfer = args; end
    def $game_player.transfer; @transfer; end
    def $game_player.send_pos_packet; end
    BSMP::Runtime.players = BSMP::Players.new
    BSMP::Runtime.players.add(42, 'Host')
    @peer = BSMP::Runtime.players[42]
  end

  def teardown
    $game_player, $game_map, $game_party = @old_player, @old_map, @old_party
    BSMP::Runtime.players = @old_players
  end

  def receive_position(data)
    BSMP::Players.on_player_changed_pos(BasicNetworkPacket.new(P::PLAYER_CHANGED_POS, 42, data))
  end

  def receive_map(id)
    BSMP::Players.on_player_changed_map(BasicNetworkPacket.new(P::PLAYER_CHANGED_MAP, 42, "#{id};Forest"))
  end

  def assert_position(x, y, real_x = x, real_y = y)
    assert_equal [x, y, real_x, real_y], [@peer.x, @peer.y, @peer.real_x, @peer.real_y]
  end

  def assert_teleport(map, x, y)
    BSMP::Runtime.stub(:network_running?, true) do
      assert BSMP::PlayersMenu.teleport_to(42)
    end
    assert_equal [map, x, y, 0], $game_player.transfer
  end

  def test_initial_position_before_map_announcement_keeps_remote_coordinates
    # Presence announces position before map; the peer's map is still unknown.
    receive_position('73;46')
    assert_position(73, 46)
    receive_map(2)
    assert_teleport(2, 73, 46)
  end

  def test_off_map_updates_supply_latest_teleport_destination
    receive_map(2)
    receive_position('73;46')
    receive_position('74;47')
    assert_position(74, 47)
    assert_teleport(2, 74, 47)
  end

  def test_departing_peer_replaces_coordinates_from_previous_map
    receive_map(1)
    receive_position('8;9')
    receive_map(2)
    receive_position('73;46')
    assert_position(73, 46)
    assert_teleport(2, 73, 46)
  end

  def test_position_without_a_loaded_map_does_not_use_map_geometry
    receive_map(2)
    $game_map = nil
    receive_position('73;46')
    assert_position(73, 46)
    $game_map = Struct.new(:map_id).new(0)
    receive_position('74;47')
    assert_position(74, 47)
  end

  def test_same_map_corrections_still_glide_and_large_jumps_snap
    receive_map(1)
    receive_position('8;9')
    assert_position(8, 9)
    receive_position('9;10')
    assert_position(9, 10, 8, 9)
    receive_position('16;12')
    assert_position(16, 12)
    assert_teleport(1, 16, 12)
  end

  def test_off_map_steps_do_not_simulate_movement_on_local_geometry
    receive_map(2)
    receive_position('73;46')
    SceneManager.stub(:scene_is?, true) do
      # The engine fixture has no passability or directional map methods: any
      # attempt to simulate these steps against the local map would fail.
      BSMP::Players.on_player_moved(BasicNetworkPacket.new(P::PLAYER_MOVED, 42, '6'))
      BSMP::Players.on_player_moved_diag(BasicNetworkPacket.new(P::PLAYER_MOVED_DIAG, 42, '6;2'))
    end
    assert_position(73, 46)
  end
end
