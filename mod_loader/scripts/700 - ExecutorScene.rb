#==============================================================================
# ExecutorScene — in-game developer console: run arbitrary Ruby during play,
# with command history and error highlighting.
#
# Hotkey: F9 toggles the console (only while ExecutorModule::ENABLED).
#
# ExecutorEnvironment here is just the eval engine (execute = raw eval). The
# default console commands (give/tp/bind/...) live in ExecutorDefaultCommands
# (705); ModResetter provides reset.
#
# Dependencies: ModLoader::Keyboard (7), InputCapture/TextInput/Clipboard (8).
# Version gate: ModLoader.version != "2.4"
# Defines: ExecutorModule, ExecutorEnvironment, Executor_Window, ExecutedCommand
#==============================================================================

$imported ||= {}
if not $imported["IDL-ExecutorScene"]
$imported["IDL-ExecutorScene"] = "1.0"

if ModLoader.version != "2.4"

module ExecutorModule
  COMMANDS_HISTORY = []
  ENABLED = false
end

ModLoader::Hotkeys.register(:console,
  :key => ModLoader::Keyboard::F9, :capture => :console,
  :enabled => proc { ExecutorModule::ENABLED }
) { |scene| scene.toggle_executor_window }

class Scene_Base
  def toggle_executor_window
    # Window_Selectable#initialize calls deactivate. Acquire only after creation,
    # otherwise that call releases the capture and arms the key-release guard.
    return if ModLoader::InputCapture.blocked? && ModLoader::InputCapture.owner != :console
    if @executor_window == nil or @executor_window.disposed?
      @executor_window = Executor_Window.new
      @executor_window.z = 1000
      @executor_window.activate
    elsif not @executor_window.open?
      @executor_window.open
      @executor_window.activate
    else
      @executor_window.close
      @executor_window.deactivate
    end
  end

end

class ExecutedCommand
  def initialize(type, command, value)
    @type = type
    @command = command
    @value = value
  end

  def is_error?
    return @type == "Error"
  end

  def value
    return @value
  end

  def command
    return @command
  end
end

class Executor_Scene < Scene_MenuBase

  def start
    super
    create_executor_window
  end

  def update
    super
  end

  def create_executor_window
    @executor_window = Executor_Window.new
    @executor_window.activate
  end

end

