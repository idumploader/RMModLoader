# Co-op roster and actions hosted by ModMenu's shared child windows.
# Input, focus, back navigation and disposal belong to ModMenu (script 10).
# Rows refresh while open; actions resolve the peer by ID at execution time.
$imported ||= {}
unless $imported["IDL-BSMP-PlayersMenu"]
$imported["IDL-BSMP-PlayersMenu"] = "2.0"
if defined?(BSMP) && defined?(ModMenu_CommandWindow)
module BSMP
  module PlayersMenu
    class << self
      # Roster rows: the local player first (synthesized — self is never in $bsmp_players),
      # then every connected peer. { :id, :name, :location, :map, :x, :y, :is_self }.
      def rows
        list = []
        list << { :id => self_id, :name => self_name, :location => self_location,
                  :map => ($game_map ? $game_map.map_id : 0),
                  :x   => ($game_player ? $game_player.x : 0),
                  :y   => ($game_player ? $game_player.y : 0), :is_self => true }
        if $bsmp_players
          $bsmp_players.bsmp_players.each do |uid, pl|
            list << peer_row(uid, pl)
          end
        end
        list
      end

      def self_id
        if $bsmp_server and $bsmp_server.respond_to?(:server_user_id) and $bsmp_server.server_user_id
          $bsmp_server.server_user_id
        elsif $bsmp_client and $bsmp_client.respond_to?(:user_id)
          $bsmp_client.user_id
        else
          0
        end
      end

      def self_name
        a = ($game_party ? $game_party.battle_members[0] : nil)
        a ? a.name : "You"
      end

      def self_location
        BSMP.respond_to?(:current_location_name) ? BSMP.current_location_name.to_s : ""
      end

      def peer_row(id, player)
        { :id => id, :name => (player.nickname || id.to_s),
          :location => player.location_name.to_s, :map => player.map_id,
          :x => player.x, :y => player.y, :is_self => false }
      end

      def current_peer(id)
        return nil unless bsmp_network_running? && $bsmp_players
        player = $bsmp_players.bsmp_players[id]
        player ? peer_row(id, player) : nil
      end

      # Teleport the LOCAL player to a peer's map/tile. Personal — no STORY_TRANSFER.
      # reserve_transfer just queues (performs on the next map update); the map-ownership
      # re-claim on arrival is automatic (on_map_setup). Refused mid-battle (it wouldn't
      # perform there) and for an unknown target map. Returns true on a queued transfer.
      def teleport_to(id)
        row = current_peer(id)
        return false unless row
        return false if $game_party and $game_party.in_battle
        return false if row[:map].nil? or row[:map].to_i <= 0
        return false unless $game_player
        $game_player.reserve_transfer(row[:map].to_i, row[:x].to_i, row[:y].to_i, 0)
        true
      end

      # Host kick (Stage 2). Hands off to the server, which bans the id for the session
      # (ignores its packets + REJECTs a rejoin), drops it, and sends a courtesy KICK.
      def kick(id)
        row = current_peer(id)
        return false unless row
        return false unless BSMP.respond_to?(:host?) and BSMP.host?
        return false unless $bsmp_server and $bsmp_server.respond_to?(:kick_player)
        $bsmp_server.kick_player(row[:id])
        true
      end
    end
  end
end

