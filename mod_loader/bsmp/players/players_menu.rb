# Co-op roster and actions hosted by ModMenu's shared child windows.
# Input, focus, back navigation and disposal belong to ModMenu (script 10).
# Rows refresh while open; actions resolve the peer by ID at execution time.
module BSMP
  module PlayersMenu
    class << self
      # A snapshot of visible row data, excluding continuously changing tile
      # coordinates. Fresh coordinates are resolved only when teleport executes.
      def roster_key
        rows.map { |row| [row[:id], row[:name].to_s.dup, row[:location].to_s.dup, row[:map]] }
      end

      def teleport_ok?(id)
        row = current_peer(id)
        row && row[:map].to_i > 0 && !($game_party && $game_party.in_battle)
      end

      def action_key(id)
        row = current_peer(id)
        [BSMP.host?, !!($game_party && $game_party.in_battle), row && row[:map],
         Trade.can_trade_with?(id), Trade.incoming? && Trade.partner == id]
      end

      def build(menu)
        rows.each do |row|
          id = row[:id]
          opts = { :id => id, :translate => false, :detail => row[:location] }
          if row[:is_self]
            menu.action("#{row[:name]}  #{BSMP.t('bsmp.menu_you')}",
                        opts.merge(:enabled => false)) {}
          else
            menu.submenu(row[:name], opts.merge(
                :width => 260, :back => "bsmp.menu_cancel",
                :valid => proc { !!current_peer(id) },
                :refresh => proc { action_key(id) })) do |actions|
              incoming = Trade.incoming? && Trade.partner == id
              actions.action(incoming ? 'bsmp.trade_accept' : 'bsmp.menu_trade', :id => :trade,
                  :description => 'bsmp.help_trade',
                  :enabled => proc { Trade.can_trade_with?(id) },
                  :close_after => :all) { Trade.request(id) }
              if incoming
                actions.action('bsmp.trade_decline', :id => :decline_trade,
                    :close_after => :all) { Trade.cancel }
              end
              actions.action("bsmp.menu_teleport", :id => :teleport,
                  :description => "bsmp.help_teleport",
                  :enabled => proc { !!teleport_ok?(id) },
                  :close_after => :all) { teleport_to(id) }
              if BSMP.host?
                actions.action("bsmp.menu_kick", :id => :kick,
                               :color => :destructive,
                               :description => "bsmp.help_kick",
                               :close_after => true) { kick(id) }
              end
            end
          end
        end
      end

      # Roster rows: the local player first (synthesized — self is never in BSMP::Runtime.players),
      # then every connected peer. { :id, :name, :location, :map, :x, :y, :is_self }.
      def rows
        list = []
        list << { :id => (Session.local_id || 0), :name => self_name, :location => self_location,
                  :map => ($game_map ? $game_map.map_id : 0),
                  :x   => ($game_player ? $game_player.x : 0),
                  :y   => ($game_player ? $game_player.y : 0), :is_self => true }
        if BSMP::Runtime.players
          BSMP::Runtime.players.bsmp_players.each do |uid, pl|
            list << peer_row(uid, pl)
          end
        end
        list
      end

      def self_name
        a = ($game_party ? $game_party.battle_members[0] : nil)
        a ? a.name : BSMP.t("bsmp.name_self")
      end

      def self_location
        BSMP.current_location_name.to_s
      end

      def peer_row(id, player)
        { :id => id, :name => (player.nickname || id.to_s),
          :location => player.location_name.to_s, :map => player.map_id,
          :x => player.x, :y => player.y, :is_self => false }
      end

      def current_peer(id)
        return nil unless BSMP::Runtime.network_running? && BSMP::Runtime.players
        player = BSMP::Runtime.players.bsmp_players[id]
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

      # Host kick. Hands off to the server, which bans the id for the session
      # (ignores its packets + REJECTs a rejoin), drops it, and sends a courtesy KICK.
      def kick(id)
        row = current_peer(id)
        return false unless row
        return false unless BSMP.host?
        return false unless BSMP::Runtime.server
        BSMP::Runtime.server.kick_player(row[:id])
        true
      end
    end
  end
end
