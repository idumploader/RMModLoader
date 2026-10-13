require 'minitest/autorun'
require 'ostruct'
require_relative 'bsmp_window_rgss'

# Use the actual engine's selectable/command/item classes, with an observable
# native drawing surface. Other BSMP suites only need the loading stubs.
[:ModMenu_CommandWindow, :ModMenu_DescriptionWindow].each do |name|
  Object.send(:remove_const, name)
end

class Rect
  def initialize(x = 0, y = 0, width = 0, height = 0); super; end
  def set(*args)
    args = args.first.to_a if args.size == 1
    self.x, self.y, self.width, self.height = args
  end
  def empty; set(0, 0, 0, 0); end
end

class Sprite
  attr_accessor :bitmap, :x, :y, :z, :zoom_x, :zoom_y, :visible, :opacity
  def dispose; @disposed = true; end
  def disposed?; !!@disposed; end
end

class Window_Base
  attr_accessor :padding, :padding_bottom, :oy
  attr_reader :icons, :disposals, :colored_text
  alias trade_test_initialize initialize
  def initialize(*args)
    @padding, @padding_bottom, @oy = standard_padding, standard_padding, 0
    @cursor_rect, @icons, @colored_text = Rect.new, [], []
    trade_test_initialize(*args)
  end
  def cursor_rect; @cursor_rect; end
  def update_padding; self.padding = standard_padding; end
  def reset_font_settings(color = normal_color)
    contents.font.size = Font.default_size
    change_color(color)
  end
  def change_color(color, enabled = true)
    contents.font.color = color.dup
    contents.font.color.alpha = enabled ? 255 : 160
  end
  def text_color(index); Color.new(index, index, index, 255); end
  def system_color; text_color(16); end
  def draw_icon(*args); @icons << args; end
  def draw_text(*args)
    @colored_text << [args, contents.font.color.dup]
    contents.draw_text(*args)
  end
  alias trade_test_dispose dispose
  def dispose
    @disposals = (@disposals || 0) + 1
    trade_test_dispose
  end
end
module Graphics
  class << self; attr_accessor :frame_count; end
  self.frame_count = 0
end
module Sound
  def self.play_cursor; end
  def self.play_ok; end
  def self.play_cancel; end
  def self.play_buzzer; end
end
module ModLoader
  module Keyboard
    [:F10, :RETURN, :SPACE, :ESC, :UP, :DOWN, :LEFT, :RIGHT,
     :W, :A, :S, :D, :Q, :E, :NEXT, :PRIOR].each_with_index { |key, i| const_set(key, i + 32) }
  end
  class TestStore
    def [](key); nil; end
  end
  class << self
    attr_accessor :held, :triggered, :repeated
    def input_press?(key); (@held || []).include?(key); end
    def input_trigger?(key); (@triggered || []).include?(key); end
    def input_repeat?(key); (@repeated || @triggered || []).include?(key); end
  end
  module I18n
    def self.t(key, default = nil); self[key]; end
    def self.language; :en; end
  end
end
module SceneManager
  class << self; attr_accessor :scene; end
end
class Scene_Base
  def update; update_basic; end
  def update_basic
    instance_variables.each do |name|
      value = instance_variable_get(name)
      value.update if value.is_a?(Window_Base) && !value.disposed?
    end
  end
  def terminate
    instance_variables.each do |name|
      value = instance_variable_get(name)
      value.dispose if value.is_a?(Window_Base) && !value.disposed?
    end
  end
end
class Scene_Map
  attr_reader :world_ticks
  def update; @world_ticks = (@world_ticks || 0) + 1; super; end
end

scripts = File.expand_path('../../../decompile_data/decompile/Scripts', __dir__)
['1 - Vocab.rb', '53 - Window_Selectable.rb', '54 - Window_Command.rb',
 '62 - Window_ItemList.rb'].each { |file| load File.join(scripts, file) }

# Load the real rarity palette and final item-name overrides without unrelated
# status/equipment windows. Window_Base's native superclass is stubbed above.
palette_path = File.join(scripts, '257 - 物品颜色描绘 Ver.1.3.rb')
palette = File.read(palette_path).split('class Window_Base').first
eval(palette, TOPLEVEL_BINDING, palette_path)
fix_path = File.join(scripts, '299 - WindowFix.rb')
fix = File.read(fix_path).split('class Window_Base < Window', 2).last.split('class Window_Status', 2).first
eval('class Window_Base' + fix, TOPLEVEL_BINDING, fix_path)

load File.expand_path('../../mod_loader/framework/loader.rb', __dir__)
load File.expand_path('../../mod_loader/framework/modmenu/bootstrap.rb', __dir__)
load File.expand_path('../../mod_loader/bsmp/ui/window.rb', __dir__)
