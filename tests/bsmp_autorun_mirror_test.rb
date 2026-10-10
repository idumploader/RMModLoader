module BSMP
  module Runtime
    class << self
      attr_accessor :client, :server, :players, :my_ping, :ping_timer
    end
  end
end

# Standalone regression harness; no RGSS/Steam required.
require 'minitest/autorun'
module BSMP; end
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/bsmp/config.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/network/protocol.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/session.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/story/gate_profiles.rb', __dir__)
Page = Struct.new(:trigger, :list)
EventData = Struct.new(:pages)
module BSMP
  module MapAuthority
    def self.map_owner_here?; $owner; end
    def self.sender_owns_map?(packet); false; end # Routing is covered by bsmp_packet_routes_test.
  end
  module WorldPolicy
    def self.world_owned_condition?(c); c; end
    def self.shared_cutscene_event?(*); false; end
  end
  def self.guest?; !$host; end
  def self.debug_log; end
end
class Game_Character; end
class Game_Event < Game_Character
  def initialize(pages, trigger = 3)
    @event = EventData.new(pages)
    @trigger = trigger
    @page = pages.first
    @bsmp_world_owned = true
    @id = 7
  end
  def check_event_trigger_auto; @starting = true; end
  def setup_page_settings; @interpreter = Object.new; end
end
class Game_Interpreter
  attr_reader :branch, :list, :ordinary_battles, :executions
  def initialize(depth = 0); @depth = depth; @ordinary_battles = 0; @executions = 0; end
  def setup(list, event_id = 0)
    @list, @event_id, @branch, @indent, @index = list, event_id, {}, 0, 0
    @fiber = Fiber.new { run }
  end
  def run
    @executions += 1
    @list.each { |operation| operation.call(self) }
    @fiber = nil
  end
  def running?; !!@fiber; end
  def update; @fiber.resume if @fiber; end
  def command_301; @ordinary_battles += 1; @branch[@indent] = $battle_result; end
end
class Game_Map
  attr_reader :interpreter, :map_id, :events
  def initialize
    @interpreter = Game_Interpreter.new
    @events = {}
    @map_id = 80
  end
  def setup(id); @map_id = id; end
  def setup_starting_event; false; end
end
class Party
  attr_accessor :in_battle
end
class Player
  attr_accessor :transferring
  def transfer?; @transferring; end
end
module BSMP::Runtime; def self.network_running?; $network; end; end
module BSMP::Runtime; def self.send_packet(packet); $sent << packet; end; end
load File.expand_path('../mod_loader/bsmp/world/world_events.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/story/story_interpreter.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/story/story_votes.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/story/story_sequence.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/story/autorun_mirror.rb', __dir__)

