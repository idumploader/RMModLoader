$imported ||= {}
if !$imported['BS-CovenantScaleFix'] && defined?(BSMenuScaleFix) &&
    defined?(Window_SptActor) && defined?(Window_SptSpirit)
$imported['BS-CovenantScaleFix'] = true
class Window_SptActor
  include BSResolutionFix::WindowMetrics
  include BSResolutionFix::NativeActorDrawing
  def initialize(actor)
    @actor, @spirit, @index, @diff_on = actor, nil, 0, false
    super(0, 0, Graphics.width, fitting_height(5))
    refresh
  end
  def refresh
    contents.clear
    reset_font_settings
    return unless @actor
    right = contents.width - BSMenuScaleFix.partner_width
    face = [BSMenuScaleFix.p(96), contents.height - line_height].min
    draw_actor_name(@actor, 0, 0, right)
    bsresolution_face(@actor, 0, line_height, face)
    start = face + BSMenuScaleFix.p(12)
    gap = BSMenuScaleFix.p(12)
    column = (right - start - gap * 2) / 2
    8.times do |i|
      x = start + (i / 4) * (column + gap)
      y = (i % 4 + 1) * line_height
      label = column / 3
      change_color(system_color)
      draw_text(x, y, label, line_height, Vocab::param(i))
      now = @actor.param(i)
      change_color(normal_color)
      preview = @diff_on && (@spirit || @actor.partners[@index])
      value_width = preview ? (column - label) / 2 : column - label
      draw_text(x + label, y, value_width, line_height, now, 2)
      if preview
        new_value = @actor.v_chg_param(@spirit ? @spirit.spirit_id : 0, @index, i)
        change_color(param_change_color(new_value - now))
        draw_text(x + label + value_width, y, value_width, line_height, "\u2192#{new_value}", 2)
      end
    end
    change_color(system_color)
    draw_text(right, 0, BSMenuScaleFix.partner_width, line_height, "\u041a\u043e\u0432\u0435\u043d\u0430\u043d\u0442")
  end
  def part_refresh(clear = true); refresh; end
end
class Window_SptListBase
  include BSResolutionFix::WindowMetrics
  def draw_item(index)
    item = i_item(index)
    rect = item_rect(index)
    return draw_empty_text(rect) unless item
    reset_font_settings
    enabled = enable?(item)
    bitmap = Cache.character(item.character_name)
    single = item.character_name =~ /\A[!]?\$/
    cw = bitmap.width / (single ? 3 : 12)
    ch = bitmap.height / (single ? 4 : 8)
    n = item.character_index
    source = single ? Rect.new(cw, 0, cw, ch) : Rect.new((n % 4 * 3 + 1) * cw, n / 4 * 4 * ch, cw, ch)
    size = line_height
    ratio = [size.to_f / cw, size.to_f / ch].min
    width = (cw * ratio).round
    height = (ch * ratio).round
    contents.stretch_blt(Rect.new(rect.x, rect.y + (size - height) / 2, width, height), bitmap, source, enabled ? 255 : translucent_alpha)
    gap = BSMenuScaleFix.p(4)
    change_color(normal_color, enabled)
    draw_text(rect.x + width + gap, rect.y, [rect.width - width - gap, 1].max, line_height, item.name)
  end
end
class Window_SptSpirit
  include BSResolutionFix::CanvasWindow
  alias bscovenant_initialize initialize
  alias bscovenant_refresh refresh
  def initialize(*args)
    @bsresolution_canvas_scale = BSResolutionFix.scale
    bscovenant_initialize(*args)
  end
  def contents_width
    value = super
    @bsresolution_drawing_canvas ? (value / @bsresolution_canvas_scale).round : value
  end
  def page_skills
    height = @bsresolution_drawing_canvas ? contents.height : contents.height / @bsresolution_canvas_scale
    [[((height - line_height * 2) / line_height).floor * sr, sr].max, 9999].min
  end
  def refresh
    create_contents if contents_width != contents.width
    bsresolution_canvas_refresh { bscovenant_refresh }
    self.ox = (ox * @bsresolution_canvas_scale).round
  end
  def draw_face(name, index, x, y, enabled = true)
    bitmap = Cache.face(name)
    source = BSFaceSheet.rect(bitmap, index)
    size = line_height * 2
    contents.stretch_blt(Rect.new(x, y, size, size), bitmap, source, enabled ? 255 : translucent_alpha)
  end
end
class Scene_EditPartner
  alias bscovenant_start start
  def start
    bscovenant_start
    bscovenant_layout
  end
  def bscovenant_layout
    width = BSMenuScaleFix.partner_width
    x = Graphics.width - width
    bottom = @actor_window.height
    top = @actor_window.line_height
    BSMenuScaleFix.resize(@partner_window, x, top, width, bottom - top)
    BSMenuScaleFix.resize(@sptlist_window, x, bottom, width, Graphics.height - bottom)
    BSMenuScaleFix.resize(@spirit_window, 0, bottom, x, Graphics.height - bottom)
  end
end
end
