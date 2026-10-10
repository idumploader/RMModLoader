require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative 'support/bsmp_rgss'
require_relative 'support/bsmp_story_engine'

module Graphics
  class << self; attr_accessor :frame_count; end
end

module BSMP
  VERSION = 'test'
  module Protocol; PROTOCOL_VERSION = 8; end
  TraceSettings = Struct.new(:event_trace, :world_sync_mode)
  def self.settings; @settings ||= TraceSettings.new(false, :blacklist); end
  def self.t(key); key == 'bsmp.trace_error' ? 'Trace stopped: %s' : key; end
  def self.mark_log(note = nil); end
  module Session
    def self.role; nil; end
    def self.on(*); end
    def self.defer(&block); block.call; end
  end
  module Runtime
    def self.net_pump; end
  end
  module WorldSync
    class << self; attr_accessor :applying_fact; end
  end
  module StoryInterpreter
    def self.view; nil; end
  end
end

module ModLoader
  class << self
    attr_accessor :trace_test_directory
    def data_directory; trace_test_directory; end
  end
end

TraceCommand = Struct.new(:code, :indent, :parameters)
TracePage = Struct.new(:trigger, :list)
TraceEvent = Struct.new(:id, :name, :pages)
TraceCommon = Struct.new(:id, :name, :trigger, :list)

class Game_Switches
  def initialize; @data = []; end
  def [](key); @data[key] || false; end
  def []=(key, value); @data[key] = value; end
end
class Game_Variables
  def initialize; @data = []; end
  def [](key); @data[key] || 0; end
  def []=(key, value); @data[key] = value; end
end
class Game_SelfSwitches
  def initialize; @data = {}; end
  def [](key); @data[key] || false; end
  def []=(key, value); @data[key] = value; end
end
class Game_Interpreter
  attr_reader :map_id, :event_id
  def wait_for_message; end
  def command_230; Fiber.yield; end
  def command_355
    script = @params[0]
    while next_event_code == 655
      @index += 1
      script += "\n" + @list[@index].parameters[0]
    end
    eval(script)
  end
  def command_117
    child = Game_Interpreter.new(@depth + 1)
    child.setup($data_common_events[@params[0]].list, same_map? ? @event_id : 0)
    child.run
  end
  def setup_choices(params); @branch[@indent] = 1; end
  def command_402
    command_skip if @branch[@indent] != @params[0]
  end
  def command_101
    @index += 1 while next_event_code == 401
    if next_event_code == 102
      @index += 1
      setup_choices(@list[@index].parameters)
    end
  end
  def command_201
    $game_player.reserve_transfer(*@params)
    $game_map.setup(@params[0])
  end
end
class Game_Event
  def initialize(id, pages)
    @map_id = 7
    @event = TraceEvent.new(id, "Event #{id}", pages)
    @page = pages.first
  end
  def setup_page(page)
    @page = page
    @interpreter = nil
    :page_result
  end
end
class Game_Map
  attr_accessor :next_events
  def initialize
    @map_id, @events = 7, {}
  end
  def setup(id)
    @map_id, @events = id, (@next_events || {})
    :map_result
  end
end
class Game_Player
  def x; 12; end
  def y; 13; end
  def reserve_transfer(*); :transfer_result; end
end
class Game_CommonEvent
  def refresh; @interpreter = nil; :refresh_result; end
end

%w[diagnostics/buffered_log diagnostics/event_trace_log diagnostics/event_trace].each do |name|
  load File.expand_path("../mod_loader/bsmp/#{name}.rb", __dir__)
end