class PlayersMenu_ListWindow < ModMenu_CommandWindow
  def initialize
    @rows = BSMP::PlayersMenu.rows
    @refresh_ticks = 0
    super
    center_window
    select_first_enabled
  end

  def window_width; (Graphics.width * 0.6).to_i; end
  def visible_line_number; [[@rows.size + 1, 1].max, 12].min; end

  def center_window
    self.x = (Graphics.width - width) / 2
    self.y = (Graphics.height - height) / 2
  end

  def make_command_list
    @rows.each do |row|
      label = row[:is_self] ? "#{row[:name]}  #{BSMP.t('bsmp.menu_you')}" : row[:name]
      add_command(label, :player, !row[:is_self], row)
    end
    add_command(BSMP.t("bsmp.menu_close"), :close, true)
  end

  def draw_item(index)
    cmd = @list[index]
    rect = item_rect_for_text(index)
    enabled = command_enabled?(index)
    row = cmd[:ext]
    location = row.is_a?(Hash) ? row[:location].to_s : ""
    change_color(normal_color, enabled)
    if location.empty?
      draw_text(rect.x, rect.y, rect.width, line_height, cmd[:name])
    else
      gap = 12
      name_width = (rect.width * 0.45).to_i
      draw_text(rect.x, rect.y, name_width, line_height, cmd[:name])
      change_color(system_color, enabled)
      draw_text(rect.x + name_width + gap, rect.y,
                rect.width - name_width - gap, line_height, location, 2)
    end
  end

  def update
    return request_close unless bsmp_network_running?
    @refresh_ticks += 1
    refresh_roster if @refresh_ticks % 15 == 0
    super
  end

  def roster_signature(rows)
    rows.map { |r| [r[:id], r[:name], r[:location], r[:map], r[:is_self]] }
  end

  def refresh_roster
    rows = BSMP::PlayersMenu.rows
    return if roster_signature(rows) == roster_signature(@rows)
    selected = current_ext
    was_close = current_symbol == :close
    old_top = top_row
    @rows = rows
    self.height = window_height
    center_window
    refresh
    index = was_close ? item_max - 1 : @rows.index { |r| selected && r[:id] == selected[:id] }
    self.top_row = old_top
    index ? select(index) : select_first_enabled
  end

  def process_ok
    return unless command_enabled?(@index)
    if current_symbol == :close
      Sound.play_cancel
      request_close
    elsif BSMP::PlayersMenu.current_peer(current_ext[:id])
      Sound.play_ok
      open_child(PlayersMenu_ActionWindow.new(current_ext[:id]))
    else
      Sound.play_buzzer
      refresh_roster
    end
  end
end

class PlayersMenu_ActionWindow < ModMenu_CommandWindow
  def initialize(player_id)
    @player_id = player_id
    @row = BSMP::PlayersMenu.current_peer(player_id)
    @state = action_state
    super
    self.x = (Graphics.width - width) / 2
    self.y = (Graphics.height - height) / 2
    select_first_enabled
  end

  def window_width; 260; end

  def action_state
    [!!@row, !!($game_party && $game_party.in_battle), !!(BSMP.respond_to?(:host?) && BSMP.host?),
     @row && @row[:map]]
  end

  def teleport_ok?
    @row && @row[:map].to_i > 0 && !($game_party && $game_party.in_battle)
  end

  def kick_available?
    @row && BSMP.respond_to?(:host?) && BSMP.host?
  end

  def make_command_list
    add_command(BSMP.t("bsmp.menu_teleport"), :teleport, !!teleport_ok?)
    add_command(BSMP.t("bsmp.menu_kick"), :kick) if kick_available?
    add_command(BSMP.t("bsmp.menu_cancel"), :cancel)
  end

  def update
    @row = BSMP::PlayersMenu.current_peer(@player_id)
    return request_close unless @row
    state = action_state
    if state != @state
      selected = current_symbol
      @state = state
      refresh
      self.height = window_height
      self.y = (Graphics.height - height) / 2
      select_symbol(selected)
      select_first_enabled unless command_enabled?(@index)
    end
    super
  end

  def process_ok
    return unless command_enabled?(@index)
    case current_symbol
    when :teleport
      if BSMP::PlayersMenu.teleport_to(@player_id)
        Sound.play_ok
        close_menu
      else
        Sound.play_buzzer
      end
    when :kick
      if BSMP::PlayersMenu.kick(@player_id)
        Sound.play_ok
        request_close
      else
        Sound.play_buzzer
      end
    when :cancel
      Sound.play_cancel
      request_close
    end
  end
end

end # BSMP and ModMenu available
end # import guard
