# Cache.face owns the shared bitmap. Drawing a battle portrait must not dispose
# it: doing so forces another image load at every battle-status refresh.
# Keep the original game's crop and signature; Cache.clear handles lifetime.
$imported ||= {}
unless $imported["IDL-BattlePortraitCacheFix"]
if defined?(ED::BTL_FACE_RECT_X) &&
    defined?(ED::BTL_FACE_RECT_Y) && defined?(ED::BTL_FACE_RECT_WIDTH) &&
    defined?(ED::BTL_FACE_RECT_HEIGHT) &&
    Window_Base.method_defined?(:draw_battle_face)
  class Window_Base
    def draw_battle_face(face_name, face_index, x, y, size = 96)
      bitmap = Cache.face(face_name)
      rect = Rect.new(face_index % 4 * 96 + ED::BTL_FACE_RECT_X,
                      face_index / 4 * 96 + ED::BTL_FACE_RECT_Y,
                      ED::BTL_FACE_RECT_WIDTH, ED::BTL_FACE_RECT_HEIGHT)
      contents.blt(x, y, bitmap, rect)
    end
  end
  $imported["IDL-BattlePortraitCacheFix"] = "1.0"
end
end
