# BSMP Map UI — map status and roster hooks, after Players and Mobs.

$imported ||= {}
if not $imported["IDL-BSMP-MapUI"]
$imported["IDL-BSMP-MapUI"] = "1.0"

if defined?(BSMP)

class Spriteset_Map
  alias bsmp_map_ui_update update
  alias bsmp_orig_dispose dispose

  def update
    bsmp_map_ui_update
    update_bsmp_status
  end

  def dispose
    dispose_bsmp_windows
    bsmp_orig_dispose
  end

  # Show the status panel while networking runs; create it lazily (so toggling the
  # server on/off mid-map works) and drop everything the moment networking stops.
  def update_bsmp_status
    if bsmp_network_running?
      # The plate is opt-out (BSMP.settings.show_status_plate); toggling it off mid-session
      # disposes it live, on recreates it. The roster overlay is independent of the toggle.
      if BSMP.settings.show_status_plate
        @bsmp_status_window ||= BSMP::Status_Window.new
        @bsmp_status_window.update
      elsif @bsmp_status_window
        @bsmp_status_window.dispose
        @bsmp_status_window = nil
      end
      update_bsmp_roster
    else
      dispose_bsmp_windows
    end
  end

  # Full roster overlay. :hold = scoreboard-style while the roster key is held;
  # :toggle = press the key once to show, again to hide (state on BSMP so it
  # survives map transfers).
  def update_bsmp_roster
    key = BSMP.settings.roster_key
    if BSMP.settings.roster_mode == :toggle
      if ModLoader.respond_to?(:input_trigger?) and ModLoader.input_trigger?(key)
        BSMP.roster_shown = !BSMP.roster_shown?
      end
      show = BSMP.roster_shown?
    else
      show = ModLoader.respond_to?(:input_press?) && ModLoader.input_press?(key)
    end

    if show
      @bsmp_roster_window ||= BSMP::Roster_Window.new
      @bsmp_roster_window.update
    elsif @bsmp_roster_window
      @bsmp_roster_window.dispose
      @bsmp_roster_window = nil
    end
  end

  def dispose_bsmp_windows
    if @bsmp_status_window
      @bsmp_status_window.dispose
      @bsmp_status_window = nil
    end
    if @bsmp_roster_window
      @bsmp_roster_window.dispose
      @bsmp_roster_window = nil
    end
    BSMP.roster_shown = false   # drop toggle state so the next session starts hidden
  end

end

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-MapUI"]
