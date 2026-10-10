# Small map optimizations for the original game scripts. Load before BSMP's
# Sprite_Character wrappers (1240). No offscreen culling or event/AI throttling.
# Rename this file to .rb.disabled and restart to disable everything, or toggle:
#   MapUpdateOptimizations.position = false
#   MapUpdateOptimizations.aura = false
#   MapUpdateOptimizations.autorun = false
# When editing $data_common_events entries in place at runtime, call
#   MapUpdateOptimizations.invalidate_autoruns
# Replacing/resizing the database and assigning CommonEvent#trigger invalidate
# automatically. The cache is module-owned and is never written into saves.

$imported ||= {}
unless $imported["IDL-MapUpdateOptimizations"]
$imported["IDL-MapUpdateOptimizations"] = "1.0"

module MapUpdateOptimizations
  class << self
    attr_accessor :position, :aura, :autorun
    attr_reader :position_installed

    def invalidate_autoruns
      @database = @autorun_candidates = nil
    end

    def autorun_candidates
      database = $data_common_events
      if !@database.equal?(database) || @database_size != database.size
        # Preserve database order, including priority when multiple switches
        # are enabled. Switch state itself is deliberately never cached.
        @autorun_candidates = database.select { |event| event && event.autorun? }
        @database = database
        @database_size = database.size
      end
      @autorun_candidates
    end

    def install_position
      @position_installed = true
    end
  end
  self.position = self.aura = self.autorun = true
end

# Replace only the known VX Ace SP1 wrapper, not an unrelated mod's method.
# Keep screen_x/y/z: they include the game's coordinate and looping-map rules.
if Sprite_Character.method_defined?(:vxace_sp1_update_position)
  position_source = Sprite_Character.instance_method(:update_position).source_location
  if position_source && (position_source[0] == "{0123}" ||
      File.basename(position_source[0]) =~ /\A123 - /)
    class Sprite_Character
      alias mapopt_original_update_position update_position
      def update_position
        return mapopt_original_update_position unless MapUpdateOptimizations.position
        sx = @character.screen_x
        sy = @character.screen_y
        move_animation(sx - x, sy - y)
        self.x = sx
        self.y = sy
        self.z = @character.screen_z
      end
    end
    MapUpdateOptimizations.install_position
  end
end

if Sprite.method_defined?(:star_aura_effects_update)
  class Sprite
    alias mapopt_original_aura_update star_aura_effects_update
    def star_aura_effects_update(target)
      if MapUpdateOptimizations.aura && target &&
          !@star_aura_effect_update && !target.star_aura_effect_update &&
          @star_aura_effect_keys && @star_aura_effect_keys.empty? &&
          @star_aura_effect_sprites && @star_aura_effect_sprites.empty? &&
          target.aura_effect_data.empty?
        return @star_aura_effect_sprites
      end
      mapopt_original_aura_update(target)
    end
  end
end

class Game_Map
  alias mapopt_original_setup_autorun setup_autorun_common_event
  def setup_autorun_common_event
    return mapopt_original_setup_autorun unless MapUpdateOptimizations.autorun
    event = MapUpdateOptimizations.autorun_candidates.find do |candidate|
      $game_switches[candidate.switch_id]
    end
    @interpreter.setup(event.list) if event
    event
  end
end

class RPG::CommonEvent
  alias mapopt_original_trigger_set trigger=
  def trigger=(value)
    result = self.mapopt_original_trigger_set(value)
    MapUpdateOptimizations.invalidate_autoruns
    result
  end
end

end
