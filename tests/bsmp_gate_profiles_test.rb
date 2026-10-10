require 'minitest/autorun'
require 'json'
module BSMP; end
load File.expand_path('../mod_loader/bsmp/config.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/story/gate_profiles.rb', __dir__)

class BSMPGateProfilesTest < Minitest::Test
  G = BSMP::GateProfiles
  Command = Struct.new(:code, :indent, :parameters)
  def teardown; G.build_index; end

  def test_defaults_group_reverse_index_and_optional_page
    G.build_index(5 => {:all_pages => {:events => [7, 9]},
                   :specific => {:events => [3], :page => 2, :story => false}})
    [7, 9].each do |event|
      [0, 2, 5].each do |page|
        gate = G.match(5, event, page)
        assert_equal '5:all_pages', gate[:id]
        assert_equal true, gate[:story]
      end
    end
    assert_equal false, G.match(5, 3, 2)[:story]
    assert_nil G.match(5, 3, 0)
    assert_nil G.match(6, 7, 0)
    assert_nil G.match(5, 7, 0, :menu => 0, :branch => 0)
  end

  def test_invalid_and_ambiguous_profiles_fail_during_load
    [{}, {:events => []}, {:events => 1}, {:events => [0]}, {:events => [1, 1]},
     {:events => [1], :page => -1}, {:events => [1], :story => nil},
     {:events => [1], :predicate => true}, {:events => [1], :choice => false},
     {:events => [1], :choice => {:branch => 0}},
     {:events => [1], :choice => {:menu => 0, :branch => -1}},
     {:events => [1], :autorun => nil}, {:events => [1], :autorun => true},
     {:events => [1], :page => 2, :autorun => true, :story => false},
     {:events => [1], :page => 2, :autorun => true, :predicate => proc { true }},
     {:events => [1], :page => 2, :autorun => true, :choice => {:menu => 0, :branch => 0}},
     {:region => 1, :autorun => true},
     {:events => [1], :region => 1}, {:region => 0}, {:region => 64},
     {:region => 1, :page => 0}, {:region => 1, :story => true},
     {:region => 1, :choice => {:menu => 0, :branch => 0}},
     {:tiles => []}, {:tiles => [[1, -1]]}, {:tiles => [[1, 2, 3]]},
     {:tiles => [[1, 2], [1, 2]]}, {:tiles => [[1, 2]], :region => 1},
     {:events => [1], :typo => true}].each do |options|
      assert_raises(ArgumentError, options.inspect) { G.build_index(5 => {:bad => options}) }
    end
    assert_raises(ArgumentError) do
      G.build_index(5 => {:all => {:events => [1]}, :page => {:events => [1], :page => 2}})
    end
    assert_raises(ArgumentError) do
      G.build_index(5 => {:same => {:events => [1]}, 'same' => {:events => [2]}})
    end
    # Entry and selected-branch profiles can coexist on the same page.
    G.build_index(5 => {:entry => {:events => [1]}, :choice => {:events => [1], :choice => {:menu => 0, :branch => 0}}})
    assert_equal 2, G.for_event(5, 1).size
  end

  def test_map002_autorun_gate_is_limited_to_the_post_selection_page
    assert G.autorun?(2, 1, 2)
    assert G.match(2, 1, 2)[:story]
    refute G.autorun?(2, 1, 0)
    refute G.autorun?(2, 1, 1)
    refute G.autorun?(2, 2, 2)
    refute G.autorun?(80, 99, 0)
  end

  def test_map085_nancy_intro_uses_one_gate_for_both_touch_tiles
    assert_equal '85:nancy_intro', G.match(85, 47, 0)[:id]
    assert_equal '85:nancy_intro', G.match(85, 57, 0)[:id]
    assert_nil G.match(85, 47, 1)
  end

  def test_spatial_profiles_are_separate_from_event_pages
    G.build_index(92 => {:region_gate => {:region => 1}, :tile_gate => {:tiles => [[76, 14], [76, 15]]}})
    assert_empty G.for_event(92, 1)
    assert_nil G.match(92, 1, 0)
    assert_equal ['92:tile_gate', '92:region_gate'], G.at_position(92, 76, 14, 1).map { |p| p[:id] }
    assert_equal false, G.find('92:region_gate')[:story]
    assert_empty G.at_position(93, 76, 14, 1)
    assert_raises(ArgumentError) { G.build_index(92 => {:a => {:region => 1}, :b => {:region => 1}}) }
    assert_raises(ArgumentError) { G.build_index(92 => {:a => {:tiles => [[1, 2]]}, :b => {:tiles => [[1, 2]]}}) }
  end

  def test_original_menu_addresses_survive_nested_and_merged_choice_layout
    rows = [[102, 0, [['A', 'B'], 0]], [402, 0, [0, 'A']],
      [102, 1, [['nested'], 0]], [402, 1, [0, 'nested']], [900, 2, []], [404, 1, []],
      [402, 0, [1, 'B']], [900, 1, []], [404, 0, []],
      [102, 0, [['merged'], 0]], [402, 0, [0, 'merged']], [900, 1, []], [404, 0, []], [0, 0, []]]
    list = rows.map { |row| Command.new(*row) }
    assert_equal({:menu => 0, :branch => 1}, G.choice_at(list, 6))
    assert_equal({:menu => 1, :branch => 0}, G.choice_at(list, 3))
    assert_equal({:menu => 2, :branch => 0}, G.choice_at(list, 10))
    assert_equal [2, 6], G.branch_range(list, :menu => 0, :branch => 0)
    assert_nil G.choice_at(list, 0)
  end

  def test_real_rose_branch_calls_ce900_without_replaying_prefix
    data = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_gates.json', __dir__)))
    list = data['108/1/3'].map { |row| Command.new(*row) }
    gate = G.match(108, 1, 3, :menu => 1, :branch => 1)
    range = G.branch_range(list, gate[:choice])
    assert_equal [194, 196], range
    assert_equal [[117, [900]], [0, []]], list[range[0]...range[1]].map { |c| [c.code, c.parameters] }
    assert_nil G.match(108, 1, 2, gate[:choice])
  end
end
