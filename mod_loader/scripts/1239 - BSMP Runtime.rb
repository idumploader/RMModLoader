# BSMP Runtime — object creation, frame updates and blocking-wait network pump.

$imported ||= {}
if not $imported["IDL-BSMP-Runtime"]
$imported["IDL-BSMP-Runtime"] = "1.0"

if defined?(BSMP)

module BSMP
  module Runtime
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
      BSMP::UI.update_sync_overlay
      # Ownership polling is independent of Game_Map#setup aliases: some BS2 mods
      # replace setup without preserving the earlier hooks. Catching the map change here (one
      # integer compare per frame, every scene) is independent of the alias chain —
      # on_map_setup is idempotent on the same map_id, so the polling is a no-op once
      # owned_map_id matches the current map.
      if $game_map and BSMP::MapAuthority.owned_map_id != $game_map.map_id
        BSMP::MapAuthority.on_map_setup($game_map.map_id)
      end
      # "Bug here" marker: drop a context-stamped line into the log on the hotkey
      # (raw VK, so it works even while the game's own Input is frozen by a menu).
      mk = BSMP.settings.log_mark_key
      if mk and ModLoader.respond_to?(:input_trigger?) and ModLoader.input_trigger?(mk)
        BSMP.mark_log
      end
    end

    def self.send_packet(packet)
      $bsmp_client.send_packet(packet) if $bsmp_client.connected?
      $bsmp_server.send_packet(packet) if $bsmp_server.running?
    end

    def self.network_running?
      $bsmp_server.running? or $bsmp_client.connected?
    end

    def self.read_packets
      $bsmp_server.read_packets if $bsmp_server.running?
      if $bsmp_client.connected?
        $bsmp_client.read_packets
        $bsmp_client.ensure_announced # re-announce once in-game (joined from the title)
      end
    end

    # Minimal network pump (Steam callbacks + incoming packets) for blocking wait loops that
    # never reach Scene_Base#update — chiefly Scene_Battle's wait_for_message ("Появился …"
    # emerge), animation/charge waits. Without this the host stops answering a guest's
    # WORLD_REQUEST (and everything else) for the whole message, stranding a joiner until the
    # message is dismissed. Read-only side; self-guarded so it's a no-op when not networked.
    def self.net_pump
      SteamAPI.run_callbacks
      read_packets
    end

    # Our own last measured ping to the host (ms); -1 = host / not measured yet.
    PING_INTERVAL = 60 # frames between measurements (~1s)

    # Only guests measure: each periodically reads its round-trip ping to the host and
    # broadcasts it, so everyone's roster shows everyone's ping-to-host. The host is the
    # anchor (no ping). Guarded on the native method so an older DLL just shows no ping.
    def self.update_ping
      return if not BSMP.guest?
      return if not SteamAPI.respond_to?(:get_session_ping)
      $bsmp_ping_timer = ($bsmp_ping_timer || 0) + 1
      return if $bsmp_ping_timer < PING_INTERVAL
      $bsmp_ping_timer = 0
      return if not $bsmp_client.server_user_id
      $bsmp_my_ping = SteamAPI.get_session_ping($bsmp_client.server_user_id)
      send_packet(BasicNetworkPacket.new(BSMP::Protocol::PLAYER_PING, 0, $bsmp_my_ping.to_s))
    end
  end
end

$bsmp_players = BSMP::Players.new
$bsmp_client = BSMP::Client.new
$bsmp_server = BSMP::Server.new
$bsmp_my_ping = -1

# Public helpers used by feature scripts and engine hooks.
def bsmp_send_packet(packet); BSMP::Runtime.send_packet(packet); end
def bsmp_network_running?; BSMP::Runtime.network_running?; end
def bsmp_read_packets; BSMP::Runtime.read_packets; end
def bsmp_net_pump; BSMP::Runtime.net_pump; end
def bsmp_update_ping; BSMP::Runtime.update_ping; end

class Scene_Base
  alias bsmp_orig_update update
  def update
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
      $bsmp_client.sync_world_blocking if $bsmp_client and $bsmp_client.connected?
      result
    end

    alias bsmp_orig_setup_new_game setup_new_game
    def setup_new_game
      bsmp_orig_setup_new_game
      $bsmp_client.sync_world_blocking if $bsmp_client and $bsmp_client.connected?
    end
  end
end


end # if defined?(BSMP)
end # not $imported["IDL-BSMP-Runtime"]
