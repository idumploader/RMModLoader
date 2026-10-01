# Observational walkthrough tracing. State lives here, never in saved game
# objects. Load last among gameplay hooks so the original aliases still run.
module BSMP
  module EventTrace
    COMMANDS = {
      101 => 'text', 102 => 'choices', 103 => 'number', 104 => 'item_choice',
      105 => 'scroll_text', 111 => 'condition', 115 => 'exit', 117 => 'common_event',
      119 => 'jump', 121 => 'switches', 122 => 'variables', 123 => 'self_switch',
      125 => 'gold', 126 => 'items', 127 => 'weapons', 128 => 'armors', 129 => 'party',
      201 => 'transfer', 203 => 'event_position', 205 => 'move_route',
      211 => 'transparency', 212 => 'animation', 213 => 'balloon', 214 => 'erase',
      216 => 'followers', 217 => 'gather', 221 => 'fadeout', 222 => 'fadein',
      223 => 'tint', 224 => 'flash', 225 => 'shake', 231 => 'picture',
      235 => 'erase_picture', 261 => 'movie', 301 => 'battle', 302 => 'shop',
      303 => 'name', 351 => 'menu', 352 => 'save', 353 => 'game_over',
      354 => 'title', 355 => 'script', 402 => 'choice_branch', 403 => 'choice_cancel',
      411 => 'else', 601 => 'win', 602 => 'escape', 603 => 'lose'
    }

    class << self
      attr_reader :directory, :last_error, :marks
    end

    def self.active?
      !!@journal
    end

    # Rescue only observation, never the game operation wrapped by a hook.
    def self.observe
      yield
    rescue StandardError => error
      fail_trace(error)
      nil
    end

    def self.fail_trace(error)
      journal, @journal = @journal, nil
      begin
        journal.close if journal
      rescue StandardError
      end
      @last_error = "#{error.class}: #{error.message}"
      BSMP.settings.event_trace = false
      reset_context
      p "[BSMP EventTrace] #{@last_error}"
      message = @last_error
      Session.defer { msgbox(BSMP.t('bsmp.trace_error') % message) }
    end

    def self.reset_context
      @runs, @suspended, @streams = {}, {}, {}
      @database_lists, @map_lists = nil, nil
      @current = nil
    end

    def self.start
      return if active?
      observe do
        reset_context
        @serial, @marks, @last_error = 0, 0, nil
        @journal = Journal.new
        @directory = @journal.directory
        record('TRACE_START', location.merge(:utc => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
          :version => BSMP::VERSION, :protocol => Protocol::PROTOCOL_VERSION,
          :sync_mode => BSMP.settings.world_sync_mode))
        @last_summary = Graphics.frame_count
        @journal.flush
      end
    end

    def self.stop
      return unless active?
      observe do
        summaries
        @runs.keys.each { |interpreter| finish_run(interpreter, 'trace_stopped') }
        record('TRACE_STOP', location)
        @journal.close
        @journal = nil
        reset_context
      end
    end

    def self.tick
      BSMP.settings.event_trace ? start : stop
      return unless active?
      observe do
        if Graphics.frame_count < @last_summary || Graphics.frame_count - @last_summary >= 600
          summaries
          record('CLOCK', :utc => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'))
          @last_summary = Graphics.frame_count
        end
        @journal.tick
      end
    end

    def self.record(kind, fields = {})
      @journal.write(kind, fields) if @journal
    end

    def self.location
      result = { :role => Session.role || :solo }
      if $game_map
        result[:map] = $game_map.map_id
        info = $data_mapinfos && $data_mapinfos[$game_map.map_id]
        result[:map_name] = info.name if info
      end
      result[:position] = [$game_player.x, $game_player.y] if $game_player
      result
    end

    def self.mark(note = nil)
      return unless active?
      observe do
        @marks += 1
        summaries
        record('MARK', location.merge(:number => @marks, :note => note,
          :runs => @runs.values.reject { |run| run[:background] }.map { |run| [run[:id], run[:source][:address], run[:index]] },
          :background_runs => @runs.values.count { |run| run[:background] },
          :utc => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')))
        @journal.flush
      end
    end

    def self.index_database
      @database_lists = {}
      ($data_common_events || []).compact.each do |event|
        @database_lists[event.list.object_id] = { :address => "ce:#{event.id}",
          :name => event.name, :kind => :common, :trigger => event.trigger, :offset => 0 }
      end
      ($data_troops || []).compact.each do |troop|
        troop.pages.each_with_index do |page, index|
          @database_lists[page.list.object_id] = { :address => "troop:#{troop.id}:page:#{index}",
            :name => troop.name, :kind => :troop, :offset => 0 }
        end
      end
    end

    def self.index_map
      @map_lists = {}
      return unless $game_map
      $game_map.events.each do |id, event|
        data = event.instance_variable_get(:@event)
        data.pages.each_with_index do |page, index|
          @map_lists[page.list.object_id] = { :address => "map:#{$game_map.map_id}:event:#{id}:page:#{index}",
            :name => data.name, :kind => :map, :trigger => page.trigger, :offset => 0 }
        end
      end
    end

    def self.source(interpreter)
      index_database unless @database_lists
      index_map unless @map_lists
      list = interpreter.instance_variable_get(:@list)
      exact = @database_lists[list.object_id] || @map_lists[list.object_id]
      return exact if exact
      # StoryGates executes a slice of a page. Match command identity to retain
      # the original page and command offsets, never infer from the active page.
      event_id = interpreter.instance_variable_get(:@event_id)
      event = $game_map && $game_map.events[event_id]
      if event && list && !list.empty? && interpreter.map_id == $game_map.map_id
        data = event.instance_variable_get(:@event)
        data.pages.each do |page|
          offset = page.list.index { |command| command.equal?(list.first) }
          if offset
            return @map_lists[page.list.object_id].merge(:offset => offset, :slice => true)
          end
        end
      end
      { :address => "unknown:map:#{interpreter.map_id}:event:#{event_id}",
        :kind => :unknown, :offset => 0 }
    end

    def self.begin_run(interpreter, adopted = false)
      return unless active?
      return @runs[interpreter] if @runs.key?(interpreter)
      observe do
        parent = @current && @current != interpreter && @runs[@current]
        origin = source(interpreter)
        background = parent ? parent[:background] :
          (origin[:kind] == :map && origin[:trigger] == 4 || origin[:kind] == :common && origin[:trigger] == 2)
        key = [origin[:address], parent && parent[:id], parent && parent[:index]]
        stream = background && @streams[key]
        unless stream
          @serial += 1
          stream = { :id => @serial, :source => origin, :background => background,
            :parent => parent && parent[:id], :at => parent && parent[:index],
            :seen => {}, :cycles => 0, :suppressed => 0 }
          @streams[key] = stream if background
          record('RUN_START', location.merge(:run => stream[:id], :source => origin[:address],
            :name => origin[:name], :trigger => origin[:trigger], :offset => origin[:offset],
            :parent => stream[:parent], :at => stream[:at], :background => background,
            :adopted => adopted))
        end
        stream[:cycles] += 1
        @runs[interpreter] = stream
      end
    end

    def self.finish_run(interpreter, reason)
      return unless active?
      observe do
        run = @runs.delete(interpreter)
        @suspended.delete(interpreter)
        record('RUN_END', :run => run[:id], :reason => reason) if run && !run[:background]
      end
    end

    def self.clear_run(interpreter, reason = 'cleared')
      return unless active? && @runs[interpreter]
      id = @runs[interpreter][:id]
      @runs.keys.each do |child|
        clear_run(child, reason) if @runs[child] && @runs[child][:parent] == id
      end
      finish_run(interpreter, reason)
    end

    # RGSS has no Fiber.current. Save the innermost child when its root resume
    # yields, then restore the outer context before other parallel/network work.
    def self.with_update(interpreter)
      previous = @current
      @current = @suspended[interpreter]
      yield
    ensure
      if active? && interpreter.running? && @current && @runs[@current]
        @suspended[interpreter] = @current
      else
        @suspended.delete(interpreter)
      end
      @current = previous
    end

    def self.with_run(interpreter)
      previous = @current
      begin_run(interpreter)
      @current = interpreter
      completed = false
      result = yield
      completed = true
      result
    ensure
      finish_run(interpreter, completed ? 'returned' : 'interrupted')
      @current = previous
    end

    def self.run_record(run, kind, fields)
      return unless run && active?
      if run[:background]
        key = [kind, fields[:index], fields[:table], fields[:key]]
        signature = Journal.preview(fields)
        if run[:seen][key] == signature
          run[:suppressed] += 1
          return
        end
        run[:seen][key] = signature
      end
      # Location is sampled only for emitted rows: walking around must not
      # defeat deduplication of unchanged parallel commands.
      record(kind, fields.merge(location).merge(:run => run[:id]))
    end

    def self.before_command(interpreter)
      return unless active?
      observe do
        run = begin_run(interpreter, true)
        return unless run
        @current = interpreter
        index = interpreter.instance_variable_get(:@index)
        command = interpreter.instance_variable_get(:@list)[index]
        run[:index] = index + run[:source][:offset]
        return unless command && COMMANDS[command.code]
        fields = { :index => run[:index], :code => command.code,
          :command => COMMANDS[command.code], :params => command.parameters }
        if command.code == 101
          following = interpreter.instance_variable_get(:@list)[index + 1]
          fields[:text] = following.parameters[0] if following && following.code == 401
        end
        context = interpreter.instance_variable_get(:@bsmp_autorun_context)
        fields[:story] = [context[:token], context[:author], context[:mirror]] if context
        run_record(run, 'COMMAND', fields)
        [run, command, fields[:index]]
      end
    end

    def self.after_command(interpreter, step)
      return unless active? && step
      observe do
        run, command, index = step
        return unless @runs[interpreter].equal?(run)
        if [111, 402, 403, 411, 301, 601, 602, 603].include?(command.code)
          run_record(run, 'RESULT', :index => index, :code => command.code,
            :branch => interpreter.instance_variable_get(:@branch)[command.indent],
            :next_index => interpreter.instance_variable_get(:@index) + run[:source][:offset] + 1)
        end
      end
    end

    def self.choices(interpreter, params)
      return unless active?
      observe do
        run = @runs[interpreter]
        return unless run
        # command_101 can consume 102 itself, without execute_command for 102.
        run_record(run, 'OPTIONS', :index => interpreter.instance_variable_get(:@index) + run[:source][:offset],
          :params => params)
      end
    end

    def self.changed(table, key, before, after)
      return unless active? && before != after
      observe do
        remote = WorldSync.applying_fact
        run = !remote && @current && @runs[@current]
        fields = { :table => table, :key => key, :before => before, :after => after,
          :origin => remote ? :network : (run ? :event : :external), :index => run && run[:index],
          :scope => write_scope(table, key) }
        run ? run_record(run, 'WRITE', fields) : record('WRITE', fields.merge(location))
      end
    end

    def self.write_scope(table, key)
      view = StoryInterpreter.view
      return :world unless view
      shared = table == :self_switch ||
        WorldPolicy.send(table == :switch ? :shared_switch? : :shared_variable?, key)
      return :world unless shared
      view[:mirror] ? :story_mirror : :story_author
    end

    def self.summaries
      @streams.each_value do |stream|
        next if stream[:cycles] == 0 && stream[:suppressed] == 0
        record('BACKGROUND_SUMMARY', :run => stream[:id], :cycles => stream[:cycles],
          :suppressed => stream[:suppressed])
        stream[:cycles], stream[:suppressed] = 0, 0
      end
    end

    def self.map_entered(previous)
      return unless active?
      observe do
        summaries
        @runs.keys.each { |i| finish_run(i, 'map_changed') if @runs[i][:background] }
        @streams, @map_lists = {}, nil
        record('MAP', location.merge(:from => previous))
        @journal.flush
      end
    end

    def self.page_changed(event, old_page, old_interpreter)
      return unless active?
      observe do
        page = event.instance_variable_get(:@page)
        return if page.equal?(old_page)
        clear_run(old_interpreter, 'page_changed') if old_interpreter
        data = event.instance_variable_get(:@event)
        record('PAGE', :map => event.instance_variable_get(:@map_id), :event => data.id,
          :from => data.pages.index(old_page), :to => data.pages.index(page),
          :trigger => page && page.trigger)
      end
    end

    def self.transfer(map, x, y, direction)
      return unless active?
      observe do
        run = @current && @runs[@current]
        record('TRANSFER', location.merge(:target => [map, x, y, direction],
          :run => run && run[:id], :index => run && run[:index]))
      end
    end

    def self.reserve_common_event(id)
      return unless active?
      observe do
        run = @current && @runs[@current]
        fields = { :common_event => id, :index => run && run[:index] }
        run ? run_record(run, 'RESERVE_CE', fields) : record('RESERVE_CE', fields.merge(location))
      end
    end

    def self.world_reset(reason)
      return unless active?
      observe do
        summaries
        @runs.keys.each { |i| finish_run(i, reason) }
        reset_context
        record('WORLD_RESET', location.merge(:reason => reason))
        @journal.flush
      end
    end

    reset_context
    Session.on(:state_changed) do |state, old|
      observe { record('SESSION', location.merge(:from => old, :to => state)) } if active?
    end
  end
end

class Game_Interpreter
  alias bsmp_trace_run run
  def run
    if BSMP::EventTrace.active?
      BSMP::EventTrace.with_run(self) { bsmp_trace_run }
    else
      # Recording can be enabled while this existing Fiber is suspended.
      begin
        bsmp_trace_run
      ensure
        BSMP::EventTrace.finish_run(self, $! ? 'interrupted' : 'returned')
      end
    end
  end

  alias bsmp_trace_update update
  def update
    return bsmp_trace_update unless BSMP::EventTrace.active?
    BSMP::EventTrace.with_update(self) { bsmp_trace_update }
  end

  alias bsmp_trace_execute execute_command
  def execute_command
    step = BSMP::EventTrace.before_command(self)
    result = bsmp_trace_execute
    BSMP::EventTrace.after_command(self, step)
    result
  end

  alias bsmp_trace_clear clear
  def clear
    BSMP::EventTrace.clear_run(self)
    bsmp_trace_clear
  end

  alias bsmp_trace_setup_choices setup_choices
  def setup_choices(params)
    BSMP::EventTrace.choices(self, params)
    bsmp_trace_setup_choices(params)
  end
end

class Game_CommonEvent
  alias bsmp_trace_common_refresh refresh
  def refresh
    previous = @interpreter
    result = bsmp_trace_common_refresh
    if previous && !previous.equal?(@interpreter)
      BSMP::EventTrace.clear_run(previous, 'common_deactivated')
    end
    result
  end
end

[[Game_Switches, :switch], [Game_Variables, :variable], [Game_SelfSwitches, :self_switch]].each do |klass, table|
  klass.class_eval do
    alias_method :bsmp_trace_set, :[]=
    define_method(:[]=) do |key, value|
      return bsmp_trace_set(key, value) unless BSMP::EventTrace.active?
      before = self[key]
      result = bsmp_trace_set(key, value)
      BSMP::EventTrace.changed(table, key, before, self[key])
      result
    end
  end
end

class Game_Event
  alias bsmp_trace_setup_page setup_page
  def setup_page(page)
    previous, interpreter = @page, @interpreter
    result = bsmp_trace_setup_page(page)
    BSMP::EventTrace.page_changed(self, previous, interpreter)
    result
  end
end

class Game_Map
  alias bsmp_trace_map_setup setup
  def setup(map_id)
    previous = @map_id
    result = bsmp_trace_map_setup(map_id)
    BSMP::EventTrace.map_entered(previous)
    result
  end
end

class Game_Player
  alias bsmp_trace_reserve_transfer reserve_transfer
  def reserve_transfer(map_id, x, y, direction = 2)
    result = bsmp_trace_reserve_transfer(map_id, x, y, direction)
    BSMP::EventTrace.transfer(map_id, x, y, direction)
    result
  end
end

class Game_Temp
  alias bsmp_trace_reserve_common_event reserve_common_event
  def reserve_common_event(id)
    result = bsmp_trace_reserve_common_event(id)
    BSMP::EventTrace.reserve_common_event(id)
    result
  end
end

module BSMP
  class << self
    alias bsmp_trace_mark_log mark_log
    def mark_log(note = nil)
      EventTrace.mark(note)
      bsmp_trace_mark_log(note)
    end
  end

  module Runtime
    class << self
      alias bsmp_trace_net_pump net_pump
      def net_pump
        EventTrace.tick
        bsmp_trace_net_pump
      end
    end
  end
end

module DataManager
  class << self
    alias bsmp_trace_load_game load_game
    def load_game(index)
      BSMP::EventTrace.mark("load_game #{index}")
      result = bsmp_trace_load_game(index)
      BSMP::EventTrace.world_reset("load_game #{index}") if result
      result
    end

    alias bsmp_trace_setup_new_game setup_new_game
    def setup_new_game
      result = bsmp_trace_setup_new_game
      BSMP::EventTrace.world_reset('new_game')
      result
    end
  end
end

module SceneManager
  class << self
    alias bsmp_trace_scene_run run
    def run
      bsmp_trace_scene_run
    ensure
      BSMP::EventTrace.stop
    end
  end
end