class BSMPEventTraceTest < Minitest::Test
  T = BSMP::EventTrace

  def setup
    @temporary = Dir.mktmpdir('bsmp-trace-test')
    ModLoader.trace_test_directory = @temporary
    BSMP.settings.event_trace = false
    BSMP::WorldSync.applying_fact = false
    Graphics.frame_count = 0
    $game_map, $game_player = Game_Map.new, Game_Player.new
    $game_temp = Game_Temp.new
    $game_switches, $game_variables, $game_self_switches = Game_Switches.new, Game_Variables.new, Game_SelfSwitches.new
    $data_common_events, $data_troops, $data_mapinfos = [], [], {}
    $message_boxes = []
  end

  def teardown
    T.stop
    BSMP.settings.event_trace = false
    FileUtils.remove_entry(@temporary)
  end

  def commands(rows)
    rows.map { |code, indent, params| TraceCommand.new(code, indent || 0, params || []) } + [TraceCommand.new(0, 0, [])]
  end

  def event(id, rows, trigger = 0)
    list = commands(rows)
    $game_map.events[id] = Game_Event.new(id, [TracePage.new(trigger, list)])
    list
  end

  def start
    BSMP.settings.event_trace = true
    T.tick
    assert T.active?, T.last_error
  end

  def interpreter(list, id)
    i = Game_Interpreter.new
    i.setup(list, id)
    i
  end

  def tick(i)
    Graphics.frame_count += 1
    i.update
  end

  def finish(i)
    30.times { tick(i); break unless i.running? }
    refute i.running?
  end

  def log
    T.instance_variable_get(:@journal).flush if T.active?
    Dir[File.join(T.directory, '*.log')].sort.map { |file| File.read(file) }.join
  end

  def rows(kind)
    log.lines.select { |line| line.split("\t")[2] == kind }
  end

  def test_off_does_not_create_files_or_change_execution_or_saved_state
    list = event(1, [[355, 0, ['$game_variables[8] = 42']]])
    i = interpreter(list, 1)
    finish(i)
    assert_equal 42, $game_variables[8]
    assert_empty Dir.children(@temporary)
    assert_empty T.instance_variable_get(:@runs)
    refute i.instance_variables.any? { |name| name.to_s.include?('trace') }
  end

  def test_nested_common_event_survives_yield_without_claiming_parallel_or_network_writes
    $data_common_events[9] = TraceCommon.new(9, 'Nested', 0,
      commands([[230], [355, 0, ['$game_variables[9] = 9']]]))
    foreground = event(1, [[117, 0, [9]], [355, 0, ['$game_switches[1] = true']]])
    background = event(2, [[355, 0, ['$game_variables[2] = 2']]], 4)
    start
    first, second = interpreter(foreground, 1), interpreter(background, 2)
    tick(first)
    assert_nil T.instance_variable_get(:@current)
    tick(second)
    BSMP::WorldSync.applying_fact = true
    $game_variables[3] = 3
    BSMP::WorldSync.applying_fact = false
    finish(first)
    finish(second)
    starts = rows('RUN_START')
    assert_match(/source="ce:9".*parent=1 at=0/, starts[1])
    assert_match(/source="map:7:event:2:page:0".*parent=nil/, starts[2])
    writes = rows('WRITE')
    assert writes.any? { |line| line.include?('key=9 ') && line.include?('run=2') }
    assert writes.any? { |line| line.include?('key=2 ') && line.include?('run=3') }
    assert writes.any? { |line| line.include?('key=3 ') && line.include?('origin=:network') && !line.include?('run=') }
    assert_equal 2, rows('RUN_END').size
    assert_empty T.instance_variable_get(:@runs)
  end

  def test_background_repeats_are_counted_but_changed_branch_is_preserved
    list = event(2, [[111, 0, [0, 8, 0]], [355, 1, ['$game_switches[9] = true']], [412, 0, []]], 4)
    start
    4.times { finish(interpreter(list, 2)) }
    $game_switches[8] = true
    finish(interpreter(list, 2))
    T.mark('scene here')
    assert_equal 1, rows('RUN_START').size
    assert_equal 2, rows('RESULT').size
    assert rows('RESULT').any? { |line| line.include?('branch=false') }
    assert rows('RESULT').any? { |line| line.include?('branch=true') }
    assert_match(/cycles=5 suppressed=\d+/, rows('BACKGROUND_SUMMARY').last)
    assert_match(/number=1 note="scene here"/, rows('MARK').last)
    assert $game_switches[9]
  end

  def test_foreground_repeats_are_not_collapsed
    list = event(1, [[355, 0, ['$game_variables[8] += 1']]])
    start
    3.times { finish(interpreter(list, 1)) }
    assert_equal 3, rows('RUN_START').size
    assert_equal 3, rows('COMMAND').size
    assert_equal 3, $game_variables[8]
  end

  def test_sliced_story_branch_uses_original_command_indices
    list = event(1, [[108, 0, ['prefix']], [355, 1, ['$game_variables[8] = 42']]])
    start
    finish(interpreter(list[1..-1], 1))
    assert_match(/source="map:7:event:1:page:0".*offset=1/, rows('RUN_START').first)
    assert_match(/index=1 code=355/, rows('COMMAND').first)
  end

  def test_transfer_keeps_source_of_running_event_and_indexes_new_map
    list = event(1, [[201, 0, [8, 2, 3, 4]], [355, 0, ['$game_switches[8] = true']]])
    next_list = commands([[355, 0, ['$game_switches[9] = true']]])
    $game_map.next_events = {2 => Game_Event.new(2, [TracePage.new(3, next_list)])}
    start
    finish(interpreter(list, 1))
    finish(interpreter(next_list, 2))
    assert_match(/target=\[8, 2, 3, 4\] run=1 index=0/, rows('TRANSFER').first)
    assert_match(/map=8.*from=7/, rows('MAP').first)
    assert_match(/source="map:8:event:2:page:0"/, rows('RUN_START').last)
    assert rows('WRITE').any? { |line| line.include?('key=8 ') && line.include?('run=1') }
  end

  def test_choices_consumed_by_show_text_are_recorded
    list = event(1, [[101], [401, 0, ['Сюжетный диалог']], [102, 0, [['Да', 'Нет'], 0]],
      [402, 0, [0, 'Да']], [402, 0, [1, 'Нет']], [404]])
    start
    finish(interpreter(list, 1))
    assert_match(/text="Сюжетный диалог"/, rows('COMMAND').first)
    assert_match(/index=2 params=\[\["Да", "Нет"\]/, rows('OPTIONS').first)
    assert_equal 1, rows('OPTIONS').size
  end

  def test_enabling_in_suspended_event_adopts_it_and_trace_state_is_not_saved
    list = event(1, [[230], [355, 0, ['$game_variables[8] = 42']]])
    i = interpreter(list, 1)
    tick(i)
    saved = Marshal.dump(i)
    start
    assert_equal saved, Marshal.dump(i)
    finish(i)
    assert_match(/adopted=true/, rows('RUN_START').first)
    assert_equal 42, $game_variables[8]
    assert_empty T.instance_variable_get(:@runs)
  end

  def test_script_resuming_inside_nested_common_event_keeps_its_context
    $data_common_events[9] = TraceCommon.new(9, 'Nested', 0,
      commands([[355, 0, ['Fiber.yield; $game_variables[9] = 9']]]))
    list = event(1, [[117, 0, [9]]])
    start
    i = interpreter(list, 1)
    tick(i)
    $game_variables[8] = 8
    finish(i)
    assert rows('WRITE').any? { |line| line.include?('key=8 ') && line.include?('origin=:external') }
    assert rows('WRITE').any? { |line| line.include?('key=9 ') && line.include?('run=2') }
  end

  def test_common_event_reservation_records_its_call_site_and_position
    list = event(1, [[355, 0, ['$game_temp.reserve_common_event(9)']]])
    start
    finish(interpreter(list, 1))
    row = rows('RESERVE_CE').first
    assert_match(/common_event=9 index=0/, row)
    assert_match(/map=7 position=\[12, 13\] run=1/, row)
  end

  def test_common_event_deactivation_releases_suspended_interpreter
    list = commands([[230], [230]])
    $data_common_events[9] = TraceCommon.new(9, 'Background', 2, list)
    start
    i = interpreter(list, 0)
    tick(i)
    common = Game_CommonEvent.new
    common.instance_variable_set(:@interpreter, i)
    assert_equal :refresh_result, common.refresh
    assert_empty T.instance_variable_get(:@runs)
    assert_empty T.instance_variable_get(:@suspended)
  end

  def test_scene_loop_exit_closes_and_flushes_recording
    start
    SceneManager.run
    refute T.active?
    assert_match(/TRACE_STOP/, log)
  end

  def test_page_change_releases_abandoned_background_child
    $data_common_events[9] = TraceCommon.new(9, 'Nested', 0, commands([[230], [230]]))
    list = event(1, [[117, 0, [9]]], 4)
    start
    i = interpreter(list, 1)
    $game_map.events[1].instance_variable_set(:@interpreter, i)
    tick(i)
    assert_equal 2, T.instance_variable_get(:@runs).size
    assert_equal :page_result, $game_map.events[1].setup_page(nil)
    assert_empty T.instance_variable_get(:@runs)
    assert_match(/event=1 from=0 to=nil/, rows('PAGE').last)
  end

  def test_world_reset_and_stop_flush_without_deleting_previous_recording
    event(1, [])
    start
    T.mark('before load')
    T.world_reset('load_game 1')
    first = T.directory
    BSMP.settings.event_trace = false
    T.tick
    refute T.active?
    assert_match(/TRACE_STOP/, log)
    start
    refute_equal first, T.directory
    assert File.exist?(File.join(first, 'part-001.log'))
  end

  def test_trace_failure_disables_recording_and_reports_it_without_changing_game_result
    list = event(1, [[355, 0, ['$game_variables[8] = 42']]])
    start
    journal = T.instance_variable_get(:@journal)
    def journal.write(*); raise IOError, 'disk full'; end
    finish(interpreter(list, 1))
    assert_equal 42, $game_variables[8]
    refute T.active?
    refute BSMP.settings.event_trace
    assert_match(/disk full/, $message_boxes.last)
  end

  def test_game_exception_is_not_swallowed_by_tracing
    list = event(1, [[355, 0, ['raise "game error"']]])
    start
    i = interpreter(list, 1)
    error = assert_raises(RuntimeError) { tick(i) }
    assert_equal 'game error', error.message
    assert_nil T.instance_variable_get(:@current)
    assert_match(/reason="interrupted"/, rows('RUN_END').last)
  end

  def test_journal_segments_keep_old_records_and_bound_previews
    journal = BSMP::EventTrace::Journal.new
    journal.write('FIRST', :text => "line\nnext")
    journal.flush
    journal.instance_variable_get(:@sink).instance_variable_set(:@bytes, BSMP::EventTrace::Journal::SEGMENT_BYTES)
    journal.write('SECOND', :text => 'a' * 10000, :object => Object.new)
    journal.close
    parts = Dir[File.join(journal.directory, '*.log')].sort
    assert_equal 2, parts.size
    assert_match(/FIRST.*line\\nnext/, File.read(parts.first))
    second = File.read(parts.last)
    assert_match(/SECOND/, second)
    assert_match(/<Object>/, second)
    assert_operator second.bytesize, :<, 1000
  end

  def test_frame_limit_reports_loss_but_keeps_user_marker
    start
    journal = T.instance_variable_get(:@journal)
    (BSMP::EventTrace::Journal::FRAME_LIMIT + 20).times { journal.write('NOISE') }
    T.mark('important scene')
    T.stop
    assert_match(/MARK.*note="important scene"/, log)
    assert_match(/TRACE_STOP/, log)
    assert_match(/TRUNCATED.*reason="frame_limit"/, log)
    assert_operator log.lines.size, :<, BSMP::EventTrace::Journal::FRAME_LIMIT + 10
  end
end
