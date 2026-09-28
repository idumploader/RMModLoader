require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
Dir[File.expand_path('../mod_loader/scripts/*BSMP*.rb', __dir__)].sort_by { |p| File.basename(p).to_i }.each { |p| load p }

class BSMPMobCodecTest < Minitest::Test
  C = BSMP::Mobs::Snapshot
  A = BSMP::MapAuthority
  ENTRY = '7,1,2,6,128,5,0,1'

  def test_exact_wire_format_and_required_fields
    fields = [7, 1, 2, 6, 128, 5, 0, 1]
    assert_equal ENTRY, C.encode_entry(*fields)
    assert_equal '80;' + ENTRY, C.encode(80, [ENTRY])
    assert_equal [80, [fields]], C.decode('80;' + ENTRY)
    ['7,1,2,6', '7,1,2,6,128,5,0', '7,1,2,6,128,5,0,',
     '7,1,2,6,,5,0,1', ENTRY + ',9'].each { |data| assert_nil C.decode_entry(data) }
  end

  def test_display_cache_and_handoff_accept_the_same_entries
    event = Object.new
    event.instance_variable_set(:@forming, false)
    class << event
      attr_accessor :received
      def bsmp_apply_sync(*args); @received = args; end
    end
    $game_map = Game_Map.new
    $game_map.map_id, $game_map.events = 80, {7 => event}
    A.map_owner_here = false
    A.server_map_mob_cache.clear
    BSMP.stub(:host?, true) do
      ['7,1,2,6', '7,1,2,6,128,5,0', ENTRY + ',9'].each do |data|
        packet = BasicNetworkPacket.new(21, 42, '80;' + data)
        BSMP::Mobs.on_mob_sync(packet)
        A.cache_mob_snapshot_from_packet(packet)
        A.apply_mob_snapshot([data])
        assert_nil event.received
        refute A.server_map_mob_cache[80].key?(7)
      end
      packet = BasicNetworkPacket.new(21, 42, '80;' + ENTRY)
      BSMP::Mobs.on_mob_sync(packet)
      assert_equal [1, 2, 6, 128, 5, 0], event.received
      assert event.instance_variable_get(:@forming)
      A.cache_mob_snapshot_from_packet(packet)
      assert_equal({:x => 1, :y => 2, :dir => 6, :op => 128, :speed => 5,
                    :trans => 0, :forming => true}, A.server_map_mob_cache[80][7])
      event.received = nil
      event.instance_variable_set(:@forming, false)
      A.apply_mob_snapshot([ENTRY])
      assert_equal [1, 2, 6, 128, 5, 0], event.received
      assert event.instance_variable_get(:@forming)
    end
  end
end
