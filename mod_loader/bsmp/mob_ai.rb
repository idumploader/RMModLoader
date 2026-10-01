# BSMP mob targeting — perception and movement for the map owner.

module BSMP
  module Mobs
    module AI
      def self.distance(event, player)
        event.distance_x_from(player.x).abs + event.distance_y_from(player.y).abs
      end

      def self.nearest_player(event, detectable)
        nearest, best = nil, nil
        candidates = [$game_player]
        if Runtime.players && $game_map
          Runtime.players.bsmp_players.each_value do |player|
            candidates << player if player.map_id == $game_map.map_id
          end
        end
        candidates.each do |player|
          next if detectable && player.bsmp_stealth?
          distance = distance(event, player)
          next if best && distance >= best
          nearest, best = player, distance
        end
        nearest
      end
    end
  end
end

class Game_Event < Game_Character
  # No fallback to the local player when everybody is invisible.
  def bsmp_target_player
    BSMP::Mobs::AI.nearest_player(self, true)
  end

  # The game's optional symbol AI also uses this distance for opacity. Preserve
  # its visual meaning even when no player can be detected by the enemy.
  if method_defined?(:distance_from_player)
    def distance_from_player
      player = BSMP::Mobs::AI.nearest_player(self, false)
      BSMP::Mobs::AI.distance(self, player)
    end
  end

  if method_defined?(:active_symbol_encount?)
    alias bsmp_original_active_symbol_encount? active_symbol_encount?
    def active_symbol_encount?
      return bsmp_original_active_symbol_encount? unless BSMP::Runtime.network_running?
      return false if $game_map.interpreter.running?
      if @erased || !bsmp_target_player
        end_forming if @forming
        @forming = false
        return false
      end
      true
    end
  end

  if method_defined?(:reaction?)
    alias bsmp_original_reaction? reaction?
    def reaction?
      return bsmp_original_reaction? unless BSMP::Runtime.network_running?
      player = bsmp_target_player
      player && BSMP::Mobs::AI.distance(self, player) <= reaction_distance
    end
  end

  if method_defined?(:reaction_movement)
    alias_method :bsmp_orig_reaction_movement, :reaction_movement
    def reaction_movement
      target = bsmp_target_player
      return nonreaction_movement unless target
      return bsmp_orig_reaction_movement if target.equal?($game_player) # host nearest: stock behaviour
      @move_speed = @reaction_after_speed
      @move_frequency = @reaction_after_frequency
      if @symbol_away_level && @symbol_away_level != 0 && away?
        move_away_from_character(target)
      else
        move_toward_character(target)
      end
    end
  end

  # Autonomous movement (incl. the symbol-AI chase) is gated by near_the_screen?,
  # which measures distance from the HOST's camera ($game_player). So an enemy off
  # the host's screen never moved even when right next to a guest (it would notice —
  # balloon — but not chase). On the host, also count "near a remote guest on this
  # map" as on-screen, so the host keeps simulating it for the guest. dx/dy are the
  # stock screen half-extents in tiles.
  if method_defined?(:near_the_screen?)
    alias_method :bsmp_orig_near_the_screen?, :near_the_screen?
    def near_the_screen?(dx = 12, dy = 8)
      return true if bsmp_orig_near_the_screen?(dx, dy)
      return false if not BSMP::MapAuthority.map_owner_here?
      return false if not BSMP::Runtime.players
      BSMP::Runtime.players.bsmp_players.each_value do |pl|
        next if pl.map_id != $game_map.map_id
        return true if distance_x_from(pl.x).abs <= dx && distance_y_from(pl.y).abs <= dy
      end
      false
    end
  end

end
