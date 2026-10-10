# BSMP map-owner mob ticking and broadcasts, independent of map rendering.
module BSMP
  module Mobs
    # Game_Event#update also runs autorun/parallel interpreters. In a menu only
    # advance character movement (including Game_Event#update_stop) and symbol AI.
    CHARACTER_UPDATE = Game_Character.instance_method(:update)

    def self.reset_simulation
      @simulation_map = @simulation_map_id = @simulation_events = @broadcaster = nil
    end

    def self.broadcaster
      unless @simulation_map.equal?($game_map) && @simulation_map_id == $game_map.map_id &&
          @simulation_events.equal?($game_map.events)
        @simulation_map, @simulation_map_id = $game_map, $game_map.map_id
        @simulation_events = $game_map.events
        @broadcaster = Broadcaster.new
      end
      @broadcaster
    end

    def self.update_map
      return unless Runtime.network_running? && $game_map
      broadcaster.update
    end

    def self.menu_encounter?
      return false unless $game_map && MapAuthority.map_owner_here?
      $game_map.events.each_value.any? { |event| event.bsmp_menu_mob? && event.starting? }
    end

    def self.update_menu
      return unless Runtime.network_running? && SceneManager.scene.is_a?(Scene_MenuBase)
      return unless $game_map && $game_player && MapAuthority.map_owner_here?
      return if Battle.is_battle_scene? || Battle.host_session? || Battle.client_session?
      return if Battle.pending || Battle.pending_request || $game_party.in_battle
      return if StoryAdmission.blocked? || $game_map.interpreter.running? || menu_encounter?
      # Solo/offline menus retain their ordinary pause. Work is needed only when
      # another player can interact with this owner's map.
      return unless Runtime.players.bsmp_players.each_value.any? { |p| p.map_id == $game_map.map_id }

      $game_map.events.each_value do |event|
        next unless event.bsmp_menu_mob?
        event.refresh
        next unless event.bsmp_menu_mob?
        event.bsmp_update_in_menu
        break if event.starting?
      end
      # Remote characters accept steps and position anchors in menus even without
      # sprite interpolation. Reuse the regular touch sweep.
      $game_player.bsmp_check_touch_event unless menu_encounter?
      broadcaster.update(true)
    end

    Session.on(:connected) { reset_simulation }
    Session.on(:disconnected) { reset_simulation }
  end
end

class Game_Event
  def bsmp_menu_mob?
    !@erased && @trigger == 2 && (@symbol_encount || @bsmp_is_mob)
  end

  def bsmp_update_in_menu
    bsmp_update_menu_reaction
    BSMP::Mobs::CHARACTER_UPDATE.bind(self).call
  end

  if method_defined?(:update_symbol_reaction)
    def bsmp_update_menu_reaction
      update_symbol_reaction if @symbol_encount && @wait_count <= 0 && !@move_route_forcing
    end
  else
    def bsmp_update_menu_reaction; end
  end
end

class Scene_Map
  alias bsmp_mob_simulation_update update
  def update
    bsmp_mob_simulation_update
    BSMP::Mobs.update_map unless scene_changing?
  end
end
