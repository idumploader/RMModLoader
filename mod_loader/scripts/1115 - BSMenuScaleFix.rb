# BLACK SOULS II only: final game classes must exist before applying UI fixes.
# No global Window_Base changes, save changes or gameplay hooks.
$imported ||= {}
if !$imported['BS-MenuScaleFix'] && defined?(BSResolutionFix::WindowMetrics) &&
    defined?(BSResolutionFix::CanvasWindow) && defined?(Oxib_status) &&
    defined?(Spirits) && ModLoader.hrfix_enabled
$imported['BS-MenuScaleFix'] = true
module BSMenuScaleFix
  def self.p(value); BSResolutionFix.pixels(value); end
  def self.shop_width; [p(340), Graphics.width * 3 / 5].min; end
  def self.partner_width; [p(220), Graphics.width / 3].min; end
  def self.resize(window, x, y, width, height)
    window.move(x, y, width, height)
    window.padding = window.standard_padding
    window.create_contents
    window.refresh
    window.update_cursor if window.respond_to?(:update_cursor)
  end
end

[Window_SkillCommand, Window_SkillStatus, Window_EquipStatus, Window_EquipSlot,
 Window_ShopCommand, Window_ShopBuy, Window_ShopNumber, Window_ShopStatus].each do |klass|
  klass.send(:include, BSResolutionFix::WindowMetrics)
end

class Window_SkillCommand
  def window_width; BSMenuScaleFix.p(160); end
end
class Window_SkillStatus
  include BSResolutionFix::NativeActorDrawing
  def window_width; Graphics.width - BSMenuScaleFix.p(160); end
  def refresh
    contents.clear
    reset_font_settings
    return unless @actor
    gap = BSMenuScaleFix.p(12)
    face = [BSMenuScaleFix.p(96), contents.height].min
    bsresolution_face(@actor, 0, (contents.height - face) / 2, face)
    x = face + gap
    available = contents.width - x
    left = (available - gap) / 2
    y = (contents.height - line_height * 3) / 2
    draw_actor_name(@actor, x, y, left)
    draw_text(x, y + line_height, left, line_height, "#{Vocab::level_a} #{@actor.level}")
    draw_actor_icons(@actor, x, y + line_height * 2, left)
    x += left + gap
    right = contents.width - x
    draw_actor_class(@actor, x, y, right)
    bsresolution_resource(@actor, x, y + line_height, right, :hp)
    bsresolution_resource(@actor, x, y + line_height * 2, right, :mp)
  end
end

class Window_EquipStatus
  # Do not use the early canvas initializer: native rows are scaled here.
  def initialize(x, y)
    @actor = @temp_actor = nil
    super(x, y, window_width, fitting_height(7))
    refresh
  end
  def window_width; BSMenuScaleFix.p(280); end
  def draw_item(x, y, param_id)
    reset_font_settings
    label = BSMenuScaleFix.p(64)
    arrow = BSMenuScaleFix.p(20)
    number = (contents.width - label - arrow) / 2
    change_color(system_color)
    draw_text(x, y, label, line_height, Vocab::param(param_id))
    change_color(normal_color)
    draw_text(x + label, y, number, line_height, @actor.param(param_id), 2) if @actor
    change_color(system_color)
    draw_text(x + label + number, y, arrow, line_height, "\u2192", 1)
    if @temp_actor
      change_color(param_change_color(@temp_actor.param(param_id) - @actor.param(param_id)))
      draw_text(x + label + number + arrow, y, number, line_height, @temp_actor.param(param_id), 2)
    end
  end
end
class Window_EquipSlot
  alias bsmenuscale_create_contents create_contents
  def create_contents
    bsmenuscale_create_contents
    reset_font_settings
  end
  def draw_item(index)
    return unless @actor
    reset_font_settings
    rect = item_rect_for_text(index)
    label = [BSMenuScaleFix.p(100), rect.width / 3].min
    change_color(system_color, enable?(index))
    draw_text(rect.x, rect.y, label, line_height, slot_name(index))
    draw_item_name(@actor.equips[index], rect.x + label, rect.y, enable?(index), rect.width - label)
  end
end

class Window_ShopBuy
  def window_width; BSMenuScaleFix.shop_width; end
  def draw_item(index)
    item = @data[index]
    rect = item_rect(index)
    reset_font_settings
    cost = price(item).to_s
    cost_width = text_size(cost).width + BSMenuScaleFix.p(8)
    draw_item_name(item, rect.x, rect.y, enable?(item), [rect.width - cost_width, 1].max)
    draw_text(rect.x + rect.width - cost_width, rect.y, cost_width, line_height, cost, 2)
  end
