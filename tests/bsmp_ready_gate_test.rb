# Standalone gate/movement regression harness; no RGSS or network required.
require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
module BSMP; end
load File.expand_path('../mod_loader/bsmp/network/protocol.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/session.rb', __dir__)
module BSMP
  class Progress_Window
    attr_accessor :text, :progress, :waiting
    def place_popup; self; end
    def update; end
    def dispose; @disposed = true; end
    def disposed?; !!@disposed; end
  end
  def self.host?; true; end
  def self.battle_player_count; 1 + (BSMP::Runtime.players || [2]).size; end
  def self.debug_log; end
  module MapAuthority
    def self.handle_player_leaved(id); end
  end
  def self.t(*); '%d/%d'; end
end
load File.expand_path('../mod_loader/bsmp/config.rb', __dir__)
module Input
  def self.trigger?(*); $cancel; end
end
module BSMP::Runtime; def self.network_running?; $network; end; end
module BSMP::Runtime; def self.send_packet(packet); ($sent_packets ||= []) << packet; end; end
class Game_Interpreter
  attr_reader :body_position
  def initialize; @depth = 0; end
  def setup(list, event_id = 0)
    @list = list
    @map_id, @event_id, @aborted = $game_map.map_id, event_id, false
    @fiber = Fiber.new { run; @fiber = nil }
  end
  def running?; !!@fiber; end
  def update; @fiber.resume if running?; end
  def run; @body_position = [$game_player.x, $game_player.y] unless @aborted; end
  def command_115; @aborted = true; end
  def command_402
    if @branch[@indent] == @params[0]
      @branch.delete(@indent)
    else
      @index += 1 while @list[@index + 1].indent > @indent
    end
  end
  def setup_choices(params)
    @menu_params = params
  end
end

# Execute a small event with real gate hooks and the engine's index/branch rules.
class ChoiceGateInterpreter < Game_Interpreter
  Command = Struct.new(:code, :indent, :parameters)
  attr_reader :menus, :effects
  def setup(list, event_id = 7)
    super
    @list, @index, @branch, @menus, @effects = list, 0, {}, [], []
  end
  def run
    while !@aborted && @index < @list.size
      command = @list[@index]
      @indent, @params = command.indent, command.parameters
      case command.code
      when 102
        setup_choices(@params)
        @menus << @params[0]
        Fiber.yield until @branch.key?(@indent)
      when 402 then command_402
      when 900 then @effects << @params[0]
      end
      @index += 1
    end
  end
  def choose(index); @branch[@indent] = index; end
end

class ChoiceGateTest < Minitest::Test
  def setup
    BSMP::Runtime.players = [2]
    BSMP::Session.instance_variable_set(:@peers, {2 => true})
    $network, $cancel = true, false
    BSMP::Runtime.server = Struct.new(:server_user_id).new(1)
    $game_map, $game_player = Game_Map.new, Game_Player.new
    BSMP::ReadyGate.reset
    c = ChoiceGateInterpreter::Command
    @interpreter = ChoiceGateInterpreter.new
    @interpreter.setup([
      c.new(900, 0, [:before_menu]),
      c.new(102, 0, [['Leave', 'Kill'], 1]),
      c.new(402, 0, [0, 'Leave']),
      c.new(900, 1, [:leave]),
      c.new(402, 0, [1, 'Kill']),
      c.new(900, 1, [:kill]),
      c.new(404, 0, [])
    ])
    @interpreter.update
  end
  def cancel_gate
    @interpreter.choose(1)
    @interpreter.update
    assert_equal [:before_menu], @interpreter.effects
    $cancel = true
    @interpreter.update
    $cancel = false
    @interpreter.update
  end
  def test_cancel_reopens_menu_and_can_select_other_option
    cancel_gate
    assert_equal [['Leave', 'Kill'], ['Leave', 'Kill']], @interpreter.menus
    @interpreter.choose(0)
    @interpreter.update
    assert_equal [:before_menu, :leave], @interpreter.effects
    refute @interpreter.running?
  end
  def test_retry_waits_again_and_only_runs_after_consensus
    cancel_gate
    @interpreter.choose(1)
    @interpreter.update
    assert @interpreter.running?
    assert_equal [:before_menu], @interpreter.effects
    BSMP::ReadyGate.host_add("80:7:c#{BSMP::Config::CHOICE_GATE_WORDS.index('kill')}", 2)
    @interpreter.update
    assert_equal [:before_menu, :kill], @interpreter.effects
    refute @interpreter.running?
  end
  def test_repeated_cancel_never_runs_gated_branch
    3.times { cancel_gate }
    assert_equal 4, @interpreter.menus.size
    assert_equal [:before_menu], @interpreter.effects
  end
end
class Game_Map
  attr_accessor :events, :interpreter
  def initialize
    @map_id = 80
    @events = {}
    @interpreter = Game_Interpreter.new
  end
  def map_id; @map_id; end
  def display_name; 'Test map'; end
  def setup(map_id); @map_id = map_id; end
  def events_xy(x, y); @events.values.select { |e| e.x == x && e.y == y }; end
  def region_id(*); 0; end
  def round_x_with_direction(x, d); (x + {4 => -1, 6 => 1}.fetch(d, 0)) % 100; end
  def round_y_with_direction(y, d); (y + {8 => -1, 2 => 1}.fetch(d, 0)) % 100; end
