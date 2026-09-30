# Observable RGSS drawing surface for BSMP window tests. The native compositor
# is not emulated; contents ownership, skin pixels and draw bounds are checked.
require_relative 'bsmp_rgss'

Rect = Struct.new(:x, :y, :width, :height)
class Font
  class << self; attr_accessor :default_size; end
  self.default_size = 24
  attr_accessor :size, :color, :name
  def initialize
    @size, @color, @name = Font.default_size, Color.new(255, 255, 255, 255), 'GameFont'
  end
end

class Bitmap
  attr_reader :width, :height, :font, :fills, :draws, :clears
  def initialize(width, height)
    @width, @height, @font = width, height, Font.new
    @fills, @draws, @clears = [], [], 0
  end
  def initialize_copy(source)
    super
    @fills, @draws = source.fills.dup, source.draws.dup
    @font = source.font.dup
  end
  def clear
    @fills.clear
    @draws.clear
    @clears += 1
  end
  def clear_rect(*args); fill_rect(*args, Color.new(0, 0, 0, 0)); end
  def fill_rect(*args)
    color = args.pop
    rect = args.size == 1 ? args.first : Rect.new(*args)
    raise 'negative rectangle' if rect.width < 0 || rect.height < 0
    @fills << [rect, color.dup]
  end
  def get_pixel(x, y)
    entry = @fills.reverse.find { |r, _| x >= r.x && y >= r.y && x < r.x + r.width && y < r.y + r.height }
    entry ? entry.last.dup : Color.new(0, 0, 0, 0)
  end
  def blt(x, y, source, rect)
    rect.height.times do |dy|
      rect.width.times { |dx| fill_rect(x + dx, y + dy, 1, 1, source.get_pixel(rect.x + dx, rect.y + dy)) }
    end
  end
  def draw_text(*args); @draws << args; end
  def text_size(text); Rect.new(0, 0, text.size * 10 * font.size / 24, font.size); end
  def dispose; @disposed = true; end
  def disposed?; !!@disposed; end
end

module Cache
  def self.system(name)
    if !@skin || @skin.disposed?
      @skin = Bitmap.new(128, 128).tap { |skin| skin.fill_rect(0, 0, 128, 128, Color.new(80, 120, 64, 255)) }
    end
    @skin
  end
end
module Graphics
  def self.width; 544; end
  def self.height; 416; end
  def self.frame_rate; 60; end
end
class WindowTone
  attr_reader :values
  def set(*values); @values = values; end
end

class Window_Base
  attr_accessor :x, :y, :width, :height, :z, :openness, :visible, :active,
                :windowskin, :back_opacity, :opacity, :contents_opacity
  attr_reader :contents, :tone, :updates
  def initialize(x = 0, y = 0, width = 200, height = 100)
    @x, @y, @width, @height = x, y, width, height
    @z, @openness, @visible, @active = 100, 255, true, false
    @opacity, @back_opacity, @contents_opacity, @updates = 255, 192, 255, 0
    @tone, @contents = WindowTone.new, Bitmap.new(1, 1)
    @windowskin = Cache.system('Window')
    update_tone
    create_contents
    change_window_skin # BS2's script 254 initializer hook.
  end
  def standard_padding; 12; end
  def fitting_height(rows); rows * line_height + standard_padding * 2; end
  def line_height; 24; end
  def contents_width; width - standard_padding * 2; end
  def contents_height; height - standard_padding * 2; end
  def create_contents
    @contents.dispose
    @contents = Bitmap.new([contents_width, 1].max, [contents_height, 1].max)
  end
  def normal_color; windowskin.get_pixel(64, 96); end
  def change_color(color); contents.font.color = color.dup; end
  def text_size(text); contents.text_size(text); end
  def activate; @active = true; end
  def deactivate; @active = false; end
  def open?; @openness == 255; end
  def close; @openness = 0; end
  def draw_text(*args); contents.draw_text(*args); end
  def update_tone; tone.set(20, -10, 30, 0); end
  def change_window_skin; self.windowskin = Cache.system('Window'); end
  def update; @updates += 1; update_tone; end
  def dispose
    contents.dispose unless disposed?
    @disposed = true
  end
  def disposed?; !!@disposed; end
end
