# BSMP WorldPolicy — shared/personal state and event policy.

$imported ||= {}
if not $imported["IDL-BSMP-WorldPolicy"]
$imported["IDL-BSMP-WorldPolicy"] = "1.0"

if defined?(BSMP)

module BSMP
  module WorldPolicy
    # A common event whose body runs "local-only": its item/gold gains must not be
    # instanced to other peers (Souls Estus refill on bonfire rest / death). True for
    # both the personal and shared/mirrored sets. See [[bsmp Loot]] (1246).
    def self.local_ce?(id)
      Config::PERSONAL_COMMON_EVENT_IDS.include?(id) or
        Config::SHARED_COMMON_EVENT_IDS.include?(id)
    end

    # A common event mirrored to every peer on a co-op battle loss (death). A subset of
    # local_ce? — mirrored CEs also run loot-local on each peer. Drives MIRROR_CE.
    def self.shared_ce?(id)
      Config::SHARED_COMMON_EVENT_IDS.include?(id)
    end

    # Switch-broadcast filter mode for a running MAP event's ControlSwitches (command_121),
    # or nil if unfiltered. See Config::PERSONAL_MAP_EVENTS. event_id 0 (a common event /
    # no map event) is never matched, so CE-driven writes (e.g. NG+ CE18) are unaffected.
    def self.personal_map_event_mode(map_id, event_id)
      return nil if event_id.nil? or event_id == 0
      list = Config::PERSONAL_MAP_EVENTS[map_id]
      return nil unless list
      pair = list.assoc(event_id)
      pair && pair[1]
    end

    # --- shared world-state classification (live sync) ------------------------
    # Which switches/variables are part of the shared world (vs peer-local), and
    # whether an event page is host-owned world progression. Snapshot and live sync
    # use these same Config shared-id sets.

    # Per-peer PERSONAL state — never copied by the snapshot, in EITHER mode (the safety
    # blacklist). See Config::PERSONAL_*.
    def self.personal_switch?(id)
      Config::PERSONAL_SWITCH_IDS.include?(id) or
        Config::PERSONAL_SWITCH_RANGES.any? { |r| r.include?(id) }
    end

    def self.personal_variable?(id)
      Config::PERSONAL_VARIABLE_IDS.include?(id) or
        Config::PERSONAL_VARIABLE_RANGES.any? { |r| r.include?(id) }
    end

    # Effective sync model. Host-authoritative: a guest adopts the mode stamped into the
    # last applied snapshot (set in load); the host (never loads one) uses its own setting.
    # Any unrecognised setting value falls back to :whitelist.
    def self.own_sync_mode
      (BSMP.settings.world_sync_mode rescue :whitelist) == :blacklist ? :blacklist : :whitelist
    end

    def self.sync_mode
      @applied_mode || own_sync_mode
    end

    # "Shared progression" predicate, used for event-page ownership (world_owned_condition?).
    #   :whitelist -> only the explicit SHARED_* allowlist.
    #   :blacklist -> everything that isn't PERSONAL_*.
    def self.shared_switch?(id)
      if sync_mode == :blacklist
        not personal_switch?(id)
      else
        Config::SHARED_SWITCH_IDS.include?(id) or
          Config::SHARED_SWITCH_RANGES.any? { |r| r.include?(id) }
      end
    end

    def self.shared_variable?(id)
      if sync_mode == :blacklist
        not personal_variable?(id)
      else
        Config::SHARED_VARIABLE_IDS.include?(id) or
          Config::SHARED_VARIABLE_RANGES.any? { |r| r.include?(id) }
      end
    end

    # The concrete shared id sets (IDS + expanded RANGES), clamped to the live table size,
    # unique + sorted — the FILTERED snapshot dump/load walks exactly these. Built per call
    # (only at join/resync, so cheap) so a Config edit is picked up with no caching.
    def self.shared_switch_id_list
      ids = Config::SHARED_SWITCH_IDS.dup
      Config::SHARED_SWITCH_RANGES.each { |r| ids.concat(r.to_a) }
      n = switch_count
      ids.select { |i| i >= 1 and i <= n and not personal_switch?(i) }.uniq.sort
    end

    def self.shared_variable_id_list
      ids = Config::SHARED_VARIABLE_IDS.dup
      Config::SHARED_VARIABLE_RANGES.each { |r| ids.concat(r.to_a) }
      n = variable_count
      ids.select { |i| i >= 1 and i <= n and not personal_variable?(i) }.uniq.sort
    end

    # An event page is "host-owned world progression" (a guest must not run its
    # autorun/parallel) when its activating condition hinges on a synced flag: any
    # self-switch (all shared), or a shared switch/variable. Takes a page condition
    # (RPG::Event::Page::Condition) so it's pure and unit-testable.
    def self.world_owned_condition?(c)
      return true if c.self_switch_valid
      return true if c.switch1_valid and shared_switch?(c.switch1_id)
      return true if c.switch2_valid and shared_switch?(c.switch2_id)
      return true if c.variable_valid and shared_variable?(c.variable_id)
      false
    end

    # A story cutscene that EVERY peer should watch despite being gated on a synced
    # flag (Config::SHARED_CUTSCENE_EVENTS). Drives two exceptions: guests run its
    # autorun (1245) and its self-switch latch stays per-peer / unsynced (1209).
    def self.shared_cutscene_event?(map_id, event_id)
      list = Config::SHARED_CUTSCENE_EVENTS[map_id]
      list ? list.include?(event_id) : false
    end

    class << self
      attr_writer :applied_mode
    end

    def self.switch_count
      $data_system.switches.size - 1 # index 0 is unused
    end

    def self.variable_count
      $data_system.variables.size - 1 # index 0 is unused
    end

  end
end

BSMP::Session.on(:disconnected) { |reason| BSMP::WorldPolicy.applied_mode = nil }
end # if defined?(BSMP)
end # not $imported["IDL-BSMP-WorldPolicy"]
