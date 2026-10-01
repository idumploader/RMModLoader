require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPMobBroadcastTest < Minitest::Test
  INTERVAL = BSMP::Config::MOB_SYNC_INTERVAL
  SNAPSHOT = [21, '80;7,1,2,6,128,5,0,1']
  Event = Struct.new(:id, :x, :y, :direction, :bsmp_base_opacity,
    :move_speed, :transparent, :opacity, :balloon_id, :mover) do
    def bsmp_mover?; mover; end
  end

  def setup
    BSMP.settings.reset
    BSMP::Mobs.reset_simulation
    @packets = []
    @mover = Event.new(7, 1, 2, 6, 128, 5, false, 64, 0, true)
    @mover.instance_variable_set(:@forming, true)
    @static = Event.new(8, 9, 10, 2, 255, 4, false, 255, 0, false)
    @map = Game_Map.new
    @map.map_id, @map.events = 80, {7 => @mover, 8 => @static}
    $game_map = @map
    @peer = Struct.new(:map_id).new(80)
    BSMP::Runtime.players = Struct.new(:bsmp_players).new({42 => @peer})
    BSMP::MapAuthority.map_owner_here = true
  end

  def advance(broadcaster, frames = INTERVAL, without_sprites = false)
    send_packet = proc { |packet| @packets << [packet.type, packet.data] }
    BSMP::Runtime.stub(:send_packet, send_packet) do
      frames.times { broadcaster.update(without_sprites) }
    end
  end

  def test_interval_and_exact_snapshot_include_only_movers_with_base_opacity
    sprites = BSMP::Mobs::Broadcaster.new
    advance(sprites, INTERVAL - 1)
    assert_empty @packets
    advance(sprites, 1)
    assert_equal [SNAPSHOT], @packets
    @packets.clear
    advance(sprites)
    assert_equal [SNAPSHOT], @packets
  end

  def test_absent_map_and_non_owner_pause_the_interval
    sprites = BSMP::Mobs::Broadcaster.new
    advance(sprites, INTERVAL - 1)
    BSMP::MapAuthority.map_owner_here = false
    advance(sprites, INTERVAL * 2)
    assert_empty @packets
    BSMP::MapAuthority.map_owner_here = true
    $game_map = nil
    advance(sprites, INTERVAL * 2)
    assert_empty @packets
    $game_map = @map
    advance(sprites, 1)
    assert_equal [SNAPSHOT], @packets
  end

  def test_without_a_peer_on_the_map_sending_stops_but_the_interval_continues
    sprites = BSMP::Mobs::Broadcaster.new
    @peer.map_id = 81
    advance(sprites, INTERVAL - 1)
    assert_empty @packets
    @peer.map_id = 80
    advance(sprites, 1)
    assert_equal [SNAPSHOT], @packets
    @packets.clear
    BSMP::Runtime.players = nil
    advance(sprites)
    assert_empty @packets
  end

  def test_static_event_balloons_send_on_change_and_rearm_after_zero
    @map.events = {8 => @static}
    sprites = BSMP::Mobs::Broadcaster.new
    @static.balloon_id = 1
    advance(sprites)
    assert_equal [[22, '80;8;1']], @packets
    @packets.clear
    advance(sprites)
    assert_empty @packets
    @static.balloon_id = 3
    advance(sprites)
    assert_equal [[22, '80;8;3']], @packets
    @packets.clear
    @static.balloon_id = 0
    advance(sprites)
    assert_empty @packets
    @static.balloon_id = 3
    advance(sprites)
    assert_equal [[22, '80;8;3']], @packets
  end

  def test_broadcaster_survives_menu_spriteset_recreation_and_resets_with_map
    @mover.balloon_id = 1
    first = BSMP::Mobs.broadcaster
    advance(first)
    assert_equal [[22, '80;7;1'], SNAPSHOT], @packets
    @packets.clear
    Spriteset_Map.new
    assert_same first, BSMP::Mobs.broadcaster
    advance(first)
    assert_equal [SNAPSHOT], @packets
    @packets.clear
    $game_map = @map.dup
    second = BSMP::Mobs.broadcaster
    refute_same first, second
    advance(second, INTERVAL - 1)
    assert_empty @packets
    advance(second, 1)
    assert_equal [[22, '80;7;1'], SNAPSHOT], @packets
    $game_map.map_id = 81
    refute_same second, BSMP::Mobs.broadcaster
    BSMP::Mobs.reset_simulation
    refute_same first, BSMP::Mobs.broadcaster
  end

  def test_menu_consumes_delivered_balloons_without_a_sprite
    broadcaster = BSMP::Mobs::Broadcaster.new
    2.times do
      @packets.clear
      @mover.balloon_id = 1
      advance(broadcaster, INTERVAL, true)
      assert_equal [[22, '80;7;1'], SNAPSHOT], @packets
      assert_equal 0, @mover.balloon_id
    end
  end
end
