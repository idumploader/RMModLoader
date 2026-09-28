require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
Dir[File.expand_path('../mod_loader/scripts/*BSMP*.rb', __dir__)].sort_by { |p| File.basename(p).to_i }.each { |p| load p }
Tone = Struct.new(:red, :green, :blue, :gray)

class BSMPBattleStateCodecTest < Minitest::Test
  E = BSMP::Battle::StateSync
  A = BSMP::BattleParty::StateSync
  ENEMY = '-10.20.30.40;0,90,30,55.5,3:2,12,0'
  PARTY = '99.7,90,30,55.5,3:2,2:1:4'
  State = Struct.new(:id, :steps_to_remove)

  class Battler
    attr_accessor :id, :hp, :mp, :ap, :enemy_id
    attr_reader :changes, :collapses
    def initialize
      @id, @hp, @mp, @ap, @enemy_id = 7, 90, 30, 55.5, 12
      @states, @state_turns = [3], {3 => 2}
      @buffs, @buff_turns = [0, 0, 1, 0, 0, 0, 0, 0], {2 => 4}
      @hidden, @changes, @collapses = false, [], 0
    end
    def states; @states.map { |id| State.new(id, 9) }; end
    def hidden?; @hidden; end
    def hide; @changes << :hide; @hidden = true; end
    def appear; @changes << :appear; @hidden = false; end
    def alive?; @hp > 0; end
    def dead?; !alive?; end
    def transform(id); @changes << [:transform, id]; @enemy_id = id; @hp = 999; end
    def perform_collapse_effect; @collapses += 1; end
  end

  class Screen
    attr_reader :tone, :changes
    def initialize(tone); @tone, @changes = tone, []; end
    def start_tone_change(tone, frames); @tone = tone; @changes << [tone, frames]; end
  end

  def setup
    BSMP.settings.reset
    @enemy = Battler.new
    @screen = Screen.new(Tone.new(-10, 20, 30, 40))
    $game_troop = Struct.new(:members, :screen).new([@enemy], @screen)
    $data_states = {3 => State.new(3, 9)}
    $bsmp_players = BSMP::Players.new
    $bsmp_battle_proxies = []
    BSMP::Battle.begin_client_session
  end

  def teardown
    BSMP::Battle.abort_sessions
  end

  def test_existing_full_wire_bytes_and_decoding_fractional_ap
    assert_equal ENEMY, E.encode($game_troop)
    assert_equal [[-10, 20, 30, 40], [[0, 90, 30, 55, '3:2', 12, false]]], E.decode(ENEMY)
    assert_equal PARTY, A.encode([@enemy], 99)
    assert_equal [[99, 7, 90, 30, 55, '3:2', '2:1:4']], A.decode(PARTY)
    assert_equal [[99, 7, 90, 30, 55, '', '']], A.decode('99.7,90,30,55,,')
    assert_equal [[0, 0, 0, 0], []], E.decode('0.0.0.0')
  end

  def test_incomplete_and_malformed_enemy_snapshots_are_rejected_and_logged
    bad = ['', '0.0.0', '0.0.0.0.extra', '0.0.x.0', '0.0.0.0;',
      '0.0.0.0;0,90,30,55', '0.0.0.0;0,90,30,55,,12',
      '0.0.0.0;0,90,30,55,,12,', '0.0.0.0;0,90,30,55,,12,2',
      '0.0.0.0;0,90,30,55,,12,0,extra', '0.0.0.0;-1,90,30,55,,12,0',
      '0.0.0.0;0,,30,55,,12,0', '0.0.0.0;0,90,30,bad,,12,0',
      '0.0.0.0;0,90,30,55,3,12,0', '0.0.0.0;0,90,30,55,3:,12,0']
    logs = []
    BSMP.stub(:log_invalid_packet, proc { |*args| logs << args }) do
      bad.each { |data| assert_nil E.decode(data), data }
    end
    assert_equal bad.size, logs.size
    assert logs.all? { |type, reason, data| type == 'BATTLE_SYNC' && !reason.empty? }
    assert_equal bad, logs.map(&:last)
  end

  def test_incomplete_and_malformed_party_snapshots_are_rejected_and_logged
    bad = ['', '99.7,90,30,55,', '99.7,90,30,55', '99.7,90,30,55,,,extra',
      '99.7,,30,55,,', '99,90,30,55,,', '99.7.8,90,30,55,,', '99.7,90,30,bad,,',
      '99.7,90,30,55,3,', '99.7,90,30,55,,2:1', '99.7,90,30,55,,8:1:4',
      '99.7,90,30,55,,2::4', PARTY + ';']
    logs = []
    BSMP.stub(:log_invalid_packet, proc { |*args| logs << args }) do
      bad.each { |data| assert_nil A.decode(data), data }
    end
    assert_equal bad.size, logs.size
    assert logs.all? { |type, reason, data| type == 'BATTLE_PARTY_SYNC' && !reason.empty? }
  end

  def test_bad_later_enemy_entry_does_not_apply_tone_transform_or_heartbeat
    BSMP::Battle.instance_variable_set(:@starve, 25)
    data = '1.2.3.4;0,10,20,30,3:1,15,1;1,2'
    logs = []
    BSMP.stub(:log_invalid_packet, proc { |*args| logs << args }) do
      BSMP::Events.on_battle_sync(BasicNetworkPacket.new(25, 99, data))
    end
    assert_equal 90, @enemy.hp
    assert_empty @enemy.changes
    assert_empty @screen.changes
    assert_equal 25, BSMP::Battle.instance_variable_get(:@starve)
    assert_equal 1, logs.size
  end

  def test_valid_enemy_snapshot_transforms_before_state_and_mirrors_visibility
    BSMP::Events.on_battle_sync(BasicNetworkPacket.new(25, 99, '1.2.3.4;0,10,20,30,,15,1'))
    assert_equal [[:transform, 15], :hide], @enemy.changes
    assert_equal [10, 20, 30], [@enemy.hp, @enemy.mp, @enemy.ap]
    assert_equal [], @enemy.instance_variable_get(:@states)
    assert_equal Tone.new(1, 2, 3, 4), @screen.tone
    BSMP::Events.on_battle_sync(BasicNetworkPacket.new(25, 99, '1.2.3.4;0,0,20,30,3:2,15,0'))
    assert_equal :appear, @enemy.changes.last
    assert_equal({3 => 2}, @enemy.instance_variable_get(:@state_turns))
    assert_equal 1, @enemy.collapses
  end

  def proxy(id, owner)
    actor = Game_BSMPProxyActor.allocate
    actor.bsmp_owner = owner
    actor.instance_variable_set(:@id, id)
    actor.instance_variable_set(:@hp, 90)
    class << actor
      def id; @id; end
    end
    actor
  end

  def test_bad_party_entry_cannot_update_or_prune_other_actors
    first, second = proxy(7, 99), proxy(8, 99)
    $bsmp_battle_proxies = [first, second]
    logs = []
    BSMP.stub(:log_invalid_packet, proc { |*args| logs << args }) do
      BSMP::BattleParty.apply_party_state('99.7,10,20,30,,;99.8,10')
    end
    assert_equal 90, first.instance_variable_get(:@hp)
    assert_equal [first, second], $bsmp_battle_proxies
    assert_equal 1, logs.size
  end

  def test_valid_party_snapshot_clears_effects_and_prunes_only_seen_owners
    first, removed, other = proxy(7, 99), proxy(8, 99), proxy(9, 88)
    first.instance_variable_set(:@states, [3])
    first.instance_variable_set(:@buffs, [1] * 8)
    first.instance_variable_set(:@tp, 42)
    $bsmp_battle_proxies = [first, removed, other]
    BSMP::BattleParty.apply_party_state('99.7,10,20,30,,')
    assert_equal [first, other], $bsmp_battle_proxies
    assert_equal [], first.instance_variable_get(:@states)
    assert_equal [0] * 8, first.instance_variable_get(:@buffs)
    assert_equal 42, first.instance_variable_get(:@tp) # TP is outside live sync
    BSMP::BattleParty.apply_party_state('99.7,11,22,33,3:2,2:-1:4')
    assert_equal({3 => 9}, first.instance_variable_get(:@state_steps))
    assert_equal(-1, first.instance_variable_get(:@buffs)[2])
    assert_equal({2 => 4}, first.instance_variable_get(:@buff_turns))
  end

  def test_invalid_packet_diagnostic_uses_regular_log_without_packet_trace
    BSMP.settings.log_to_file = true
    BSMP.settings.debug_packets = false
    lines = []
    BSMP.stub(:file_log, proc { |line| lines << line }) { A.decode('99.7,10') }
    assert_equal 1, lines.size
    assert_includes lines[0], 'BATTLE_PARTY_SYNC'
    assert_includes lines[0], 'expected six fields'
    assert_includes lines[0], '99.7,10'
  end
end
