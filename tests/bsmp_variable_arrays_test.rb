require 'minitest/autorun'
BasicNetworkPacket = Struct.new(:type, :from_id, :data)
module BSMP; end
load File.expand_path('../mod_loader/scripts/1203 - BSMP Protocol.rb', __dir__)
module BSMP
  module World
    def self.shared_variable?(id); id != 2; end
    def self.encode_variable_fact(id, value)
      $encoded += 1
      Marshal.dump([id, value])
    end
  end
end
class Game_Variables
  def initialize; @data = []; end
  def [](id); @data[id] || 0; end
  def []=(id, value); @data[id] = value; end
end
def bsmp_network_running?; $network; end
def bsmp_send_packet(packet); $sent << Marshal.load(packet.data); end
path = File.expand_path('../mod_loader/scripts/1240 - BSMP Hooks.rb', __dir__)
source = File.read(path)
start = source.index('module BSMP::VariableArraySnapshots')
finish = source.index('class Game_SelfSwitches', start)
eval(source[start...finish], TOPLEVEL_BINDING, path)

class VariableArrayTest < Minitest::Test
  def setup
    $network = true
    $bsmp_applying_fact = false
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
    $bsmp_applying_fact = true
    @vars[1] = [1]
    $bsmp_applying_fact = false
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
