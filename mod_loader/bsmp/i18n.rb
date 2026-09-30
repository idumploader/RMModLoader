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
    "bsmp.sync_caption"       => "Syncing game, please wait...",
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
    "bsmp.notice_game" => "You and the host are running different game editions.\nUse the same game edition to play together.",
    "bsmp.notice_content" => "Your game data does not match the host's.\nCheck that both players use the same game and mods.",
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
  }

  # Register every default up front so dump_template can enumerate the keys.
  STRINGS.each { |key, default| ModLoader::I18n.define(key, default) }

  # Look up a display string in the current language. Falls back to the English
  # default registered with ModLoader::I18n.
  def self.t(key)
    ModLoader::I18n[key]
  end
end
