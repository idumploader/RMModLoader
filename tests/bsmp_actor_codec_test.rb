require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
Dir[File.expand_path('../mod_loader/scripts/*BSMP*.rb', __dir__)].sort_by { |p| File.basename(p).to_i }.each { |p| load p }

class BSMPActorCodecTest < Minitest::Test
  C = BSMP::BattleParty::ActorSnapshot
  GOLDEN = '7;Герой;Actor;2;Face;1;100;40;12;13;14;15;16;17;90;30;4;55;;1'
  Actor = Struct.new(:id, :name, :character_name, :character_index, :face_name,
                    :face_index, :hp, :mp, :tp, :ap, :states) do
    def param(index); [100, 40, 12, 13, 14, 15, 16, 17][index]; end
    def auto_battle?; true; end
  end

  def setup
    $bsmp_battle_proxies = []
    $data_states = {}
  end

  def test_existing_full_wire_format_and_empty_states
    actor = Actor.new(7, 'Герой', 'Actor', 2, 'Face', 1, 90, 30, 4, 55, [])
    assert_equal GOLDEN, C.encode(actor)
    assert_equal [7, 'Герой', ['Actor', 2, 'Face', 1],
                  [100, 40, 12, 13, 14, 15, 16, 17], ['90', '30', '4', '55', ''], true], C.decode(GOLDEN)
    fields = GOLDEN.split(';', -1)
    [1, 2, 4].each { |index| fields[index] = '' }
    fields[19] = '0'
    decoded = C.decode(fields.join(';'))
    assert_equal '', decoded[1]
    assert_equal ['', 2, '', 1], decoded[2]
    assert_equal false, decoded[5]
  end

  def test_missing_extra_empty_and_invalid_flag_fields_are_rejected
    fields = GOLDEN.split(';', -1)
    assert_nil C.decode(fields[0, 19].join(';'))
    assert_nil C.decode(GOLDEN + ';extra')
    assert_nil C.decode(nil)
    ([0, 3, 5] + (6..17).to_a + [19]).each do |index|
      bad = fields.dup
      bad[index] = ''
      assert_nil C.decode(bad.join(';')), "empty required field #{index}"
    end
    ['2', 'false'].each do |flag|
      bad = fields.dup
      bad[19] = flag
      assert_nil C.decode(bad.join(';'))
    end
  end

  def test_creation_and_refresh_apply_flag_without_resetting_live_state
    proxy = Game_BSMPProxyActor.allocate
    class << proxy
      attr_reader :starts, :graphics
      def id; 7; end
      def set_graphic(*args); @graphics = args; end
      def on_battle_start; @starts = (@starts || 0) + 1; end
    end
    Game_BSMPProxyActor.stub(:new, proxy) { BSMP::BattleParty.apply_snapshot(99, GOLDEN) }
    assert_equal [proxy], $bsmp_battle_proxies
    assert_equal 99, proxy.bsmp_owner
    assert proxy.auto_battle?
    assert_equal ['Actor', 2, 'Face', 1], proxy.graphics
    assert_equal 90, proxy.instance_variable_get(:@hp)
    assert_equal [], proxy.instance_variable_get(:@states)
    assert_equal 1, proxy.starts
    proxy.instance_variable_set(:@hp, 12)
    proxy.instance_variable_set(:@states, [3])
    updated = GOLDEN.split(';', -1)
    updated[1], updated[19] = 'Новое имя', '0'
    BSMP::BattleParty.apply_snapshot(99, updated.join(';'))
    refute proxy.auto_battle?
    assert_equal 'Новое имя', proxy.instance_variable_get(:@name)
    assert_equal 12, proxy.instance_variable_get(:@hp)
    assert_equal [3], proxy.instance_variable_get(:@states)
    assert_equal 1, proxy.starts
    # An old 19-field resend cannot retain a stale AI flag or partially update identity.
    updated[1] = 'Ignored'
    BSMP::BattleParty.apply_snapshot(99, updated[0, 19].join(';'))
    assert_equal 'Новое имя', proxy.instance_variable_get(:@name)
    assert_equal 1, $bsmp_battle_proxies.size
  end
end
