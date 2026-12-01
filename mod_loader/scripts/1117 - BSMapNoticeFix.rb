# BLACK SOULS II map notifications, applied after the final game scripts.
if defined?(BSMenuScaleFix) && defined?(Window_Getinfo)
source = Window_Getinfo.instance_method(:initialize).source_location
unless source && (source[0].include?('456 - BSMenuResolutionFix.rb') ||
                  source[0].include?('1117 - BSMapNoticeFix.rb'))
class Window_Getinfo
  include BSResolutionFix::CanvasWindow
  alias bslate_getinfo_initialize initialize
  alias bslate_getinfo_refresh refresh
  def initialize(*args)
    @bslate_getinfo_initializing = true
    bslate_getinfo_initialize(*args)
    @bsresolution_canvas_scale = BSResolutionFix.category_scale
    self.x = (-16 * @bsresolution_canvas_scale).round
    self.width = (672 * @bsresolution_canvas_scale).round
    self.height = (70 * @bsresolution_canvas_scale).round
    self.padding = standard_padding
    create_contents
    if Y_TYPE == 0
      self.y = ((-14 + @i * 40) * @bsresolution_canvas_scale).round
    else
      self.y = Graphics.height - ((58 + @i * 40) * @bsresolution_canvas_scale).round
    end
    @bslate_getinfo_initializing = false
    # The original refresh grants the item. Execute it exactly once.
    refresh(*@bslate_getinfo_pending)
    @bslate_getinfo_pending = nil
  end
  def refresh(*args)
    if @bslate_getinfo_initializing
      @bslate_getinfo_pending = args
      return
    end
    bsresolution_canvas_refresh do
      bslate_getinfo_refresh(*args)
      bsresolution_redraw_item_notice(*args) if (0..2).include?(args[1])
    end
  end
  def bsresolution_fit_notice_text(text, width)
    return text if contents.text_size(text).width <= width
    shortened = text.dup
    shortened = shortened[0, shortened.length - 1] while !shortened.empty? && contents.text_size(shortened + '...').width > width
    shortened.empty? ? '' : shortened + '...'
  end
  def bsresolution_redraw_item_notice(id, type, text, value)
    data = [$data_items, $data_weapons, $data_armors][type][id]
    reset_font_settings
    quantity = "\u0445 #{value}"
    quantity_width = contents.text_size(quantity).width + 8
    name_width = [contents.text_size(data.name).width + 28, (contents.width * 0.48).floor].min
    quantity_x = 4 + name_width + 8
    description_x = quantity_x + quantity_width + 12
    @bslate_getinfo_columns = [4 + name_width, quantity_x, quantity_x + quantity_width, description_x]
    contents.clear
    contents.fill_rect(0, 14, contents.width, 24, B_COLOR)
    display = data.dup
    display.name = bsresolution_fit_notice_text(data.name, [name_width - 28, 0].max)
    draw_icon(data.icon_index, 4, 14)
    color = normal_color
    if defined?(ItemLevelDrawer) && data.note =~ /<\u54c1\u8d28 (\d+)>/i
      palette = ItemLevelDrawer::ColorSet[[$1.to_i - 1, 0].max]
      color = palette.is_a?(Color) ? palette : Color.new(*palette) if palette
    end
    change_color(color)
    # The game's quality drawer uses draw_text_ex without a width limit.
    contents.draw_text(32, 14, [name_width - 28, 0].max, line_height, display.name)
    change_color(normal_color)
    contents.draw_text(quantity_x, 14, quantity_width, line_height, quantity)
    description_width = [contents.width - description_x - 4, 0].max
    contents.draw_text(description_x, 14, description_width, line_height,
      bsresolution_fit_notice_text(description(data), description_width))
    contents.font.size = 14
    caption_width = [contents.text_size(text).width + 4, contents.width].min
    contents.fill_rect(0, 0, caption_width, 14, B_COLOR)
    contents.draw_text_f(4, 0, contents.width - 4, 14, text)
  end
end
end
end
