# BSMP Battle Recovery — suppress premature Game Over while shared recovery arrives.

$imported ||= {}
if not $imported["IDL-BSMP-BattleRecovery"]
$imported["IDL-BSMP-BattleRecovery"] = "1.0"

if defined?(BSMP)

module BSMP
  module BattleRecovery
    # Applies off the battle screen too, while authoritative recovery is pending.
    def self.suppress_gameover?
      bsmp_network_running? and not MapAuthority.map_owner_here?
    end
  end
end

#==============================================================================
# ▼ Scene_Base / SceneManager — co-op suppression of the stock game-over
#------------------------------------------------------------------------------
# A non-owner (a peer whose current map is owned by someone else) ignores the
# default all_dead? -> Scene_Gameover trigger, regardless of which code path
# raises it. BS2 reaches Scene_Gameover from several places: Scene_Base's
# per-frame check_gameover, Game_Interpreter#command_311 (Change HP) when the
# change drops the party to 0, and command_353 (explicit Game Over event). All
# of them funnel through SceneManager.goto(Scene_Gameover), so a single guard
# there covers every path.
#
# Why: after a lost co-op battle, the owner's authoritative revive / respawn
# (death common event) lands a few frames late on non-owners via
# BATTLE_PARTY_SYNC. Without the guard, a transient all_dead? on a non-owner
# trips the stock game-over first — symptom: "walks around fine on solo maps,
# dies the moment they step onto a map with another player" (that's the
# moment they become non-owner and party_sync catches up). The map owner keeps
# the stock check — it owns the post-battle interpreter and the loss.
#==============================================================================
class Scene_Base
  alias bsmp_world_check_gameover check_gameover
  def check_gameover
    return if BSMP::BattleRecovery.suppress_gameover?
    bsmp_world_check_gameover
  end
end

module SceneManager
  class << self
    alias bsmp_world_goto goto
    def goto(scene_class)
      # Suppress every transition into Scene_Gameover for a co-op non-owner. The
      # owner's defeat path (death common event / process_defeat on the owner's
      # BattleManager) is the authoritative outcome; a non-owner's local all_dead?
      # is a sync echo and must not strand it in the stock game-over screen.
      if scene_class == Scene_Gameover and BSMP::BattleRecovery.suppress_gameover?
        return
      end
      bsmp_world_goto(scene_class)
    end
  end
end


end # if defined?(BSMP)
end # not $imported["IDL-BSMP-BattleRecovery"]
