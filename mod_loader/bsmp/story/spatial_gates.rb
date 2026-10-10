# Region/tile boundaries have no event interpreter. Keep their pending step here,
# outside save data, and poll the ordinary gate request from the player update.
module BSMP
  module SpatialGates
    def self.active?
      !!@pending
    end

    def self.blocks_input?
      active? || @blocked_frame == Graphics.frame_count
    end

    def self.enter(player, x, y, method, args)
      region = $game_map.region_id(x, y)
      previous = $game_map.region_id(player.x, player.y)
      profile = GateProfiles.at_position($game_map.map_id, x, y, region).find do |entry|
        !(@passing || []).include?(entry[:id]) && !ReadyGate.completed?(entry[:id]) &&
          !GateProfiles.includes_position?(entry, player.x, player.y, previous)
      end
      return false unless profile
      context = { :map => $game_map.map_id, :x => x, :y => y, :region => region }
      @pending = { :map => $game_map, :map_id => $game_map.map_id, :player => player,
        :from => [player.x, player.y], :method => method, :args => args, :profile => profile,
        :passed => @passing || [],
        :request => GateSessions.request(profile, context) }
      @blocked_frame = Graphics.frame_count
      true
    end

    def self.update
      pending = @pending
      return unless pending
      @blocked_frame = Graphics.frame_count
      player = pending[:player]
      request = pending[:request]
      unless $game_map.equal?(pending[:map]) && $game_map.map_id == pending[:map_id] &&
          $game_player.equal?(player) && [player.x, player.y] == pending[:from] &&
          Runtime.network_running? && request[:generation] == Session.generation && !player.transfer?
        reset
        return
      end
      return if GateSessions.update_wait(request)
      @pending = nil
      GateSessions.discard_request(request)
      return unless [:pass, :bypass].include?(request[:status])
      key = pending[:profile][:id]
      ReadyGate.mark_completed(key) if request[:status] == :pass
      # Bypass lasts for this attempted step only: a later approach may see a
      # different predicate. Touch gates or overlapping regions still get checked.
      @passing = pending[:passed] + [key]
      begin
        player.send(pending[:method], *pending[:args])
      ensure
        @passing = nil
      end
    end

    def self.reset
      pending, @pending = @pending, nil
      GateSessions.abandon(pending[:request]) if pending
    end

    # GateSessions owns deferred window disposal during network callbacks.
    Session.on(:disconnected) { @pending = nil }
  end
end

class Game_Player
  alias bsmp_spatial_gate_before_step bsmp_gate_before_step
  def bsmp_gate_before_step(x, y, method, args)
    if BSMP::SpatialGates.active? || (bsmp_gate_movement? && BSMP::SpatialGates.enter(self, x, y, method, args))
      @move_succeed = false
      return true
    end
    bsmp_spatial_gate_before_step(x, y, method, args)
  end

  alias bsmp_spatial_gate_update update
  def update
    BSMP::SpatialGates.update
    bsmp_spatial_gate_update
  end

  alias bsmp_spatial_gate_movable movable?
  def movable?
    !BSMP::SpatialGates.blocks_input? && bsmp_spatial_gate_movable
  end

  alias bsmp_spatial_gate_nonmoving update_nonmoving
  def update_nonmoving(last_moving)
    return if BSMP::SpatialGates.blocks_input?
    bsmp_spatial_gate_nonmoving(last_moving)
  end
end

class Game_Map
  alias bsmp_spatial_gate_map_setup setup
  def setup(map_id)
    BSMP::SpatialGates.reset
    bsmp_spatial_gate_map_setup(map_id)
  end

  alias bsmp_spatial_gate_starting setup_starting_event
  def setup_starting_event
    return false if BSMP::SpatialGates.active?
    bsmp_spatial_gate_starting
  end
end

class Scene_Map
  alias bsmp_spatial_gate_menu update_call_menu
  def update_call_menu
    if BSMP::SpatialGates.blocks_input?
      @menu_calling = false
      return
    end
    bsmp_spatial_gate_menu
  end
end

module DataManager
  class << self
    alias bsmp_spatial_gate_load_game load_game
    def load_game(index)
      BSMP::SpatialGates.reset
      bsmp_spatial_gate_load_game(index)
    end

    alias bsmp_spatial_gate_new_game setup_new_game
    def setup_new_game
      BSMP::SpatialGates.reset
      bsmp_spatial_gate_new_game
    end
  end
end
