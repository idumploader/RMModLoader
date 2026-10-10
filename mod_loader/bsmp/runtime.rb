# BSMP Runtime — object creation, frame updates and blocking-wait network pump.

module BSMP
  module Runtime
    class << self
      attr_accessor :client, :server, :players, :my_ping, :ping_timer
    end

    def self.update
      net_pump
      $game_variables.bsmp_poll_array_changes if $game_variables and Graphics.frame_count % 30 == 0
      update_ping
      # Keep the host's battle heartbeat alive even when it steps into a sub-scene
      # mid-fight — chiefly Scene_Equip via the in-battle "equip" command. Otherwise
      # host_broadcast_state only runs from Scene_Battle#update / update_for_wait, so
      # while the host sits in the equip screen the guests hear nothing and their
      # starve watchdog yanks them out of the battle. host_broadcast_state is self-
      # throttled, so also calling it on a normal battle frame here is cheap/harmless.
      BSMP::Battle.host_broadcast_state if BSMP::Battle.host_session?
      BSMP::UI.update_session_notice
      # Ownership polling is independent of Game_Map#setup aliases: some BS2 mods
      # replace setup without preserving the earlier hooks. Catching the map change here (one
      # integer compare per frame, every scene) is independent of the alias chain —
      # on_map_setup is idempotent on the same map_id, so the polling is a no-op once
      # owned_map_id matches the current map.
      if $game_map and BSMP::MapAuthority.owned_map_id != $game_map.map_id
        BSMP::MapAuthority.on_map_setup($game_map.map_id)
      end
      Players.update_visibility
      Mobs.update_menu
      Battle.update_menu_return
      # "Bug here" marker: drop a context-stamped line into the log on the hotkey
      # (raw VK, so it works even while the game's own Input is frozen by a menu).
      mk = BSMP.settings.log_mark_key
      if mk and ModLoader.input_trigger?(mk)
        BSMP.mark_log
      end
    end

    def self.send_packet(packet)
      @client.send_packet(packet) if @client.connected?
      @server.send_packet(packet) if @server.running?
    end

    def self.network_running?
      @server.running? or @client.connected?
    end

    def self.read_packets
      @server.read_packets if @server.running?
      if @client.connected?
        @client.read_packets
      end
      Session.update
    end

    # Minimal network pump (Steam callbacks + incoming packets) for blocking wait loops that
    # never reach Scene_Base#update — chiefly Scene_Battle's wait_for_message ("Появился …"
    # emerge), animation/charge waits. Without this the host stops answering a guest's
    # WORLD_REQUEST (and everything else) for the whole message, stranding a joiner until the
    # message is dismissed. Also drives addressed heartbeats during blocking waits.
    def self.net_pump
      BSMP.update_file_log
      SteamAPI.run_callbacks
      read_packets
      UI.update_sync_overlay
      Heartbeat.update
      UI.update_connection_indicator
      Chat.update_input
      UI.update_chat
    end

    # Our own last measured ping to the host (ms); -1 = host / not measured yet.
    PING_INTERVAL = 60 # frames between measurements (~1s)

    # Only guests measure: each periodically reads its round-trip ping to the host and
    # broadcasts it, so everyone's roster shows everyone's ping-to-host. The host is the
    # anchor (no ping). Guarded on the native method so an older DLL just shows no ping.
    def self.update_ping
      return if not BSMP.guest?
      return if not SteamAPI.respond_to?(:get_session_ping)
      @ping_timer = (@ping_timer || 0) + 1
      return if @ping_timer < PING_INTERVAL
      @ping_timer = 0
      return if not @client.server_user_id
      @my_ping = SteamAPI.get_session_ping(@client.server_user_id)
      send_packet(BasicNetworkPacket.new(BSMP::Protocol::PLAYER_PING, 0, @my_ping.to_s))
    end
  end
end

BSMP::Runtime.players = BSMP::Players.new
BSMP::Runtime.client = BSMP::Client.new
BSMP::Runtime.server = BSMP::Server.new
BSMP::Runtime.my_ping = -1


class Scene_Base
  alias bsmp_orig_update update
  def update
    scene = SceneManager.scene
    BSMP::Session.flush_deferred
    return if SceneManager.scene != scene
    bsmp_orig_update
    BSMP::Runtime.update
  end
end

# Loading a save (or starting a new game) replaces our world ($game_switches/
# variables/self_switches) with the save's / defaults. A connected guest must
# re-adopt the host's world afterwards. We block on the snapshot HERE, before the
# scene transitions to the map, so the map never renders with the stale world (an
# overlay driven from Scene#update can't cover the load's Graphics.transition).
# Covers F12 too: RGSSReset keeps globals/connection and just restarts the scene
# loop, so the guest re-loads a save while still connected.
module DataManager
  class << self
    alias bsmp_orig_load_game load_game
    def load_game(index)
      result = bsmp_orig_load_game(index)
      BSMP::Session.sync_world_blocking
      result
    end

    alias bsmp_orig_setup_new_game setup_new_game
    def setup_new_game
      bsmp_orig_setup_new_game
      BSMP::Session.sync_world_blocking
    end
  end
end