class Executor_Window < Window_Selectable
  K = ModLoader::Keyboard

  def initialize
    super(0, 0, window_width, window_height)
    update_placement
    self.openness = 0
    open

    replace_text('')
    @current_text_index = 0

    update_exec_symbols
  end

  def dispose
    super
  ensure
    ModLoader::InputCapture.release(:console)
  end

  def activate
    return self unless ModLoader::InputCapture.acquire(:console)
    super
  end

  def deactivate
    super
    ModLoader::InputCapture.release(:console)
  end

  def update
    super
    return if not active
    begin
      check_new_symbols
    rescue StandardError, SyntaxError => error
      p error
    end

  end

  def window_width
    return Graphics.width
  end

  def window_height
    return Graphics.height / 4
  end

  def line_height
    [super, Font.default_size + 8].max
  end

  def max_line_count
    return contents.rect.height / line_height
  end

  def max_characters_count
    return window_height / 1.5
  end

  def update_placement
    self.x = 0
    self.y = 0
  end

  def execute_symbols
    begin
      ret = ExecutorEnvironment.execute(@current_text)
      if ret != nil and ret.respond_to?(:to_s)
        ret = ret.to_s[0..max_characters_count]
      else
        ret = "nil"
      end
      new_command = ExecutedCommand.new('Command', @current_text, ret)
    rescue StandardError, SyntaxError => error
      new_command = ExecutedCommand.new('Error', @current_text, error.to_s)
    end

    ExecutorModule::COMMANDS_HISTORY.push(new_command)

    while ExecutorModule::COMMANDS_HISTORY.count > max_command_count
      ExecutorModule::COMMANDS_HISTORY.shift
    end

    replace_text('')
    @current_text_index = 0
  end

  # Character indices follow Ruby's UTF-8 strings, including when editing a
  # recalled command. Own the draft so insertion cannot mutate command history.
  def replace_text(text)
    @current_text = text.dup
    @cursor_index = @current_text.length
    @view_start = 0
  end

  def insert_text(text)
    @current_text.insert(@cursor_index, text)
    @cursor_index += text.length
  end

  def check_new_symbols
    return if check_clipboard_shortcut
    changed = false
    for i in 0..0xFE do
      repeat_key = [K::BACK, K::DELETE, K::LEFT, K::RIGHT].include?(i)
      if repeat_key ? ModLoader.input_repeat?(i) : ModLoader.input_trigger?(i)
        if i == K::BACK
          next if @cursor_index == 0
          @cursor_index -= 1
          @current_text.slice!(@cursor_index, 1)
        elsif i == K::DELETE
          @current_text.slice!(@cursor_index, 1)
        elsif i == K::LEFT
          @cursor_index = [@cursor_index - 1, 0].max
        elsif i == K::RIGHT
          @cursor_index = [@cursor_index + 1, @current_text.length].min
        elsif i == K::HOME
          @cursor_index = 0
        elsif i == K::END
          @cursor_index = @current_text.length
        elsif i == K::RETURN
          execute_symbols
        elsif i == K::UP and @current_text_index < ExecutorModule::COMMANDS_HISTORY.count
          # next command
          replace_text(ExecutorModule::COMMANDS_HISTORY[-(@current_text_index + 1)].command)
          @current_text_index += 1
        elsif i == K::DOWN and @current_text_index > 1
          # previous command
          replace_text(ExecutorModule::COMMANDS_HISTORY[-(@current_text_index - 1)].command)
          @current_text_index -= 1
        elsif i == K::DOWN and @current_text_index == 1
          # empty command
          replace_text('')
          @current_text_index -= 1
        else
          character = ModLoader::TextInput.character(i)
          next if character.empty?
          insert_text(character)
        end
        changed = true
      end
    end
    update_exec_symbols if changed
  end

  def check_clipboard_shortcut
    return false unless ModLoader.input_press?(K::CTRL)
    return false if ModLoader.input_press?(K::ALT) # AltGr belongs to text input.
    if ModLoader.input_trigger?(K::C)
      ModLoader::Clipboard.write(@current_text)
    elsif ModLoader.input_trigger?(K::V)
      text = ModLoader::Clipboard.read
      if text
        # The console is a single-line editor. Keep pasted whitespace readable;
        # inserting never evaluates, even if the clipboard contains newlines.
        insert_text(text.gsub(/\r\n?|\n|\t/, ' ').gsub(/[[:cntrl:]]/, ''))
        update_exec_symbols
      end
    else
      return false
    end
    true
  end

  def max_command_count
    return 30
  end

  def update_exec_symbols
    contents.clear
    rect = Rect.new(0, 0, contents.width, line_height)
    draw_history(rect)
    draw_input(rect)
  end

  # Find the longest prefix which fits at its normal size. Binary search keeps
  # long pasted/recalled commands from measuring every possible substring.
  def fitting_end(start, limit, width)
    low, high = start, limit
    while low < high
      middle = (low + high + 1) / 2
      if text_size(@current_text[start...middle]).width <= width
        low = middle
      else
        high = middle - 1
      end
    end
    low
  end

  def fitting_start(limit, width)
    low, high = 0, limit
    while low < high
      middle = (low + high) / 2
      if text_size(@current_text[middle...limit]).width <= width
        high = middle
      else
        low = middle + 1
      end
    end
    low
  end

  def draw_input(rect)
    prompt_width = text_size('>>> ').width + 4
    draw_text(rect.x, rect.y, prompt_width, rect.height, '>>> ')
    x = rect.x + prompt_width
    width = rect.width - prompt_width
    # Reserve the caret and the glyph outline at the right edge. Only the visible
    # slice changes; evaluation and history always receive the complete command.
    available = [width - 4, 0].max
    @view_start = [@view_start, @cursor_index].min
    if text_size(@current_text[@view_start..-1]).width <= available
      # Deleting the tail should reveal the hidden prefix again as space frees up.
      @view_start = fitting_start(@current_text.length, available)
    else
      @view_start = [@view_start, fitting_start(@cursor_index, available)].max
    end
    last = fitting_end(@view_start, @current_text.length, available)
    draw_text(x, rect.y, width, rect.height, @current_text[@view_start...last])
    caret_x = x + text_size(@current_text[@view_start...@cursor_index]).width
    caret_height = [contents.font.size, rect.height].min
    contents.fill_rect(caret_x, rect.y + (rect.height - caret_height) / 2,
                       2, caret_height, contents.font.color)
  end

  def draw_history(rect)
    return rect if ExecutorModule::COMMANDS_HISTORY.count == 0
    visible_commands = ExecutorModule::COMMANDS_HISTORY.last(max_line_count / 2)
    return rect if not visible_commands

    # if has partial command, draw only value
    if visible_commands.count * 2 > max_line_count - 1
      draw_command_value(rect, visible_commands[0])
      visible_commands.shift
      rect.y += line_height
    end

    for command in visible_commands do
      draw_text(rect, '>>> ' + command.command, 0)
      rect.y += line_height
      draw_command_value(rect, command)
      rect.y += line_height
    end

    rect
  end

  def command_error_color
    return Color.new(255, 0, 0)
  end

  def draw_command_value(rect, command)
    if command.is_error?
      b_color = contents.font.color.dup
      contents.font.color = command_error_color
      draw_text(rect, command.value, 0)
      contents.font.color = b_color
    else
      draw_text(rect, command.value, 0)
    end
  end
end

module ExecutorEnvironment
  def self.execute(command)
    return eval(command)
  end
end

end # ModLoader.version != "2.4"

end # not $imported["IDL-ExecutorScene"]