end
class Window_ShopNumber
  def window_width; BSMenuScaleFix.shop_width; end
  def cursor_width; text_size(@max.to_s).width + BSMenuScaleFix.p(12); end
  def refresh
    contents.clear
    reset_font_settings
    draw_item_name(@item, 0, item_y, true, [cursor_x - BSMenuScaleFix.p(32), 1].max)
    draw_number
    draw_total_price
  end
  def draw_number
    change_color(normal_color)
    draw_text(cursor_x - BSMenuScaleFix.p(28), item_y, BSMenuScaleFix.p(22), line_height, "\u00d7")
    draw_text(cursor_x, item_y, cursor_width - BSMenuScaleFix.p(4), line_height, @number, 2)
  end
end
class Window_ShopStatus
  def page_size
    [[(contents.height - line_height * 2) / (line_height * 2.4), 1].max.to_i, 4].min
  end
  def draw_actor_equip_info(x, y, actor)
    enabled = actor.equippable?(@item)
    change_color(normal_color, enabled)
    draw_text(x, y, contents.width * 2 / 3, line_height, actor.name)
    item1 = current_equipped_item(actor, @item.etype_id)
    draw_actor_param_change(x, y, actor, item1) if enabled
    draw_item_name(item1, x, y + line_height, enabled, contents.width - x)
  end
end

# Preserve the game's status pages while giving both parameter columns room.
class Window_Status
  include BSResolutionFix::CanvasWindow
  alias bsmenuscale_status_initialize initialize
  alias bsmenuscale_status_draw_item draw_item
  def initialize(actor)
    bsmenuscale_status_initialize(actor)
    @bsresolution_canvas_scale = BSResolutionFix.scale
    self.width = [BSMenuScaleFix.p(520), Graphics.width].min
    self.height = Graphics.height
    self.x = (Graphics.width - width) / 2
    self.y = 0
    self.padding = standard_padding
    create_contents
    refresh
  end
  def refresh
    return unless contents && @actor
    if @bsresolution_canvas_scale
      bsresolution_canvas_refresh { contents.clear; bsmenuscale_status_draw_item(@actor, @page) }
    else
      contents.clear
      bsmenuscale_status_draw_item(@actor, @page)
    end
  end
  def window_width; contents.width - 8; end
  def window_height; contents.height - 8; end
  def draw_parameters(x, y)
    6.times do |i|
      change_color(system_color)
      draw_text(x, y + line_height * i, 76, line_height, Vocab::param(i + 2))
      change_color(normal_color)
      draw_text(x + 80, y + line_height * i, 112, line_height, @actor.param(i + 2), 2)
    end
  end
  def draw_ex_parameters(x, y)
    x = [x, 228].max
    draw_actor_ex_param(@actor, x, y)
    draw_actor_sp_param(@actor, x, y + line_height * EX_PARAM.size)
  end
  def text_width; 156; end
  def bsmenuscale_page_text(page)
    "\u2190 #{page + 1} / #{NUMBER_PAGES} \u2192"
  end
  def bsmenuscale_page_rect(page)
    width = contents.text_size(bsmenuscale_page_text(page)).width + 12
    Rect.new(contents.width - width - 4, 0, width, line_height)
  end
  def draw_page_selection(x, y, page)
    change_color(system_color)
    draw_text(bsmenuscale_page_rect(page), bsmenuscale_page_text(page), 2)
  end
  def draw_actor_level(actor, x, y)
    change_color(system_color)
    width = [bsmenuscale_page_rect(@page).x - x - 12, 1].max
    draw_text(x, y, width, line_height, "#{Vocab::level_a} #{actor.level}")
  end
  def draw_actor_hpmptp(actor, x, y)
    width = contents.width - x - 4
    [:hp, :mp].each_with_index do |kind, index|
      hp = kind == :hp
      row = y + line_height * index
      draw_gauge(x, row, width, hp ? actor.hp_rate : actor.mp_rate,
        hp ? hp_gauge_color1 : mp_gauge_color1, hp ? hp_gauge_color2 : mp_gauge_color2)
      change_color(system_color)
      draw_text(x, row, 32, line_height, hp ? Vocab::hp_a : Vocab::mp_a)
      change_color(hp ? hp_color(actor) : mp_color(actor))
      value = hp ? "#{actor.hp}/#{actor.mhp}" : "#{actor.mp}/#{actor.mmp}"
      draw_text(x + 36, row, width - 36, line_height, value, 2)
    end
    draw_actor_tp(actor, x, y + line_height * 2, width) if $data_system.opt_display_tp
  end
end

Window_MapName.send(:include, BSResolutionFix::CategoryMetrics) if defined?(BSResolutionFix::CategoryMetrics)
end
