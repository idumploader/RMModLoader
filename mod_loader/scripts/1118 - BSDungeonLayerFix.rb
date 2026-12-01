# BLACK SOULS II's W_REGULAR HUD: keep the authored distance to the right edge.
$imported ||= {}
if !$imported['BS-DungeonLayerFix'] && defined?(BSMenuScaleFix) &&
    defined?(Window_Regular) && defined?(W_REGULAR)
$imported['BS-DungeonLayerFix'] = true
class Window_Regular
  include BSResolutionFix::CanvasWindow
  alias bslayer_initialize initialize
  alias bslayer_x x
  alias bslayer_y y
  alias bslayer_width width
  alias bslayer_height height
  alias bslayer_draw_all_item draw_all_item
  alias bslayer_part_refresh part_refresh
  def initialize
    @bsresolution_canvas_scale = BSResolutionFix.category_scale
    bslayer_initialize
  end
  def x
    return bslayer_x unless SceneManager.scene_is?(Scene_Map)
    Graphics.width - ((640 - bslayer_x) * bslayer_scale).round
  end
  def bslayer_scale; @bsresolution_canvas_scale ||= BSResolutionFix.category_scale; end
  def y; (bslayer_y * bslayer_scale).round; end
  def width; (bslayer_width * bslayer_scale).round; end
  def height; (bslayer_height * bslayer_scale).round; end
  def contents_width
    value = super
    @bsresolution_drawing_canvas ? (value / @bsresolution_canvas_scale).round : value
  end
  def bslayer_drawing
    bslayer_scale
    previous = @bsresolution_drawing_canvas
    @bsresolution_drawing_canvas = true
    yield
  ensure
    @bsresolution_drawing_canvas = previous
  end
  def draw_all_item
    bslayer_drawing { bslayer_draw_all_item }
  end
  def part_refresh(*args)
    bslayer_drawing { bslayer_part_refresh(*args) }
  end
end
end
