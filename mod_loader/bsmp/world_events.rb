#==============================================================================
# BSMP World Events — guest-side suppression of host-owned world cutscenes.
#
# Only the current map owner runs shared autorun/parallel pages normally.
# Other peers suppress them; AutorunMirror replays announced autorun runs and pins
# the announced page while replicated flags advance local event state.
# Explicit shared cutscenes remain peer-local, including their self-switch latch.
# WorldPolicy classifies pages; MapAuthority selects the owner; WorldSync carries facts.
#==============================================================================

class Game_Event < Game_Character

  # Host-owned world progression if ANY of the event's pages is gated on a synced
  # flag — not just the active one. The common run-once cutscene has an
  # unconditional autorun page 1 (which sets self-switch A) and a page 2 gated on
  # self-switch A; we must catch it via page 2, or the guest would re-play page 1.
  # The page set is immutable, so memoize per event (recomputed on map reload).
  def bsmp_world_owned_event?
    return @bsmp_world_owned unless @bsmp_world_owned.nil?
    @bsmp_world_owned = !@event.nil? && @event.pages.any? { |pg| BSMP::WorldPolicy.world_owned_condition?(pg.condition) }
  end

  def bsmp_profiled_story_event?
    BSMP::Config::STORY_INTERPRETER_PAGES.any? { |row| row[0, 2] == [$game_map.map_id, @id] }
  end

  # A non-owner skips running the map-owner's autorun/parallel pages. The map
  # owner (host or guest who was granted the map) keeps them running — that's how a
  # guest-owner's BS2 mob respawn page (parallel, gated on a synced self-switch)
  # ticks down its 600-frame timer and reapplies the world fact when it elapses,
  # instead of getting stuck "dead forever" until the host drops by.
  def bsmp_suppress_world_event?
    return false unless BSMP::Runtime.network_running?
    return false if BSMP::MapAuthority.map_owner_here?  # map owner runs its world events
    return false if @trigger != 3 and @trigger != 4 # != autorun && != parallel
    # A gated autorun gathers locally before any shared scene starts. Other pages
    # of this event still use normal ownership and mirroring.
    return false if @trigger == 3 && BSMP::GateProfiles.autorun?(
      $game_map.map_id, @id, BSMP::GateProfiles.page_index(self))
    return false if bsmp_shared_cutscene_event?  # story scene every peer watches
    bsmp_world_owned_event? || (@trigger == 3 && bsmp_profiled_story_event?)
  end

  # Listed in Config::SHARED_CUTSCENE_EVENTS: an idempotent story cutscene the guest
  # should run locally too (not leave to the owner). @id is the event id on the map.
  def bsmp_shared_cutscene_event?
    $game_map && BSMP::WorldPolicy.shared_cutscene_event?($game_map.map_id, @id)
  end

  # Autorun (trigger 3): don't let it start, so the map interpreter never picks it
  # up (@starting stays false).
  alias bsmp_orig_check_event_trigger_auto check_event_trigger_auto
  def check_event_trigger_auto
    return if bsmp_suppress_world_event?
    bsmp_orig_check_event_trigger_auto
  end

  # Parallel (trigger 4): drop the interpreter for a host-owned page so update's
  # `return unless @interpreter` skips running the cutscene. Re-decided on every
  # refresh (setup_page_settings re-runs when the page changes).
  alias bsmp_orig_setup_page_settings setup_page_settings
  def setup_page_settings
    bsmp_orig_setup_page_settings
    @interpreter = nil if bsmp_suppress_world_event?
  end

end

class Game_Map
  alias bsmp_world_setup_starting_map_event setup_starting_map_event
  def setup_starting_map_event
    # An autorun can have latched @starting during map construction, before the
    # ownership reply arrived. Recheck at consumption, not only at event update.
    @events.each_value { |event| event.clear_starting_flag if event.bsmp_suppress_world_event? }
    bsmp_world_setup_starting_map_event
  end
end
