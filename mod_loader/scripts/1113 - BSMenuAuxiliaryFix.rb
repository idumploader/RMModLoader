# BLACK SOULS II menu additions. Load after the game's final Scene_Menu.start:
# its location-window script runs after 456 and otherwise overwrites that hook.
# Requires the BS-specific resolution UI; no changes to generic RGSS windows.
$imported ||= {}
if !$imported['BS-MenuAuxiliaryFix'] && defined?(BSResolutionFix::WindowMetrics) &&
    ModLoader.hrfix_enabled && defined?(Window_Mapname) && defined?(Prico)
$imported['BS-MenuAuxiliaryFix'] = true

# The original game has one Sen window; other editions have Window_Var1..3.
if defined?(Window_Var) && Prico.const_defined?(:Var_Num) &&
    Prico.const_defined?(:Var_Prefix) && Prico.const_defined?(:Var_Suffix)
class Window_Var
  include BSResolutionFix::WindowMetrics
  alias bsresolution_sen_initialize initialize
  def initialize
    bsresolution_sen_initialize
    self.width = BSResolutionFix.menu_column_width
    self.height = fitting_height(2)
    self.padding = standard_padding
    create_contents
    refresh
  end

  def refresh
    contents.clear
    reset_font_settings
    change_color(system_color)
    draw_text(0, -BSResolutionFix.pixels(2), contents.width, line_height,
      Prico::Var_Prefix)
    change_color(normal_color)
    value = $game_variables[Prico::Var_Num]
    suffix = Prico::Var_Suffix.to_s
    text = suffix.empty? ? value.to_s : "#{value} #{suffix}"
    draw_text(0, line_height - BSResolutionFix.pixels(4), contents.width,
      line_height, text, 2)
  end
end
end

class Scene_Menu
  alias bsresolution_auxiliary_final_start start
  def start
    bsresolution_auxiliary_final_start
    bsresolution_place_auxiliary_windows
  end

  def bsresolution_place_auxiliary_windows
    if @map_window.is_a?(Window_Mapname)
      @map_window.x = Graphics.width - @map_window.width
      @map_window.y = Graphics.height - @map_window.height
    end
    return unless @gold_window
    bottom = @gold_window.y
    [@Var_window, @Var_window1, @Var_window2, @Var_window3].compact.uniq.each do |window|
      bottom -= window.height
      window.x = @gold_window.x
      window.y = bottom
    end
  end
end
end
