#==============================================================================
# BSMP UI — feature windows and overlay lifecycle. Shared skin and layout live
# in window.rb; feature code owns content and decides when each window is visible.
#==============================================================================

module BSMP

  # Roster visibility for :toggle mode — kept at module level (not on the
  # per-map spriteset) so a press-to-show survives map transfers. Hold mode
  # ignores it; reset when networking stops (dispose_bsmp_windows).
  def self.roster_shown?;        @roster_shown ||= false; end
  def self.roster_shown=(value); @roster_shown = value;   end

  class Progress_Window < Window

    PROGRESS_HEIGHT = 5

    attr_reader :progress
    attr_reader :text

    def initialize
      @progress = 0.0
      super
      update_progress
      @window_changed = false
    end

    def window_style; :overlay; end

    def update
      super
      phase = @waiting && @text ? waiting_phase : nil
      if @window_changed || phase != @waiting_phase
        @waiting_phase = phase
        resize_to(width, window_height)
        update_progress
        @window_changed = false
      end
    end

    def window_height
      fitting_height(1) + (@text ? WindowTheme::GAP + PROGRESS_HEIGHT : 0)
    end

    def text=(text)
      return if @text == text
      @text = text
      @window_changed = true
    end

    def waiting=(waiting)
      return if @waiting == waiting
      @waiting = waiting
      @window_changed = true
    end

    def progress=(progress)
      progress = [[progress.to_f, 0.0].max, 1.0].min
      return if @progress == progress
      @progress = progress
      @window_changed = true
    end

    def update_progress
      contents.clear
      off_y = (contents.height - PROGRESS_HEIGHT) / 2
      if @text
        if @waiting
          draw_waiting_text(0, 0, contents.width, line_height, @text, @waiting_phase)
        else
          draw_text(0, 0, contents.width, line_height, @text)
        end
        off_y = line_height + WindowTheme::GAP
      end
      contents.fill_rect(0, off_y, contents.width, PROGRESS_HEIGHT, WindowTheme::GAUGE_BACK)
      filled = (contents.width * @progress).round
      contents.fill_rect(0, off_y, filled, PROGRESS_HEIGHT, WindowTheme::ACCENT) if filled > 0
    end

  end

  # Compact, always-on top-right plate: just role (HOST / CLIENT) and how many
  # players are online. Driven by the Spriteset_Map lifecycle (created lazily while
  # networking runs, disposed on map change / scene exit), so it follows map
  # transfers for free. Re-renders only when role/count changes, not every frame.
  # The full roster (nicknames) lives in the separate Roster_Window, not here, so
  # this plate stays small.
  class Status_Window < Window

    def initialize
      @signature = nil
      super
      refresh
      reposition
    end

    def window_width
      return 260
    end

    def window_style; :overlay; end

    # Place the plate per the player's relative position settings (% across the free
    # width / down the free height). Re-applied every frame so a live slider tweak moves
    # it immediately; both are cheap assignments. Defaults (100/0) keep the top-right spot.
    def reposition
      px = (BSMP.settings.status_plate_x.to_i rescue 100)
      py = (BSMP.settings.status_plate_y.to_i rescue 0)
      self.x = ((Graphics.width  - width)  * px / 100.0).round
      self.y = ((Graphics.height - height) * py / 100.0).round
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
      super
      reposition
      sig = signature
      return if sig == @signature
      @signature = sig
      refresh
    end

    def refresh
      contents.clear
      change_color(host? ? WindowTheme::SUCCESS : WindowTheme::ACCENT)
      role   = BSMP.t(host? ? "bsmp.role_host" : "bsmp.role_client")
      header = BSMP.t("bsmp.status_header") % [role, online_count]
      # Full contents height as the rect → vertically centered, symmetric.
      draw_text(0, 0, contents.width, contents.height, header, 1)
    end

  end

  # Full player roster overlay, centered, shown while BSMP.settings.roster_key is held
  # (scoreboard-style). Lists everyone — you first, then the remote players — with
  # the host marked. Created/disposed on demand by the Spriteset_Map hook and
  # resized to the current player count.
  class Roster_Window < Window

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

    def window_height
      fitting_height(1 + entries.size)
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
      super
      sig = signature
      return if sig == @signature
      @signature = sig
      resize_to(width, window_height)
      recenter
      refresh
    end

    GAP    = 16 # space between columns
    PING_W = 96 # reserved far-right column so a long location can't eat the ping

    def refresh
      contents.clear
      list = entries
      w = contents.width

      # Three non-overlapping columns: name (left), location (middle, clipped to its
      # own width), ping (fixed, far right). Keeps a long location off the ping.
      name_w = w * 2 / 5
      loc_x  = name_w + GAP
      loc_w  = w - name_w - GAP * 2 - PING_W
      ping_x = w - PING_W

      change_color(WindowTheme::ACCENT)
      draw_text(0, 0, w, line_height, BSMP.t("bsmp.roster_title") % list.size)

      y = line_height
      list.each do |name, loc, ping, is_host, is_self|
        label = name.dup
        label << BSMP.t("bsmp.roster_host_tag") if is_host
        label << BSMP.t("bsmp.roster_you_tag") if is_self
        change_color(is_host ? WindowTheme::SUCCESS : normal_color)
        draw_text(0, y, name_w, line_height, label)
        change_color(WindowTheme::MUTED)
        draw_text(loc_x, y, loc_w, line_height, loc, 0)
        draw_text(ping_x, y, PING_W, line_height, ping_text(ping), 2)
        y += line_height
      end
    end

  end

  # One centered overlay from joining the lobby through applying its world.
  class Sync_Window < CaptionWindow
    def initialize(caption = BSMP.t("bsmp.sync_caption"))
      super(caption, true)
      self.z = 10000 # Visible above ModMenu while joining from its lobby list.
      recenter
    end
  end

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
      refresh
    end

    def window_width; [240, Graphics.width - 24].min; end
    def window_height; @rows.size * ROW_HEIGHT + standard_padding * 2; end
    def font_size; WindowTheme::SMALL_FONT_SIZE; end

    def refresh
      contents.clear
      @rows.each_with_index do |row, index|
        name, level = row
        y = index * ROW_HEIGHT
        color = level == :lost ? WindowTheme::ERROR : WindowTheme::WARNING
        draw_cable(8, y + 4, color)
        change_color(normal_color)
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
      self.x = WindowTheme::SCREEN_MARGIN
      self.y = Graphics.height - height - WindowTheme::SCREEN_MARGIN
      self.z = 990
      @signature = nil
      refresh
    end

    def window_width; [520, Graphics.width - WindowTheme::SCREEN_MARGIN * 2].min; end
    def window_style; @expanded ? :panel : :overlay; end
    def font_size; WindowTheme::SMALL_FONT_SIZE; end
    def window_height
      @expanded ? [300, Graphics.height - 72].min : fitting_height(3)
    end

    # This is chat layout, not a general widget tree: the header/footer have fixed
    # heights and history gets the remaining space. All three use one RGSS window.
    def header_rect
      Rect.new(0, 0, contents.width, line_height)
    end

    def footer_rect
      height = line_height * 2 + WindowTheme::GAP
      Rect.new(0, contents.height - height, contents.width, height)
    end

    def history_rect
      return Rect.new(0, 0, contents.width, contents.height) unless @expanded
      y = header_rect.height + WindowTheme::GAP * 2
      Rect.new(0, y, contents.width, footer_rect.y - WindowTheme::GAP * 2 - y)
    end

    # Draw plain text, never engine escape codes (a chat message is not a script).
    def wrap(text)
      lines, line = [], ''
      text.each_char do |char|
        if !line.empty? && text_size(line + char).width > contents.width
          lines << line
          line = ''
        end
        line += char
      end
      lines << line
      lines
    end

    def refresh
      signature = [Chat.history.hash, Chat.input.revision, Chat.scroll]
      return if signature == @signature
      @signature = signature
      contents.clear
      draw_header if @expanded
      draw_history
      draw_footer if @expanded
    end

    def draw_header
      rect = header_rect
      change_color(WindowTheme::ACCENT)
      draw_text(rect.x, rect.y, rect.width, rect.height, BSMP.t('bsmp.chat_title'))
      draw_separator(rect.y + rect.height + WindowTheme::GAP)
    end

    def draw_history
      rect = history_rect
      change_color(normal_color)
      history = Chat.history.first([Chat.history.size - Chat.scroll, 0].max)
      lines = history.last(20).map { |name, text| wrap("#{name}: #{text}") }.flatten
      count = [rect.height / line_height, 0].max
      lines = lines.last(count)
      y = rect.y + rect.height - lines.size * line_height
      lines.each do |line|
        draw_text(rect.x, y, rect.width, line_height, line)
        y += line_height
      end
    end

    def draw_footer
      rect = footer_rect
      draw_separator(rect.y - WindowTheme::GAP)
      change_color(normal_color)
      input_rect = Rect.new(rect.x, rect.y, rect.width, line_height)
      ModLoader::TextInput.draw(self, input_rect, Chat.input, :prompt => '> ',
        :caret_width => 1, :caret_height => 16, :caret_color => WindowTheme::CHAT_CARET)
      change_color(WindowTheme::MUTED)
      draw_text(rect.x, rect.y + line_height + WindowTheme::GAP, rect.width, line_height, BSMP.t('bsmp.chat_hint'))
    end

    def draw_separator(y)
      contents.fill_rect(0, y, contents.width, 1, WindowTheme::BORDER_LIGHT)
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

    SESSION_NOTICE_KEYS = {
      :kicked => 'bsmp.notice_kicked', :host_left => 'bsmp.notice_host_left',
      :join_failed => 'bsmp.notice_join_failed', :create_failed => 'bsmp.notice_create_failed',
      :handshake_timeout => 'bsmp.notice_timeout'
    }
    REJECTION_NOTICE_KEYS = {
      :protocol_mismatch => 'bsmp.notice_protocol',
      :game_mismatch => 'bsmp.notice_game', :content_mismatch => 'bsmp.notice_content',
      :kicked => 'bsmp.notice_kicked'
    }

    # Session supplies decoded results; only the receiving client's language
    # determines the display text. Diagnostic wording never selects a translation.
    def self.session_notice_text(reason, detail)
      key = SESSION_NOTICE_KEYS[reason]
      return BSMP.t(key) if key
      return nil unless reason == :rejected
      rejection_notice_text(detail || {})
    end

    def self.rejection_notice_text(result)
      key = REJECTION_NOTICE_KEYS[result[:code]]
      text = BSMP.t(key || 'bsmp.notice_rejected')
      case result[:code]
      when :protocol_mismatch
        text += "\n\n" + (BSMP.t('bsmp.notice_protocols') %
          [Protocol::PROTOCOL_VERSION, result[:host_protocol]])
        if result[:host_mod_major] && result[:host_mod_minor]
          host_version = "#{result[:host_mod_major]}.#{result[:host_mod_minor]}"
          text += "\n\n" + (BSMP.t('bsmp.notice_versions') % [BSMP::VERSION, host_version])
        end
      end
      unless key
        message = result[:message].to_s.gsub(/[[:cntrl:]]/, ' ')[0, 240].strip
        text += "\n\n" + (BSMP.t('bsmp.notice_reason') % message) unless message.empty?
      end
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

    def self.show_version_difference(major, minor)
      Chat.append('BSMP', BSMP.t('bsmp.notice_version_difference') %
        [BSMP::VERSION, "#{major}.#{minor}", Protocol::PROTOCOL_VERSION])
    end

    def self.show_content_difference(id, issue)
      key = issue == :different ? 'bsmp.notice_content_difference' : 'bsmp.notice_content_unverified'
      Chat.append('BSMP', BSMP.t(key) % id.to_s)
    end

    def self.show_content_details(id, changes)
      Chat.append('BSMP', BSMP.t('bsmp.notice_content_files') % [id.to_s, changes.size])
      changes.first(4).each do |name, kind|
        Chat.append('BSMP', BSMP.t("bsmp.notice_content_#{kind}") % name)
      end
      remaining = changes.size - 4
      Chat.append('BSMP', BSMP.t('bsmp.notice_content_more') % remaining) if remaining > 0
    end

    def self.update_session_notice
      notice, @session_notice = @session_notice, nil
      return unless notice && notice[0] == Session.generation && Session.state == :disconnected
      msgbox(notice[1])
    end

    # Module ownership preserves this overlay through Scene_Load -> Scene_Map.
    def self.update_sync_overlay
      caption = if Session.role == :guest && Session.state == :connecting
        BSMP.t('bsmp.connect_caption')
      elsif Session.state == :synchronizing || Session.syncing?
        BSMP.t('bsmp.sync_caption')
      end
      if caption
        @sync_window ||= Sync_Window.new(caption)
        @sync_window.refresh_caption(caption, true)
        @sync_window.recenter
        @sync_window.update
      elsif @sync_window
        @sync_window.dispose
        @sync_window = nil
      end
    end
  end

end # module BSMP

BSMP::Session.on(:sync_frame) { BSMP::UI.update_sync_overlay }
BSMP::Session.on(:version_difference) { |major, minor| BSMP::UI.show_version_difference(major, minor) }
BSMP::Session.on(:content_difference) { |id, issue| BSMP::UI.show_content_difference(id, issue) }
BSMP::Session.on(:disconnected) do |reason|
  BSMP::Session.defer { BSMP::UI.update_sync_overlay }
  BSMP::UI.queue_session_notice(reason, BSMP::Session.detail)
end

BSMP::Session.on(:disconnected) { |reason| BSMP::UI.clear_connection_indicator }
