#==============================================================================
# BSMP I18n — route BSMP's on-screen strings through ModLoader::I18n (script 11)
# so they can be translated, while the in-code English here stays the default.
#
# STRINGS is the single source of truth: key => English default. Every key is
# registered with I18n.define AT LOAD TIME (in the global scope, not lazily on
# first draw) so I18n.dump_template(:ru) sees the whole set and writes a complete
# translations/<lang>.rb for a translator to fill in. Draw sites then look a key
# up with BSMP.t("bsmp.x"); a missing translation falls back to the English here,
# ModLoaderI18n (script 11) is loaded before Bootstrap.
#
# Format keys hold printf patterns (%s/%d) — the call site supplies the values:
#   BSMP.t("bsmp.status_header") % [role, online_count]
#
# To refresh the Russian/Japanese files with any newly-added keys, open the mod
# menu (F10) -> Test -> "Dump translation templates" (merges, never clobbers).
#==============================================================================

module BSMP
  # key => source-language (English) default. Keep keys namespaced "bsmp.*".
  STRINGS = {
    'bsmp.loot_mode' => 'Item distribution',
    'bsmp.loot_everyone' => 'Everyone',
    'bsmp.loot_single' => 'One copy',
    'bsmp.help_loot_mode' => 'Host setting for the next lobby. One copy: the finder keeps event loot; the story leader keeps scene rewards; the host keeps battle drops. Key items and souls still go to everyone. Personal rewards stay personal.',
    'bsmp.menu_trade' => 'Trade',
    'bsmp.help_trade' => 'Exchange bag items with this player on the same map, outside battles and events. Both players confirm. Key items, refillable HP/MP flasks and equipped copies cannot be traded.',
    'bsmp.trade_accept' => 'Accept trade',
    'bsmp.trade_decline' => 'Decline trade',
    'bsmp.trade_invitation' => '%s offers a trade. Open Co-op > Players to accept.',
    'bsmp.trade_title' => 'Trade with %s',
    'bsmp.trade_give' => 'You give',
    'bsmp.trade_receive' => 'You receive',
    'bsmp.trade_confirmed' => 'Confirmed',
    'bsmp.trade_not_confirmed' => 'Not confirmed',
    'bsmp.trade_add' => '+ Add item',
    'bsmp.trade_picker_help' => 'Q/E: category. Enter: choose / add one item. WASD/Arrows: move. PgUp/PgDn: scroll. Esc: back. Key items and refillable flasks cannot be traded.',
    'bsmp.trade_empty_category' => 'No items to trade in this category.',
    'bsmp.trade_item_help' => 'W/S or Up/Down: row. Q/E: side. A/D: quantity. Enter: remove.',
    'bsmp.trade_partner_item_help' => 'Partner\'s item (view only). W/S or Up/Down: row. Q/E: side.',
    'bsmp.trade_confirm' => 'Confirm trade',
    'bsmp.trade_waiting' => 'Waiting for acceptance...',
    'bsmp.trade_finishing' => 'Completing trade...',
    'bsmp.trade_help' => 'W/S or Up/Down: row. Q/E: side. A/D: quantity. Enter: remove item / activate button. Esc: cancel. Any change resets both confirmations.',
    'bsmp.trade_recovery' => 'Trade result pending. Rejoin the same host to finish.',
    'bsmp.trade_result_complete' => 'Trade completed.',
    'bsmp.trade_result_declined' => 'Trade declined.',
    'bsmp.trade_result_busy' => 'This player is already trading.',
    'bsmp.trade_result_unavailable' => 'Trade cancelled: a player is no longer available.',
    'bsmp.trade_result_changed' => 'Trade cancelled: the offer changed.',
    'bsmp.trade_result_inventory' => 'Trade cancelled: missing items or not enough inventory space.',
    'bsmp.trade_result_timeout' => 'Trade request expired.',
    'bsmp.trade_result_left' => 'Trade cancelled: a player left.',
    'bsmp.trade_result_cancelled' => 'Trade cancelled.',
    'bsmp.trade_result_none' => 'Trade closed.',
    'bsmp.story_rejected_title' => 'Scene not started',
    'bsmp.story_rejected_event' => 'Map%03d / EV%03d / page %d',
    'bsmp.story_rejected_page' => 'Event commands differ between players.',
    'bsmp.story_rejected_ce' => 'Common event %d is missing or differs.',
    'bsmp.story_rejected_peer' => 'Mismatch with player %s.',
    'bsmp.story_rejected_menu' => 'Open the game menu to save or exit.',
    'bsmp.story_rejected_touch' => 'Move away to dismiss this notice.',
    'bsmp.story_rejected_modmenu' => 'You can leave the session through ModMenu.',
    # --- status plate (top-right) ---
    "bsmp.role_host"          => "HOST",
    "bsmp.role_client"        => "CLIENT",
    "bsmp.status_header"      => "BSMP  %s  -  %d online",  # role, online count
    # --- roster overlay (hold the roster key) ---
    "bsmp.roster_title"       => "Players (%d)",            # player count
    "bsmp.roster_host_tag"    => "  [HOST]",
    "bsmp.roster_you_tag"     => "  (you)",
    "bsmp.name_self"          => "You",                     # own row, no party name
    "bsmp.name_player"        => "Player",                  # remote with no nickname
    "bsmp.location_unknown"   => "?",
    # --- sync / progress overlays ---
    "bsmp.connect_caption"    => "Connecting...",
    "bsmp.sync_caption"       => "Syncing world...",
    "bsmp.save_transfer"      => "Transferring save...",
    # --- session failures (native RGSS message box, safe on title and in battle) ---
    "bsmp.notice_kicked" => "The host removed you from this session.\nYou cannot rejoin it until the host creates a new lobby.",
    "bsmp.notice_host_left" => "The host left. The co-op session has ended.",
    "bsmp.notice_join_failed" => "Could not join the lobby.\nCheck your Steam connection and ask the host for a new invitation.",
    "bsmp.notice_create_failed" => "Could not create a lobby.\nCheck your Steam connection and try again.",
    "bsmp.notice_timeout" => "The host did not respond in time.\nCheck that both players are running the same BSMP version, then try again.",
    "bsmp.notice_protocol" => "Your network protocol is incompatible with the host.\nUse BSMP releases with the same protocol version.",
    "bsmp.notice_protocols" => "Your protocol: %s\nHost protocol: %s",
    "bsmp.notice_versions" => "Your BSMP: %s\nHost BSMP: %s",
    "bsmp.notice_version_difference" => "BSMP versions differ (you: %s, peer: %s). Both use protocol %s; connection accepted.",
    "bsmp.notice_content_difference" => "Warning: game or mod files differ from player %s. Strict content check is off; connection accepted. Desyncs are possible.",
    "bsmp.notice_content_unverified" => "Warning: game or mod files could not be checked with player %s. Strict content check is off; connection accepted.",
    "bsmp.notice_content_files" => "File differences with player %s: %d.",
    "bsmp.notice_content_changed" => "Different content: %s",
    "bsmp.notice_content_missing_local" => "Missing on your side: %s",
    "bsmp.notice_content_missing_peer" => "Missing on the other player's side: %s",
    "bsmp.notice_content_more" => "...and %d more file differences.",
    "bsmp.notice_game" => "You and the host are running different game editions.\nUse the same game edition to play together.",
    "bsmp.notice_content" => "Your game/mod files differ from the host's or could not be checked.\nCheck that both players use the same game and mods.",
    "bsmp.notice_rejected" => "The host rejected the connection.",
    "bsmp.notice_reason" => "Reason: %s",
    "bsmp.connection_host" => "Host",
    "bsmp.connection_more" => "+%d players",
    "bsmp.chat_title" => "Lobby chat",
    "bsmp.chat_hint" => "Enter: send   Esc: close   PgUp/PgDn: history",
    # --- co-op gates / turns ---
    "bsmp.ready_gate_wait"    => "Waiting for party  %d/%d", # here / needed
    "bsmp.vote_progress"      => "Votes: %d/%d",
    "bsmp.vote_wait"          => "Waiting for votes: %d/%d",
    "bsmp.vote_tie_choose"    => "Tie: choose a leading answer",
    "bsmp.vote_tie_wait"      => "Tie: waiting for the scene leader",
    "bsmp.vote_result"        => "Voting result",
    "bsmp.story_wait"         => "Waiting for party: %d/%d",
    "bsmp.story_wait_author"  => "Waiting for the scene leader...",
    "bsmp.event_lock_wait"    => "Waiting for another interaction...  Cancel: Esc",
    "bsmp.event_lock_consensus" => "This shared choice needs event locks disabled before joining the lobby.",
    "bsmp.battle_wait_others" => "Waiting for other players...",
    "bsmp.your_turn"          => "Your turn",
    # --- players menu overlay (players_menu.rb) ---
    "bsmp.menu_teleport"      => "Teleport to",
    "bsmp.menu_kick"          => "Kick",
    "bsmp.menu_cancel"        => "Cancel",
    "bsmp.menu_close"         => "Close",
    "bsmp.menu_you"           => "(you)",
    # --- menu descriptions ---
    "bsmp.help_host" => "Create a lobby with the settings below. This leaves your current session.",
    "bsmp.help_close_lobby" => "Close the lobby for everyone. Removed players can join a new lobby.",
    "bsmp.help_leave" => "Disconnect from the current co-op session.",
    "bsmp.help_players" => "View players and their locations. Select a player to see available actions.",
    "bsmp.help_teleport" => "Move to this player's current location. Unavailable during battle.",
    "bsmp.help_kick" => "Remove this player and block rejoining until you close this lobby.",
    "bsmp.help_lobby_type" => "Visibility of the next lobby you create. Does not change an open lobby.",
    "bsmp.help_check_game" => "Reject new connections from players using a different game edition.",
    "bsmp.help_check_data_hash" => "Reject connections if game/mod files differ or cannot be checked. When off, show a warning and allow joining.",
    "bsmp.help_max_players" => "Player limit for the next lobby you create, including the host.",
    "bsmp.help_battle_input_timeout_frames" => "Time to choose a guest's battle command before the host acts automatically.",
    "bsmp.help_battle_watchdog_frames" => "Return to the map if the host stops sending battle updates this long. Zero disables this.",
    "bsmp.help_battle_dedup" => "Skip scripted battles your group has already won when your scene reaches them later.",
    "bsmp.help_roster_mode" => "Hold the roster key to view players, or press it to show and hide the list.",
    "bsmp.help_event_locks" => "Coordinate conflicting interactions. Set before joining; the host's choice applies to everyone.",
    "bsmp.help_debug" => "Include additional co-op diagnostics in the log.",
    "bsmp.help_debug_packets" => "Log individual network packets. Produces a large amount of diagnostic output.",
    "bsmp.help_log_to_file" => "Also save log output to bsmp-log.txt for later review.",
    "bsmp.trace_events" => "Record event walkthrough",
    "bsmp.trace_status" => "Show walkthrough recording",
    "bsmp.trace_on" => "Event walkthrough recording is ON. Folder:",
    "bsmp.trace_off" => "Event walkthrough recording is OFF. Last folder, if any:",
    "bsmp.trace_error" => "Event walkthrough recording stopped:\n%s",
    "bsmp.trace_marks" => "Scene markers: %d",
    "bsmp.help_event_trace" => "Record events, choices, transfers and flag changes to bsmp-traces. Works in solo. Use the log marker key (default F7) to mark a scene.",
    "bsmp.help_trace_status" => "Show whether recording is active and the folder to share after your walkthrough.",
    "bsmp.help_mark_log" => "Mark this moment in the debug log and active walkthrough recording (default F7).",
    "bsmp.help_world_sync_mode" => "WHITELIST shares selected progress; BLACKLIST shares more world state. Both exclude personal data.",
    "bsmp.help_show_status_plate" => "Show your co-op role and the number of connected players on screen.",
    "bsmp.help_status_plate_x" => "Horizontal position of the status panel: 0% is left, 100% is right.",
    "bsmp.help_status_plate_y" => "Vertical position of the status panel: 0% is top, 100% is bottom.",
    "bsmp.help_status" => "Show your current co-op role and the number of connected players.",
  }

  # Register every default up front so dump_template can enumerate the keys.
  STRINGS.each { |key, default| ModLoader::I18n.define(key, default) }

  # Look up a display string in the current language. Falls back to the English
  # default registered with ModLoader::I18n.
  def self.t(key)
    ModLoader::I18n[key]
  end
end