end
class Game_Player
  attr_accessor :x, :y, :blocked
  def initialize; @x, @y, @direction = 89, 17, 6; end
  def set_direction(d); @direction = d; end
  def reverse_dir(d); 10 - d; end
  def moving?; false; end
  def passable?(*); !@blocked; end
  def diagonal_passable?(*); !@blocked; end
  def move_straight(d, turn_ok = true)
    return unless passable?(@x, @y, d)
    @x = $game_map.round_x_with_direction(@x, d)
    @y = $game_map.round_y_with_direction(@y, d)
  end
  def move_diagonal(h, v)
    return unless diagonal_passable?(@x, @y, h, v)
    @x = $game_map.round_x_with_direction(@x, h)
    @y = $game_map.round_y_with_direction(@y, v)
  end
end
class GateEvent
  attr_reader :id, :x, :y, :starting
  attr_accessor :trigger, :empty
  def initialize(id = 123, x = 90, y = 17)
    @id, @x, @y, @trigger = id, x, y, 1
    @page = Struct.new(:list, :trigger).new([ChoiceGateInterpreter::Command.new(0, 0, [])], 1)
    @event = Struct.new(:pages).new([@page])
  end
  def list; @page.list; end
  def trigger_in?(values); values.include?(@trigger); end
  def normal_priority?; false; end
  def empty?; !!@empty; end
  def start; @starting = true; end
end
module DataManager
  def self.load_game(*); true; end
  def self.setup_new_game; end
end
load File.expand_path('../mod_loader/bsmp/players/players.rb', __dir__)
%w[story/gate_profiles story/ready_gate world/world_snapshot story/story_interpreter story/gate_sessions story/spatial_gates story/story_gates].each do |name|
  load File.expand_path("../mod_loader/bsmp/#{name}.rb", __dir__)
end
class MovementGateServer
  def server_user_id; 1; end
  def send_control(peer, type, data); ($sent_packets ||= []) << BasicNetworkPacket.new(type, 1, data); end
end

class ReadyGateDepartureTest < Minitest::Test
  def setup
    $network, $cancel = true, false
    BSMP::Runtime.players = [2]
    BSMP::Session.instance_variable_set(:@peers, {2 => true})
    $sent_packets = []
    BSMP::Runtime.server = Struct.new(:server_user_id).new(1)
    BSMP::ReadyGate.reset
  end

  def teardown
    BSMP::Runtime.players = nil
    $sent_packets = []
  end

  def leave(id)
    BSMP::Events.on_packet(BasicNetworkPacket.new(BSMP::Protocol::PLAYER_LEAVED, id, ''))
  end

  def test_departure_releases_wait_without_cancel_or_network_shutdown
    waiter = Fiber.new { Game_Interpreter.new.bsmp_ready_gate('after_battle', false) }
    waiter.resume
    refute BSMP::ReadyGate.done?('after_battle')
    leave(2)
    assert_equal 'after_battle;1;1;1', $sent_packets.last.data
    assert_equal true, waiter.resume
    assert $network
    assert BSMP::ReadyGate.completed?('after_battle')
  end

  def test_departed_confirmation_is_removed_and_all_gates_are_recounted
    BSMP::Runtime.players = [2, 3]
    BSMP::Session.instance_variable_set(:@peers, {2 => true, 3 => true})
    BSMP::ReadyGate.host_add('a', 1)
    BSMP::ReadyGate.host_add('a', 2)
    BSMP::ReadyGate.host_add('b', 1)
    BSMP::ReadyGate.host_add('b', 3)
    $sent_packets.clear
    leave(2)
    refute BSMP::ReadyGate.done?('a')
    assert BSMP::ReadyGate.done?('b')
    assert_equal ['a;1;2;0', 'b;2;2;1'], $sent_packets.map(&:data).sort
    BSMP::ReadyGate.host_add('a', 3)
    assert BSMP::ReadyGate.done?('a')
  end

  def test_departure_with_no_pending_gates_sends_nothing
    leave(2)
    assert_empty $sent_packets
  end
end

