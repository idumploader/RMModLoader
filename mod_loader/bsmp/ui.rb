#==============================================================================
# BSMP UI — on-screen widgets. Window (top-right backdrop base),
# Timed_Window (auto-fading) and Progress_Window (caption + progress bar, used
# by the save-transfer UI). See 1200 - BSMP Bootstrap.rb.
#==============================================================================

module BSMP

  # Roster visibility for :toggle mode — kept at module level (not on the
  # per-map spriteset) so a press-to-show survives map transfers. Hold mode
  # ignores it; reset when networking stops (dispose_bsmp_windows).
  def self.roster_shown?;        @roster_shown ||= false; end
  def self.roster_shown=(value); @roster_shown = value;   end

  class Window < Window_Base
    Z          = 188
    MARGIN_X   = 16
    BACK_COLOR = Color.new(0, 42, 102, 160)

    def initialize
      super(Graphics.width - window_width - MARGIN_X, 0, window_width, window_height)
      self.z = Z
      self.opacity = 0
      self.back_opacity = 0

      self.contents.fill_rect(0, 0, window_width, window_height, BACK_COLOR)
    end

    def window_height
      return line_height * 2
    end

    def window_width
      return Graphics.width / 2
    end

    def update

    end
  end

  class Timed_Window < Window

    TIME_FRAMES = 180
    OPACITY     = 32

    def initialize
      super
      @frame_count = 0
    end

    def update
      super
      @frame_count += 1
      if @frame_count >= TIME_FRAMES
        self.contents_opacity -= OPACITY
        dispose if self.contents_opacity == 0
      end
    end

    def refresh(caption, text = "")

    end
  end

  class Progress_Window < Window

    PROGRESS_HEIGHT = 5
    NOPROGRESS_COLOR = Color.new(200, 200, 200, 255)
    PROGRESS_COLOR = Color.new(136, 8, 8, 255)

    attr_reader :progress
    attr_reader :text

    def initialize
      super
      self.progress = 0.0
      @window_changed = false
    end

    def update
      super
      if @window_changed
        update_window_size
        update_progress
        @window_changed = false
      end
    end

    def window_height
      return line_height * 3 + 5 if @text
      return line_height * 2
    end

    def text=(text)
      @text = text
      @window_changed = true
    end

    def progress=(progress)
      @progress = progress
      @window_changed = true
    end

    def update_progress
      self.contents.fill_rect(0, 0, window_width, window_height, BACK_COLOR)

      off_y = line_height / 2
      if @text
        draw_text(MARGIN_X, off_y, self.contents.width - MARGIN_X * 2, line_height, @text)
        off_y += line_height + 5
      end
      @progress = [1.0, @progress].min
      self.contents.fill_rect(MARGIN_X, off_y, self.contents.width - MARGIN_X * 2, PROGRESS_HEIGHT, NOPROGRESS_COLOR)
      self.contents.fill_rect(MARGIN_X, off_y, self.contents.width * @progress - MARGIN_X * 2, PROGRESS_HEIGHT, PROGRESS_COLOR)
    end

    def update_window_size
      old_height = self.height
      self.height = window_height
      create_contents if old_height != self.height
    end

  end

  # Compact, always-on top-right plate: just role (HOST / CLIENT) and how many
  # players are online. Driven by the Spriteset_Map lifecycle (created lazily while
  # networking runs, disposed on map change / scene exit), so it follows map
  # transfers for free. Re-renders only when role/count changes, not every frame.
  # The full roster (nicknames) lives in the separate Roster_Window, not here, so
  # this plate stays small.
  class Status_Window < Window

    HOST_COLOR   = Color.new(120, 220, 140, 255)
    CLIENT_COLOR = Color.new(140, 190, 255, 255)

    def initialize
      @signature = nil
      super
      refresh
      reposition
    end

    def window_width
      return 260
    end

    # Place the plate per the player's relative position settings (% across the free
    # width / down the free height). Re-applied every frame so a live slider tweak moves
    # it immediately; both are cheap assignments. Defaults (100/0) keep the top-right spot.
    def reposition
      px = (BSMP.settings.status_plate_x.to_i rescue 100)
      py = (BSMP.settings.status_plate_y.to_i rescue 0)
      self.x = ((Graphics.width  - width)  * px / 100.0).round
      self.y = ((Graphics.height - height) * py / 100.0).round
    end

    # This game runs a larger-than-default font, so the engine's line_height (24)
    # is too short and clips. Size the single row to the actual font instead.
    def row_height
      size = Font.default_size
      [line_height, size + 8].max
    end

    # One line, symmetric padding (top+bottom standard_padding), so the text sits
    # centered with no lopsided gap.
    def window_height
      row_height + standard_padding * 2
    end

    def host?
      BSMP::Runtime.server and BSMP::Runtime.server.running?
    end

    def online_count
      (BSMP::Runtime.players ? BSMP::Runtime.players.bsmp_players.size : 0) + 1
    end

    def signature
      [host?, online_count]
    end

    def update
      reposition
      sig = signature
      return if sig == @signature
      @signature = sig
      refresh
    end

    def refresh
      self.contents.fill_rect(0, 0, contents.width, contents.height, BACK_COLOR)
      self.contents.font.color = host? ? HOST_COLOR : CLIENT_COLOR
      role   = BSMP.t(host? ? "bsmp.role_host" : "bsmp.role_client")
      header = BSMP.t("bsmp.status_header") % [role, online_count]
      # Full contents height as the rect → vertically centered, symmetric.
      draw_text(MARGIN_X, 0, contents.width - MARGIN_X * 2, contents.height, header)
    end

  end

  # Full player roster overlay, centered, shown while BSMP.settings.roster_key is held
  # (scoreboard-style). Lists everyone — you first, then the remote players — with
  # the host marked. Created/disposed on demand by the Spriteset_Map hook and
  # resized to the current player count.
  class Roster_Window < Window

    HEAD_COLOR = Color.new(255, 230, 150, 255)
    HOST_COLOR = Color.new(120, 220, 140, 255)
    TEXT_COLOR = Color.new(255, 255, 255, 255)
    LOC_COLOR  = Color.new(180, 180, 180, 255)

    def initialize
      @signature = nil
      super
      recenter
      refresh
    end

    def window_width
      # Scale with the screen so the name and the (often long) location each get
      # their own column without overlapping.
      [[Graphics.width * 7 / 10, 520].max, Graphics.width - 32].min
    end

    def row_height
      size = Font.default_size
      [line_height, size + 8].max
    end

    def window_height
      row_height * (1 + entries.size) + standard_padding * 2
    end

    # [name, location, ping, is_host, is_self] for everyone, local player first.
    def entries
      list = [[self_name, self_location, self_ping, host?, true]]
      remotes.each { |pl| list << [remote_name(pl), remote_location(pl), pl.ping, host_remote?(pl), false] }
      list
    end

    # Ping-to-host: the host is the anchor (none); a guest reports its own.
    def self_ping
      host? ? -1 : (BSMP::Runtime.my_ping || -1)
    end

    def ping_text(ms)
      (ms && ms > 0) ? "#{ms}ms" : "-"
    end

    def remotes
      BSMP::Runtime.players ? BSMP::Runtime.players.bsmp_players.values : []
    end

    def host?
      BSMP::Runtime.server and BSMP::Runtime.server.running?
    end

    def self_name
      member = $game_party && $game_party.battle_members[0]
      member ? member.name : BSMP.t("bsmp.name_self")
    end

    def remote_name(pl)
      n = pl.nickname.to_s
      n.empty? ? BSMP.t("bsmp.name_player") : n
    end

    def self_location
      name = BSMP.current_location_name
      name.empty? ? BSMP.t("bsmp.location_unknown") : name
    end

    # The name the peer broadcast; fall back to a local lookup by map id.
    def remote_location(pl)
      loc = pl.location_name.to_s
      loc.empty? ? BSMP.location_name(pl.map_id) : loc
    end

    # On a client, the remote whose id is the lobby owner is the host.
    def host_remote?(pl)
      BSMP::Runtime.client && BSMP::Runtime.client.connected? && pl.player_id == BSMP::Runtime.client.server_user_id
    end

    def signature
      entries
    end

    def update
      sig = signature
      return if sig == @signature
      @signature = sig
      resize
      recenter
      refresh
    end

    def resize
      old_height = self.height
      self.height = window_height
      create_contents if old_height != self.height
    end

    def recenter
      self.x = (Graphics.width - width) / 2
      self.y = (Graphics.height - height) / 2
    end

    GAP    = 16 # space between columns
    PING_W = 96 # reserved far-right column so a long location can't eat the ping

    def refresh
      self.contents.fill_rect(0, 0, contents.width, contents.height, BACK_COLOR)
      list = entries
      w = contents.width - MARGIN_X * 2

      # Three non-overlapping columns: name (left), location (middle, clipped to its
      # own width), ping (fixed, far right). Keeps a long location off the ping.
      name_w = w * 2 / 5
      loc_x  = MARGIN_X + name_w + GAP
      loc_w  = w - name_w - GAP * 2 - PING_W
      ping_x = MARGIN_X + w - PING_W

      self.contents.font.color = HEAD_COLOR
      draw_text(MARGIN_X, 0, w, row_height, BSMP.t("bsmp.roster_title") % list.size)

      y = row_height
      list.each do |name, loc, ping, is_host, is_self|
        label = name.dup
        label << BSMP.t("bsmp.roster_host_tag") if is_host
        label << BSMP.t("bsmp.roster_you_tag") if is_self
        self.contents.font.color = is_host ? HOST_COLOR : TEXT_COLOR
        draw_text(MARGIN_X, y, name_w, row_height, label)
        self.contents.font.color = LOC_COLOR
        draw_text(loc_x, y, loc_w, row_height, loc, 0)
        draw_text(ping_x, y, PING_W, row_height, ping_text(ping), 2)
        y += row_height
      end
    end

  end

  # Centered "syncing world" overlay, shown while the client is pulling/applying
  # the host's world: the WORLD_REQUEST round-trip on a save-load, and the (brief
  # but blocking) WorldSnapshot.load apply on a lobby join. Static — no per-frame redraw.
  class Sync_Window < Window
    TEXT_COLOR = Color.new(255, 255, 255, 255)

    def initialize
      super
      recenter
      refresh
    end

    def window_width
      [[Graphics.width / 2, 360].max, Graphics.width - 32].min
    end

    def row_height
      size = Font.default_size
      [line_height, size + 8].max
    end

    def window_height
      row_height + standard_padding * 2
    end

    def recenter
      self.x = (Graphics.width - width) / 2
      self.y = (Graphics.height - height) / 2
    end

    def refresh
      self.contents.fill_rect(0, 0, contents.width, contents.height, BACK_COLOR)
      self.contents.font.color = TEXT_COLOR
      draw_text(0, 0, contents.width, contents.height, BSMP.t("bsmp.sync_caption"), 1)
    end

    def update
    end
  end

  # Lifecycle for the sync overlay. Kept as module state (not a scene ivar) so it
  # survives the Scene_Load -> Scene_Map handoff during a save-load. Driven from
  # Scene_Base#update so it shows on any scene.
  # Small non-interactive overlay, independent of scene windows and ModMenu input.
  # The cable is drawn entirely with Bitmap rectangles; no external asset needed.
  class Connection_Window < Window
    ROW_HEIGHT = 32
    def initialize(rows)
      @rows = rows
      super()
      self.z = 1000
      self.x = 12
      self.y = 12
      contents.font.size = 18
      refresh
    end

    def window_width; [240, Graphics.width - 24].min; end
    def window_height; @rows.size * ROW_HEIGHT + standard_padding * 2; end

    def refresh
      contents.clear
      contents.fill_rect(0, 0, contents.width, contents.height, BACK_COLOR)
      @rows.each_with_index do |row, index|
        name, level = row
        y = index * ROW_HEIGHT
        color = level == :lost ? Color.new(255, 88, 78, 255) : Color.new(255, 205, 70, 255)
        draw_cable(8, y + 4, color)
        contents.font.color = Color.new(255, 255, 255, 255)
        draw_text(48, y, contents.width - 56, ROW_HEIGHT, name)
      end
    end

    def draw_cable(x, y, color)
      # 28 x 24 pixels: cable tails, opposing plugs and a broken-contact spark.
      [[0, 10, 6, 4], [4, 6, 7, 12], [11, 8, 3, 2], [11, 14, 3, 2],
       [22, 10, 6, 4], [18, 6, 6, 12], [15, 8, 3, 2], [15, 14, 3, 2],
       [13, 0, 2, 4], [16, 3, 2, 3], [12, 20, 2, 4], [16, 18, 2, 3]].each do |rect|
        dx, dy, width, height = rect
        contents.fill_rect(x + dx, y + dy, width, height, color)
      end
    end
  end

  class Chat_Window < Window
    def initialize(expanded)
      @expanded = expanded
      super()
      self.x = 12
      self.y = Graphics.height - height - 12
      self.z = 990
      contents.font.size = 18
      @signature = nil
      refresh
    end

    def window_width; [520, Graphics.width - 24].min; end
    def window_height
      @expanded ? [300, Graphics.height - 72].min : line_height * 3 + standard_padding * 2
    end

    # Draw plain text, never engine escape codes (a chat message is not a script).
    def wrap(text)
      lines, line = [], ''
      text.each_char do |char|
        if !line.empty? && text_size(line + char).width > contents.width - 12
          lines << line
          line = ''
        end
        line += char
      end
      lines << line
      lines
    end

    def refresh
      signature = [Chat.history.hash, Chat.draft.dup, Chat.scroll]
      return if signature == @signature
      @signature = signature
      contents.clear
      contents.fill_rect(0, 0, contents.width, contents.height, BACK_COLOR)
      contents.font.color = Color.new(255, 255, 255, 255)
      history = Chat.history.first([Chat.history.size - Chat.scroll, 0].max)
      lines = history.last(20).map { |name, text| wrap("#{name}: #{text}") }.flatten
      reserve = @expanded ? 3 : 0
      count = [contents.height / line_height - reserve, 1].max
      y = 0
      if @expanded
        draw_text(6, y, contents.width - 12, line_height, BSMP.t('bsmp.chat_title'))
        y += line_height
      end
      lines.last(count).each do |line|
        draw_text(6, y, contents.width - 12, line_height, line)
        y += line_height
      end
      return unless @expanded
      draft = Chat.draft.dup
      draft = draft[1..-1] while !draft.empty? && text_size('> ' + draft + '|').width > contents.width - 12
      draw_text(6, contents.height - line_height * 2, contents.width - 12, line_height, '> ' + draft + '|')
      contents.font.color = Color.new(180, 195, 215, 255)
      draw_text(6, contents.height - line_height, contents.width - 12, line_height, BSMP.t('bsmp.chat_hint'))
    end
  end

  module UI
    def self.clear_chat
      @chat_window.dispose if @chat_window
      @chat_window = @chat_expanded = nil
    end

    def self.update_chat
      unless Chat.visible?
        clear_chat
        return
      end
      expanded = Chat.active?
      if !@chat_window || @chat_expanded != expanded
        clear_chat
        @chat_window = Chat_Window.new(expanded)
        @chat_expanded = expanded
      end
      @chat_window.refresh
    end

    def self.clear_connection_indicator
      @connection_window.dispose if @connection_window
      @connection_window = @connection_rows = nil
    end

    def self.update_connection_indicator
      rows = Heartbeat.warnings
      if rows.empty?
        clear_connection_indicator
        return
      end
      # Keep the overlay within the viewport even with a large lobby.
      limit = [(Graphics.height - 48) / Connection_Window::ROW_HEIGHT, 1].max
      if rows.size > limit
        hidden = rows.size - limit + 1
        level = rows.any? { |row| row[1] == :lost } ? :lost : :warning
        rows = rows.first(limit - 1) + [[BSMP.t('bsmp.connection_more') % hidden, level]]
      end
      if rows != @connection_rows
        clear_connection_indicator
        @connection_window = Connection_Window.new(rows)
        @connection_rows = rows
      end
      @connection_window.visible = (Heartbeat.now * 2).to_i.even?
    end

    # Translate the known handshake verdicts without changing their wire format.
    # Unknown host messages remain readable as plain text in the native dialog.
    def self.session_notice_text(reason, detail)
      keys = {
        :kicked => 'kicked', :host_left => 'host_left',
        :join_failed => 'join_failed', :create_failed => 'create_failed',
        :handshake_timeout => 'timeout'
      }
      return BSMP.t("bsmp.notice_#{keys[reason]}") if keys[reason]
      return nil unless reason == :rejected
      detail = detail.to_s
      return BSMP.t('bsmp.notice_kicked') if detail == 'kicked'
      if detail =~ /\Aprotocol major (\d+) != (\d+)\z/
        host_major = $2
        version = "#{Protocol::MAJOR_VERSION}.#{Protocol::MINOR_VERSION}"
        return BSMP.t('bsmp.notice_version') + "\n\n" +
          (BSMP.t('bsmp.notice_major') % [version, host_major])
      end
      if detail.start_with?('minor ')
        version = "#{Protocol::MAJOR_VERSION}.#{Protocol::MINOR_VERSION}"
        return BSMP.t('bsmp.notice_version') + "\n\n" +
          (BSMP.t('bsmp.notice_minor') % version)
      end
      return BSMP.t('bsmp.notice_game') if detail.start_with?('different game ')
      return BSMP.t('bsmp.notice_content') if detail.start_with?('content/mod mismatch')
      text = BSMP.t('bsmp.notice_rejected')
      detail = detail.gsub(/[[:cntrl:]]/, ' ')[0, 240].strip
      text += "\n\n" + (BSMP.t('bsmp.notice_reason') % detail) unless detail.empty?
      text
    end

    def self.queue_session_notice(reason, detail)
      text = session_notice_text(reason, detail)
      return unless text
      generation = Session.generation
      # No modal UI inside Steam callbacks. All deferred scene cleanup finishes
      # before Runtime presents the notice; a new connection invalidates old notices.
      Session.defer { @session_notice = [generation, text] }
    end

    def self.update_session_notice
      notice, @session_notice = @session_notice, nil
      return unless notice && notice[0] == Session.generation && Session.state == :disconnected
      msgbox(notice[1])
    end

    def self.update_sync_overlay
      if Session.syncing?
        @sync_window ||= Sync_Window.new
        @sync_window.update
      elsif @sync_window
        @sync_window.dispose
        @sync_window = nil
      end
    end
  end

end # module BSMP

BSMP::Session.on(:sync_frame) { BSMP::UI.update_sync_overlay }
BSMP::Session.on(:disconnected) do |reason|
  BSMP::Session.defer { BSMP::UI.update_sync_overlay }
  BSMP::UI.queue_session_notice(reason, BSMP::Session.detail)
end

BSMP::Session.on(:disconnected) { |reason| BSMP::UI.clear_connection_indicator }
