# BSMP Settings — persistent runtime preferences and in-memory fallback.

$imported ||= {}
if not $imported["IDL-BSMP-Settings"]
$imported["IDL-BSMP-Settings"] = "1.0"

if defined?(BSMP)
module BSMP
  # Runtime, user-changeable preferences — as opposed to Protocol and Config, which hold fixed
  # protocol / wire / Steam-enum values and game configuration. A future in-game settings menu flips these
  # live (host lobby visibility, the strict content-hash gate, the roster key, ...);
  # they default to the previous constants so behaviour is unchanged. Access the
  # singleton via BSMP.settings.
  #
  # Backed by ModLoaderNVRAM when that build is present: edits live in an in-memory
  # working copy and #commit flushes the whole section to mod_loader/nvram.dat, so
  # preferences survive restarts. On a build without the store we keep the same
  # working-copy interface in memory only (settings just reset each launch). Either
  # way the live values (handshake gate, lobby type, ...) read the working copy, so
  # a console tweak takes effect immediately; #commit only governs persistence.
  class Settings
    DEFAULTS = {
      :check_game      => true,                       # reject a peer whose game (title) differs
      :check_data_hash => false,                      # strict gameplay-database fingerprint gate
      :lobby_type      => Protocol::LOBBY_ONLY_FRIENDS, # Steam ELobbyType used when hosting
      :max_players     => 10,                         # lobby capacity when hosting
      :roster_key      => ModLoader::Keyboard::TAB,   # key (ModLoader VK) for the roster overlay
      :roster_mode     => :hold,                       # :hold (show while held) or :toggle (press to flip)
      :debug           => false,                      # runtime diagnostic logging (BSMP.log / debug_log)
      :debug_packets   => false,                      # per-packet wire trace firehose (independent of :debug)
      :log_to_file     => false,                      # also write the log to mod_loader/bsmp-log.txt (survives a long session)
      :log_mark_key    => ModLoader::Keyboard::F7,    # hotkey: drop a context-stamped marker into the log ("bug here")
      # Co-op battle heartbeat watchdog: frames (~60/s) a mute guest waits without ANY
      # host battle state before assuming the host left its battle (missed BATTLE_END,
      # e.g. across an F12 reset) and bailing to the map. 0 disables it. Generous by
      # default so a host window-defocus (RGSS pauses unfocused, unless ModLoader keeps
      # the thread running) doesn't wrongly kick the guest.
      :battle_watchdog_frames => Config::BATTLE_STARVE_FRAMES,
      # How long (frames) the host waits for a guest's battle command before auto-acting
      # for it; also the length of the guest's on-screen turn timer (6.4).
      :battle_input_timeout_frames => Config::BATTLE_INPUT_TIMEOUT,
      # The top-corner "BSMP HOST/CLIENT - N online" status plate. Toggle it off, or slide
      # it anywhere with the relative position (% across the free width / down the free
      # height; 100/0 = the default top-right). Lets the player move it off a spot where it
      # would cover on-screen text / descriptions.
      :show_status_plate => true,
      :status_plate_x    => 100,  # 0 = flush left, 100 = flush right
      :status_plate_y    => 0,    # 0 = top,        100 = bottom
      # World snapshot (join / resync) sync mode. Host-authoritative: the host's mode is
      # stamped into the snapshot, so a receiver applies the host's mode regardless of its
      # own. Two mutually-exclusive models, BOTH always honouring Config::PERSONAL_* (never
      # copied, so neither mode can clobber a peer's private state):
      #   :whitelist (default) = share ONLY the SHARED_* allowlist; everything else stays
      #          peer-local. Safe default: a missed flag only desyncs (visible & fixable),
      #          it can't overwrite personal state.
      #   :blacklist = share EVERYTHING except PERSONAL_*. Use when the allowlist has gaps
      #          and progress desyncs; the personal blacklist keeps it non-destructive.
      #          NB: also widens event-ownership (more pages become host-owned) -- see
      #          BSMP::WorldPolicy.shared_variable?. Any unrecognised value is treated as :whitelist.
      :world_sync_mode => :whitelist,
      # Co-op double-battle dedup (cache-by-origin). When a scripted battle is won, every
      # participant caches the result keyed by the triggering event's (map, event_id); a
      # peer whose own (slower) cutscene later reaches the SAME command_301 takes the IfWin
      # branch instead of re-fighting. ON by default; a per-peer kill switch (purely local —
      # disabling it just makes THIS peer re-fight, no desync). The sibling grouping for
      # "different events, same battle" lives in Config::BATTLE_EVENT_GROUPS (game data).
      :battle_dedup => true,
    }

    # Typed accessors over the backing store; setters edit the working copy only
    # (call #commit to persist — a settings menu does this on "Apply").
    DEFAULTS.each_key do |field|
      define_method(field)        { @data[field] }
      define_method("#{field}=")  { |value| @data[field] = value }
    end

    def initialize
      @data = open_backing
      sanitize
    end

    # Repair values an older build may have persisted out of range, so a stale
    # NVRAM section can't carry a bad value forward. Currently: the stray
    # lobby_type 10 that predated the ELobbyType fix (valid range 0..3). Edits the
    # working copy only; the next #commit (e.g. a menu change) flushes the repair.
    def sanitize
      lt = @data[:lobby_type]
      unless lt.is_a?(Integer) and lt >= Protocol::LOBBY_PRIVATE and lt <= Protocol::LOBBY_INVISIBLE
        @data[:lobby_type] = DEFAULTS[:lobby_type]
      end
    end

    # NVRAM section (persisted, defaults fill missing keys) when the store exists,
    # else a same-interface in-memory stand-in so a build without it still runs.
    def open_backing
      if defined?(ModLoader) and ModLoader.respond_to?(:nvram)
        ModLoader.nvram.section(:bsmp, DEFAULTS)
      else
        VolatileSection.new(DEFAULTS)
      end
    end

    # Persist current values (settings-menu "Apply" / after a console tweak). No-op
    # when nothing changed.
    def commit
      @data.commit
      self
    end

    # Drop unsaved edits, restoring the last persisted values (menu "Cancel").
    def reload
      @data.reload
      self
    end

    # Restore defaults in the working copy (commit to persist).
    def reset
      DEFAULTS.each { |k, v| @data[k] = v }
      self
    end

    def to_h
      @data.to_h
    end

    # Apply a subset of keys (e.g. from a menu); unknown keys ignored so an older
    # stored section can't crash a newer build.
    def update(hash)
      hash.each { |k, v| @data[k] = v if DEFAULTS.key?(k) }
      self
    end

    # Minimal in-memory stand-in for ModLoaderNVRAM's Section, used on builds that
    # don't ship the store — same surface we rely on, persistence is a no-op.
    class VolatileSection
      def initialize(defaults); @h = defaults.dup; end
      def [](key);        @h[key];        end
      def []=(key, value); @h[key] = value; end
      def to_h;  @h.dup; end
      def commit; self;  end
      def reload; self;  end
    end
  end

  def self.settings
    @settings ||= Settings.new
  end
end

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-Settings"]
