require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
module BSMP; end
load File.expand_path('../mod_loader/bsmp/network/protocol.rb', __dir__)
module BSMP
  module WorldPolicy
    def self.shared_variable?(id); id != 2; end

  end
end
class Game_Variables
  def initialize; @data = []; end
  def [](id); @data[id] || 0; end
  def []=(id, value); @data[id] = value; end
end
module BSMP::Runtime; def self.network_running?; $network; end; end
module BSMP::Runtime; def self.send_packet(packet); $sent << Marshal.load(packet.data); end; end
load File.expand_path('../mod_loader/bsmp/world/world_sync.rb', __dir__)
module BSMP::WorldSync
    def self.encode_variable_fact(id, value)
      $encoded += 1
      Marshal.dump([id, value])
    end
end

class VariableArrayTest < Minitest::Test
  def setup
    $network = true
    BSMP::WorldSync.applying_fact = false
    $sent = []
    $encoded = 0
    @vars = Game_Variables.new
  end

  def clear_packets
    $sent.clear
    $encoded = 0
  end

  def test_unchanged_arrays_do_not_serialize
    @vars[1] = Array.new(1000, 0)
    clear_packets
    10.times { @vars.bsmp_poll_array_changes }
    assert_equal 0, $encoded
    assert_empty $sent
  end

  def test_nested_array_and_string_mutations
    value = [[1], 'abc']
    @vars[1] = value
    assert_same value, @vars[1]
    clear_packets
    value[0] << 2
    value[1].replace('xyz')
    @vars.bsmp_poll_array_changes
    assert_equal [[1, [[1, 2], 'xyz']]], $sent
    @vars.bsmp_poll_array_changes
    assert_equal 1, $encoded
    value[0].clear
    @vars.bsmp_poll_array_changes
    assert_equal [1, [[], 'xyz']], $sent.last
  end

  def test_received_value_does_not_echo_but_later_mutation_sends
    BSMP::WorldSync.applying_fact = true
    @vars[1] = [1]
    BSMP::WorldSync.applying_fact = false
    @vars.bsmp_poll_array_changes
    assert_equal 0, $encoded
    @vars[1] << 2
    @vars.bsmp_poll_array_changes
    assert_equal [[1, [1, 2]]], $sent
  end

  def test_replacements_types_and_personal_variables
    @vars[1] = [1]
    @vars[1] = 4
    @vars[1] = [1]
    @vars[2] = [9]
    clear_packets
    @vars[1][0] = 1.0
    @vars[2] << 10
    @vars.bsmp_poll_array_changes
    assert_equal [[1, [1.0]]], $sent
    assert_equal 1, $encoded
  end

  def test_save_load_drops_cache_and_rebuilds_for_new_object
    @vars.instance_variable_set(:@bsmp_array_facts, {1 => 'legacy'})
    @vars[1] = [[1], 'a']
    assert_equal [:@data], @vars.instance_variables
    loaded = Marshal.load(Marshal.dump(@vars))
    clear_packets
    loaded.bsmp_poll_array_changes
    assert_equal [[1, [[1], 'a']]], $sent
    loaded.bsmp_poll_array_changes
    assert_equal 1, $encoded
    assert_equal [:@data], loaded.instance_variables
  end

  def test_offline_assignment_is_not_serialized
    $network = false
    @vars[1] = [1]
    @vars[1] << 2
    @vars.bsmp_poll_array_changes
    assert_equal 0, $encoded
    $network = true
    @vars.bsmp_poll_array_changes
    assert_equal [[1, [1, 2]]], $sent
  end
end