class ReadyGateTest < Minitest::Test
  def setup
    BSMP::Runtime.players = [2]
    BSMP::Session.instance_variable_set(:@peers, {2 => true})
    $network, $cancel, $disable_player_move = true, false, false
    BSMP::Runtime.server = Struct.new(:server_user_id).new(1)
    $game_map, $game_player = Game_Map.new, Game_Player.new
    $game_map.events[123] = GateEvent.new
    BSMP::ReadyGate.reset
    BSMP::GateSessions.reset
    BSMP::GateProfiles.build_index(80 => {:klein_intro => {:events => [99, 100, 123, 124, 125, 126], :page => 0, :story => false}})
    BSMP::Runtime.server = MovementGateServer.new
  end
  def position; [$game_player.x, $game_player.y]; end
  def start_wait
    $game_map.interpreter.setup($game_map.events[123].list, 123)
    $game_map.interpreter.update
  end
  def teardown; BSMP::GateProfiles.build_index; end
  def guest_ready
    g = BSMP::GateSessions
    g.receive_request(BasicNetworkPacket.new(BSMP::Protocol::GATE_SESSION, 2,
      g.encode('0-1', '80:klein_intro', 'enter', [123, 0, -1, -1])))
  end
  def start_legacy_wait
    interpreter = $game_map.interpreter
    interpreter.instance_variable_set(:@fiber, Fiber.new do
      interpreter.bsmp_ready_gate('80:g99')
      interpreter.instance_variable_set(:@fiber, nil)
    end)
    interpreter.update
  end
  def test_guest_confirmation_survives_host_arriving_on_map_later
    $game_map.setup(79)
    BSMP::Events.on_packet(BasicNetworkPacket.new(BSMP::Protocol::READY_GATE, 2, '80:g99'))
    assert_equal '1/2', BSMP::ReadyGate.text('80:g99')

    $game_map.setup(80)
    start_legacy_wait

    assert_equal '80:g99;2;2;1', $sent_packets.last.data
    refute $game_map.interpreter.running?
    assert BSMP::ReadyGate.completed?('80:g99')
  end
  def test_map_change_rearms_completed_gates_and_clears_local_progress
    BSMP::ReadyGate.mark_completed('80:g99')
    BSMP::ReadyGate.apply_sync('80:g99', 2, 2, true)

    $game_map.setup(79)
    $game_map.setup(80)

    refute BSMP::ReadyGate.completed?('80:g99')
    refute BSMP::ReadyGate.done?('80:g99')
    start_legacy_wait
    assert $game_map.interpreter.running?
    assert_equal '80:g99;1;2;0', $sent_packets.last.data
  end
  def test_map_change_withdraws_only_hosts_abandoned_confirmation
    BSMP::Runtime.players = [2, 3]
    BSMP::Session.instance_variable_set(:@peers, {2 => true, 3 => true})
    BSMP::ReadyGate.signal('80:g99')
    BSMP::Events.on_packet(BasicNetworkPacket.new(BSMP::Protocol::READY_GATE, 2, '80:g99'))

    $game_map.setup(79)
    assert_equal '80:g99;1;3;0', $sent_packets.last.data
    BSMP::Events.on_packet(BasicNetworkPacket.new(BSMP::Protocol::READY_GATE, 3, '80:g99'))
    assert_equal '80:g99;2;3;0', $sent_packets.last.data

    $game_map.setup(80)
    start_legacy_wait
    assert_equal '80:g99;3;3;1', $sent_packets.last.data
    refute $game_map.interpreter.running?
  end
  def test_cancel_and_retry_cannot_cross
    2.times do
      $cancel = false
      $game_player.move_straight(6)
      assert_equal [89, 17], position
      assert $game_map.events[123].starting
      start_wait
      assert $game_map.interpreter.running?
      $cancel = true
      $game_map.interpreter.update
      assert_equal [89, 17], position
      assert_nil $game_map.interpreter.body_position
      refute BSMP::ReadyGate.completed?('80:klein_intro')
    end
  end
  def test_consensus_steps_onto_tile_before_body
    $game_player.move_straight(6)
    start_wait
    guest_ready
    $game_map.interpreter.update
    assert_equal [90, 17], $game_map.interpreter.body_position
    $game_player.move_straight(6)
    assert_equal [91, 17], position
  end
  def test_group_uses_one_gate
    assert_equal ['80:klein_intro'], [99, 100, 123, 124, 125, 126].map { |id| BSMP.ready_gate_id(80, id) }.uniq
  end
  def test_diagonal_wait_and_accept
    $game_player.y = 16
    $game_player.move_diagonal(6, 2)
    assert_equal [89, 16], position
    start_wait
    guest_ready
    $game_map.interpreter.update
    assert_equal [90, 17], $game_map.interpreter.body_position
  end
  def test_opposite_approach
    $game_player.x = 91
    $game_player.move_straight(4)
    assert_equal [91, 17], position
    start_wait
    $cancel = true
    $game_map.interpreter.update
    assert_equal [91, 17], position
  end
  def test_empty_page_does_not_block
    $game_map.events[123].empty = true
    $game_player.move_straight(6)
    assert_equal [90, 17], position
  end
  def test_offline_does_not_block
    $network = false
    $game_player.move_straight(6)
    assert_equal [90, 17], position
  end
  def test_unconfigured_touch_event_does_not_block
    $game_map.events[123] = GateEvent.new(999)
    $game_player.move_straight(6)
    assert_equal [90, 17], position
  end
  def test_impassable_tile_does_not_start_gate
    $game_player.blocked = true
    $game_player.move_straight(6)
    assert_equal [89, 17], position
    refute $game_map.events[123].starting
  end
  def test_disconnect_cancels_named_gate_without_step_or_payoff
    $game_player.move_straight(6)
    start_wait
    $network = false
    $game_map.interpreter.update
    assert_nil $game_map.interpreter.body_position
    assert_equal [89, 17], position
  end
end
