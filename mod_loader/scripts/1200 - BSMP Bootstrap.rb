# BSMP entry point. Internal files rely on this gate and explicit dependency order.
# Paths come from ModLoader: the native loader supplies only a basename as __FILE__.
$imported ||= {}
unless $imported["IDL-BSMP"]
  $imported["IDL-BSMP"] = true

  if defined?(SteamAPI)
    module BSMP
    end

    bsmp_directory = File.join(ModLoader.data_directory, "bsmp")
    # test_ghost.rb.disabled is an opt-in harness, excluded from normal startup.
    %w[
      version.rb
      i18n.rb
      config.rb
      protocol.rb
      settings.rb
      logging.rb
      wire.rb
      content_fingerprint.rb
      handshake.rb
      session.rb
      heartbeat.rb
      world_policy.rb
      world_snapshot.rb
      world_sync.rb
      net.rb
      map_authority.rb
      players.rb
      window.rb
      ui.rb
      runtime.rb
      chat.rb
      content_diagnostics.rb
      world_events.rb
      inventory.rb
      loot.rb
      mobs.rb
      mob_ai.rb
      mob_simulation.rb
      map_ui.rb
      battle.rb
      battle_party.rb
      battle_input.rb
      battle_messages.rb
      battle_recovery.rb
      gate_profiles.rb
      ready_gate.rb
      story_interpreter.rb
      story_votes.rb
      story_sequence.rb
      story_vote_ui.rb
      autorun_mirror.rb
      gate_sessions.rb
      spatial_gates.rb
      story_gates.rb
      event_access.rb
      story_admission.rb
      story_admission_ui.rb
      event_locks.rb
      trade_codec.rb
      trade_inventory.rb
      trade.rb
      trade_item_window.rb
      trade_ui.rb
      mod_menu.rb
      players_menu.rb
      beacon_fx.rb
      player_markers.rb
      bs2_bonfire_respawn.rb
      event_trace_log.rb
      event_trace.rb
      console.rb
      tests.rb
    ].each do |filename|
      path = File.join(bsmp_directory, filename)
      eval(File.read(path, :encoding => 'UTF-8'), TOPLEVEL_BINDING, path, 1)
    end
    $imported["IDL-BSMP"] = BSMP::VERSION
  else
    p "Multiplayer isn't available"
  end
end
