# BSMP entry point. Internal files rely on this gate and explicit dependency order.
# Paths come from ModLoader: the native loader supplies only a basename as __FILE__.
$imported ||= {}
unless $imported["IDL-BSMP"]
  $imported["IDL-BSMP"] = true

  if defined?(SteamAPI)
    module BSMP
    end

    bsmp_directory = File.join(ModLoader.data_directory, "bsmp")
    # diagnostics/test_ghost.rb.disabled is an opt-in harness, excluded from normal startup.
    %w[
      version.rb
      i18n.rb
      config.rb
      network/protocol.rb
      settings.rb
      diagnostics/buffered_log.rb
      diagnostics/logging.rb
      network/wire.rb
      network/content_fingerprint.rb
      network/handshake.rb
      session.rb
      network/heartbeat.rb
      world/world_policy.rb
      world/world_snapshot.rb
      world/world_sync.rb
      network/net.rb
      world/map_authority.rb
      players/players.rb
      ui/window.rb
      ui/ui.rb
      runtime.rb
      chat.rb
      network/content_diagnostics.rb
      world/world_events.rb
      inventory/inventory.rb
      inventory/loot.rb
      mobs/mobs.rb
      mobs/mob_ai.rb
      mobs/mob_simulation.rb
      ui/map_ui.rb
      battle/battle.rb
      battle/battle_party.rb
      battle/battle_input.rb
      battle/battle_messages.rb
      battle/battle_recovery.rb
      story/gate_profiles.rb
      story/ready_gate.rb
      story/story_interpreter.rb
      story/story_votes.rb
      story/story_sequence.rb
      story/story_vote_ui.rb
      story/autorun_mirror.rb
      story/gate_sessions.rb
      story/spatial_gates.rb
      story/story_gates.rb
      world/event_access.rb
      story/story_admission.rb
      story/story_admission_ui.rb
      world/event_locks.rb
      trade/trade_codec.rb
      trade/trade_inventory.rb
      trade/trade.rb
      trade/trade_item_window.rb
      trade/trade_ui.rb
      ui/mod_menu.rb
      players/players_menu.rb
      bs2/beacon_fx.rb
      players/player_markers.rb
      bs2/bs2_bonfire_respawn.rb
      diagnostics/event_trace_log.rb
      diagnostics/event_trace.rb
      diagnostics/console.rb
      diagnostics/tests.rb
    ].each do |filename|
      path = File.join(bsmp_directory, filename)
      eval(File.read(path, :encoding => 'UTF-8'), TOPLEVEL_BINDING, path, 1)
    end
    $imported["IDL-BSMP"] = BSMP::VERSION
  else
    p "Multiplayer isn't available"
    steam_disabled = ModLoader.respond_to?(:config_get) && !ModLoader.config_get("steam_support")
    steam_label = steam_disabled ? "Steam support is disabled" : "Steam unavailable"
    steam_help = steam_disabled ?
      "Enable steam_support in mod_loader/mod_loader.json, then restart the game." :
      "Make sure Steam is running, then restart the game."
    ModLoader::ModMenu.category("Co-op", :id => :bsmp) do |menu|
      menu.action(steam_label, :description => steam_help) do
        msgbox(ModLoader::ModMenu.tr(steam_label) + ".\n" +
          ModLoader::ModMenu.tr(steam_help))
      end
    end
  end
end
