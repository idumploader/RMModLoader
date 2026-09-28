require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPPresenceCodecTest < Minitest::Test
  P = BSMP::Protocol
  def setup
    @old_player, @old_map = $game_player, $game_map
    actor = Struct.new(:name).new('Игрок')
    $game_player = Struct.new(:actor, :character_name, :character_index, :x, :y, :move_speed).
      new(actor, 'Actor', 2, 10, 20, 4)
    $game_map = Struct.new(:map_id, :display_name).new(80, 'Башня; верх')
  end

  def teardown
    $game_player, $game_map = @old_player, @old_map
  end

  def test_client_and_host_share_payloads_without_mutating_previous_packets
    guest_packets, host_packets = [], []
    client = BSMP::Client.new
    server = BSMP::Server.new
    server.instance_variable_set(:@server_user_id, 42)
    target = Object.new
    client.stub(:send_packet, proc { |p| guest_packets << p }) do
      assert client.update_player_data
    end
    server.stub(:send_packet_to, proc { |to, p| assert_same target, to; host_packets << p }) do
      assert server.send_joined_data_to_client(target)
    end
    expected = [[P::PLAYER_CHANGED_CHARACTER, 'Actor;2;Игрок'],
                [P::PLAYER_CHANGED_POS, '10;20'],
                [P::PLAYER_CHANGED_MAP, '80;Башня; верх'],
                [P::PLAYER_CHANGED_SPEED, '4']]
    assert_equal expected, guest_packets.map { |p| [p.type, p.data] }
    assert_equal [[P::PLAYER_JOINED, 'Игрок']] + expected, host_packets.map { |p| [p.type, p.data] }
    assert_equal [0], guest_packets.map(&:from_id).uniq
    assert_equal [42], host_packets.map(&:from_id).uniq
    assert_equal 9, (guest_packets + host_packets).map(&:object_id).uniq.size
  end

  def test_title_screen_announcement_waits_without_sending
    sent = []
    $game_player = nil
    refute BSMP::Players.announce(0) { |p| sent << p }
    $game_player = Struct.new(:actor).new(nil)
    refute BSMP::Players.announce(42, true) { |p| sent << p }
    assert_empty sent
  end

  def test_presence_codecs_keep_empty_names_but_require_all_fields
    assert_equal ['', 0, ''], BSMP::Players::Character.decode(';0;')
    assert_nil BSMP::Players::Character.decode('Actor;2')
    assert_nil BSMP::Players::Character.decode('Actor;;Name')
    assert_equal [10, 20], BSMP::Players::Position.decode('10;20')
    assert_nil BSMP::Players::Position.decode('10')
    assert_nil BSMP::Players::Position.decode('10;')
    assert_equal [80, ''], BSMP::Players::MapLocation.decode('80;')
    assert_equal [80, 'Башня; верх'], BSMP::Players::MapLocation.decode('80;Башня; верх')
    assert_nil BSMP::Players::MapLocation.decode('80')
  end
end