class AutorunMirrorTest < Minitest::Test
  M = BSMP::AutorunMirror
  def setup
    BSMP::GateProfiles.build_index
    $network, $owner, $host = true, false, false
    $sent, $battle_result = [], 0
    $game_map, $game_party, $game_player = Game_Map.new, Party.new, Player.new
    @list = [proc { |i| }]
    @pages = [Page.new(3, @list), Page.new(0, [])]
    $game_map.events[7] = Game_Event.new(@pages)
    M.reset
  end
  def teardown; BSMP::GateProfiles.build_index; end

  def test_gated_autorun_enters_locally_but_never_announces_or_accepts_a_mirror
    BSMP::GateProfiles.build_index(80 => {:test => {:events => [7], :page => 0, :autorun => true}})
    event = $game_map.events[7]
    refute event.bsmp_suppress_world_event?
    event.check_event_trigger_auto
    assert event.instance_variable_get(:@starting)
    $owner = true
    assert_nil M.announce(@list, 7)
    assert_empty $sent
    $owner = false
    # Reject even if this is also a StoryInterpreter entry, including while the
    # host observes another map. No origin may authorize later STORY_STEPs.
    profiles = BSMP::Config::STORY_INTERPRETER_PAGES.dup
    BSMP::Config::STORY_INTERPRETER_PAGES << [80, 7, 0]
    [80, 93].each do |local_map|
      $game_map.setup(local_map)
      start('blocked')
      refute BSMP::StoryInterpreter.author_active?(111, 'blocked')
      assert_nil M.next_run
    end
    # Other autorun pages of the same event retain owner suppression/mirroring.
    $game_map.setup(80)
    sequel = Page.new(3, [proc {}])
    @pages << sequel
    event.instance_variable_set(:@page, sequel)
    assert event.bsmp_suppress_world_event?
    start('sequel', 2)
    refute_nil M.next_run
  ensure
    BSMP::Config::STORY_INTERPRETER_PAGES.replace(profiles) if profiles
  end
  def start(token = 'run1', page = 0, map = 80)
    M.receive(BasicNetworkPacket.new(57, 111, "#{map};7;#{page};#{token}"))
  end
  def result(value, ordinal = 1)
    M.receive_result(BasicNetworkPacket.new(58, 111, "80;run1;#{ordinal};#{value}"))
  end
  def test_pins_original_page_and_deduplicates_before_and_after_execution
    start
    $game_map.events[7].instance_variable_set(:@trigger, 0)
    start
    assert $game_map.setup_starting_event
    assert_same @list, $game_map.interpreter.list
    $game_map.interpreter.update
    start
    refute $game_map.setup_starting_event
    assert_equal 1, $game_map.interpreter.executions
    assert_empty $sent
  end
  def test_does_not_replace_busy_interpreter_or_start_during_battle_or_transfer
    busy = [proc {}]
    $game_map.interpreter.setup(busy, 9)
    start
    refute $game_map.setup_starting_event
    assert_same busy, $game_map.interpreter.list
    $game_map.interpreter.update
    $game_party.in_battle = true
    refute $game_map.setup_starting_event
    $game_party.in_battle = false
    $game_player.transferring = true
    refute $game_map.setup_starting_event
    $game_player.transferring = false
    assert $game_map.setup_starting_event
  end
  def test_rejects_other_maps_non_autorun_pages_and_owner_echo
    start('wrong_map', 0, 93)
    start('action_page', 1)
    $owner = true
    start
    assert_nil M.next_run
  end
  def test_map_change_and_disconnect_discard_queue
    start
    $game_map.setup(93)
    assert_nil M.next_run
    $game_map.setup(80)
    start
    $network = false
    assert_nil M.next_run
    $network = true
    assert_nil M.next_run
  end
  def test_real_start_announces_before_first_command_only
    $owner = true
    @list.replace([proc { assert_equal 57, $sent.first.type }])
    $game_map.interpreter.setup(@list, 7)
    assert_empty $sent
    $game_map.interpreter.update
    assert_equal 1, $sent.size
    assert_match(/\A80;7;0;/, $sent.first.data)
    assert_nil Game_Interpreter.new.instance_variable_get(:@bsmp_autorun_context)
  end
  def test_parallel_and_existing_shared_exceptions_not_announced
    $owner = true
    @pages[0].trigger = 4
    $game_map.interpreter.setup(@list, 7)
    $game_map.interpreter.update
    assert_empty $sent
    @pages[0].trigger = 3
    event = $game_map.events[7]
    def event.bsmp_shared_cutscene_event?; true; end
    $game_map.interpreter.setup(@list, 7)
    $game_map.interpreter.update
    assert_empty $sent
  end
  def test_all_battle_results_replay_without_starting_another_battle
    [0, 1, 2].each do |outcome|
      M.reset
      @list.replace([proc { |i| i.command_301 }])
      start
      result(outcome) # Battle already ended while the guest was busy.
      assert $game_map.setup_starting_event
      $game_map.interpreter.update
      assert_equal outcome, $game_map.interpreter.branch[0]
      assert_equal 0, $game_map.interpreter.ordinary_battles
    end
  end
  def test_waiting_battle_result_is_fiber_local_and_survives_nested_common_event
    child = Game_Interpreter.new(1)
    @list.replace([proc { |parent|
      child.setup([proc { |i| i.command_301 }], 7)
      child.instance_variable_set(:@bsmp_autorun_context, parent.instance_variable_get(:@bsmp_autorun_context))
      child.run
    }])
    start
    assert $game_map.setup_starting_event
    $game_map.interpreter.update
    assert $game_map.interpreter.running?
    assert_nil Game_Interpreter.new.instance_variable_get(:@bsmp_autorun_context)
    result(2)
    $game_map.interpreter.update
    refute $game_map.interpreter.running?
    assert_equal 2, child.branch[0]
    assert_equal 0, child.ordinary_battles
  end
  def test_source_publishes_ordered_results_for_multiple_battles
    $owner = true
    @list.replace([proc { |i| i.command_301; $battle_result = 2; i.command_301 }])
    $game_map.interpreter.setup(@list, 7)
    $game_map.interpreter.update
    assert_equal [57, 58, 58], $sent.map(&:type)
    assert_match(/;1;0\z/, $sent[1].data)
    assert_match(/;2;2\z/, $sent[2].data)
  end
  def test_departed_owner_cancels_pending_and_waiting_runs
    @list.replace([proc { |i| i.command_301 }])
    start
    assert $game_map.setup_starting_event
    $game_map.interpreter.update
    BSMP::Session.peer_joined(111, '')
    BSMP::Session.peer_left(111)
    $game_map.interpreter.update
    refute $game_map.interpreter.running?
    assert_empty $game_map.interpreter.branch
    start('run2')
    M.cancel_sender(111)
    assert_nil M.next_run
  end
  def test_host_on_guest_owned_map_also_suppresses_natural_autorun
    $host = true
    assert $game_map.events[7].bsmp_suppress_world_event?
    $owner = true
    refute $game_map.events[7].bsmp_suppress_world_event?
    $owner, $network = false, false
    refute $game_map.events[7].bsmp_suppress_world_event?
  end

  def test_host_parallel_obeys_the_same_owner_rule_as_a_guest
    event = $game_map.events[7]
    event.instance_variable_set(:@trigger, 4)
    [true, false].each do |host|
      $host, $owner = host, false
      assert event.bsmp_suppress_world_event?
      $owner = true
      refute event.bsmp_suppress_world_event?
    end
    $host, $owner, $network = true, false, false
    refute event.bsmp_suppress_world_event?
  end
end
