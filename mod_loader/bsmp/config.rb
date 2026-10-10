#==============================================================================
# BSMP Config — game-specific shared/personal state, event groups, gates and balance.
# Bootstrap checks SteamAPI before loading this file and the other BSMP modules.
# This file only extends Config; dependency order is declared in Bootstrap.
# Protocol constants and runtime preferences live in Protocol and Settings.
#==============================================================================

module BSMP
  module Config
    DEBUG = false

    # --- Host-driven mobs ---
    # The host re-broadcasts the positions of all moving events on its current map
    # every this many frames; guests on that map glide their copies to match. Small
    # = smoother but chattier (zlib + "only movers" keep it cheap).
    MOB_SYNC_INTERVAL = 4
    # Tiles of position error before a guest hard-snaps a mob instead of gliding
    # (teleport, map seam, first sync). Mirrors the remote-player SNAP_DISTANCE.
    MOB_SNAP_DISTANCE = 3

    # --- co-op battle ---
    # The host re-broadcasts its troop's battler state (HP/MP/ATB) every this many
    # frames so a guest's mute battle scene mirrors it. Enemy HP barely changes
    # between hits, so this is mostly about how smoothly the ATB gauges step.
    BATTLE_SYNC_INTERVAL = 4

    # Combined party. Every this many frames each player re-broadcasts its
    # OWN battle actors (BATTLE_ACTOR) so every peer can build/refresh a render proxy of
    # everyone else — periodic so a player who joins mid-battle catches up within this
    # window. Lower frequency than BATTLE_SYNC: identity/params barely change, the live
    # HP/MP/ATB rides BATTLE_PARTY_SYNC instead.
    BATTLE_ROSTER_INTERVAL = 30

    # Auto-rejoin (shared-battle guarantee). The co-op battle is global — nobody should
    # be running around the map while a fight is live. So the host re-announces its live
    # battle (re-broadcasts BATTLE_START) every this many frames. Any peer that's on the
    # map and NOT already in the battle (a fresh joiner, a guest that F12-reset and
    # reloaded its save, or one the watchdog bailed) picks it up and gets pulled back in.
    # A peer already a mute client ignores it (on_battle_start early-returns). Slow: this
    # is a recovery net, not a hot path — ~1s is fine.
    BATTLE_REANNOUNCE_INTERVAL = 60

    # Heartbeat watchdog: a mute guest that hasn't received ANY battle state from the
    # host for this many of its own frames assumes the host's battle is over / lost and
    # bails to the map. Catches a BATTLE_END missed during an F12 reset (the guest
    # re-enters a battle the host already left) or any desync. The host streams during
    # waits too (update_for_wait), so normal emerge / charge / animation pauses never
    # starve the guest — only the host genuinely leaving its battle does. Generous so a
    # brief host window-defocus (RGSS pauses unfocused) doesn't wrongly kick the guest.
    BATTLE_STARVE_FRAMES = 300

    # Remote-turn input: frames the host waits for a guest's command before
    # auto-resolving its turn (a plain attack), so an AFK/silent guest never hangs the
    # fight. A true disconnect is caught at once (no owner), independent of this. Doubles
    # as the guest's on-screen turn-timer length. ~2 min @ 60fps; overridable in settings.
    BATTLE_INPUT_TIMEOUT = 7200

    # --- Shared world state (live sync) ---
    # Which switches / variables count as "shared progression" and sync live as
    # facts. self-switches are ALWAYS shared (no list). Start empty and grow as the
    # real flags are identified. Ranges are inclusive Ruby Ranges.
    SHARED_SWITCH_RANGES   = [
      # Bonfires (System/Switches.txt 101-172, ~36 of them). Odd 101-171 =
      # "<place> 篝火" (discovered/lit), even 102-172 = "<place> 篝火可用" (available to
      # fast-travel). Set by GLOBAL ControlSwitches — on the map when the bonfire is
      # reached (odd) and by CE503's story batch (even) — NOT a self-switch. The scout
      # mis-flagged this block as "derived UI / real state is a self-switch / local";
      # it is real shared world progress, so a bonfire one peer lights shows for all.
      (101..172),
      # Roaming invasions (System/Switches.txt 401-404, 441-450). Odd/appear =
      # "<boss> 出没/出现/入侵" (Albert 401, Liz 403, Crying Angel 441, Thought-projection
      # 443 +狂暴 frenzy 444, Rain-bride 445, Deep-sea-fear 447, Death-omen 449); even =
      # "<boss> 消灭/击破" (defeated record). Set by GLOBAL ControlSwitches: armed on the
      # boss's map (Map341->441, Map080->401, ...) and cleared at any bonfire by CE5/CE10;
      # the kill flag (402/442/...) is set in the on-map win branch (443/444 has no kill
      # flag — CE9 toggles it). NOT a self-switch. The appear switch gates whether the
      # invader SPAWNS at all, so an unshared roll means the invader shows for one peer
      # only (MOB_ERASE can't sync a mob that never spawned) — the scout mis-flagged this
      # as local. Sharing makes the invader spawn AND die for everyone; a bonfire rest
      # clears it world-wide (consistent shared-world reset).
      (401..404), (441..450),
    ]
    # Permanent NPC-removal world facts. BS2 gives each killable covenant NPC a named
    # switch block (System/Switches.txt 501-576): 誓约 (covenant) / 誓约解放 (covenant
    # release, transient) / 监禁 (imprisoned, "rape" route) / 杀害 (killed, "kill" route).
    # The 监禁/杀害 (and Gautier's 自杀 suicide) switches are set ON for good when the NPC is
    # removed and GATE whether the NPC still appears — verified manually: Evanora's presence
    # follows 杀害 534, NOT the covenant gate 531 (which does nothing to her presence). Sync
    # them so a killed/imprisoned NPC stays gone for every peer (live + world snapshot). The
    # 誓约/誓约解放 covenant gates are NOT here (they toggle during normal covenant play;
    # covenant rank already syncs via var 110). Switches with no kill set-site in this build
    # simply never fire, so listing the full roster is harmless and future-proof.
    SHARED_SWITCH_IDS      = [
      # --- World/story flags (non-kill) ---
      37,             # Map092 Guardian encounter completed (win or defeat)
      39, 51,         # Tindalos encountered / Rose's warning heard (Map108 EV001)
      56,             # Map092 EV086 distortion scene completed
      20,             # "时间重叠开启" — Map358 time-overlap beacon ON/OFF (CE55).
                      # Gates the map's "special items" event pages, so the toggle
                      # state must agree for everyone. CE55's set_tone/fog/noise are
                      # caller-only screen FX and stay local (cosmetic desync only).
      26,             # "猎犬出现" — the hound spawn. CE55 sets it ON when the beacon
                      # oscillation hits max (var48 == 10). Only the peer that toggles
                      # the device runs CE55, so although var48 (shared) reaches 10 on
                      # everyone, the "==10 -> switch 26 ON" line runs on the toggler
                      # alone; without sharing it the others keep var48=10 but never
                      # spawn the hound. Same world-spawn class as the kill flags below.
      # --- NPC kill/imprison flags ---
      502,            # Meiko: killed
      504, 521,       # Scarlett: killed, imprisoned
      509, 519,       # Nancy: killed, imprisoned
      512, 520,       # Ein: killed, imprisoned
      522, 514, 513,  # Gautier: killed, imprisoned, suicide
      517, 518,       # Klein: killed, imprisoned
      526, 525,       # Celia: killed, imprisoned
      530, 529,       # Vera: killed, imprisoned
      534, 533,       # Evanora: killed, imprisoned
      538, 537,       # Nog: killed, imprisoned
      542, 541,       # Becky: killed, imprisoned
      546, 545,       # Papel: killed, imprisoned
      550, 549,       # Doris: killed, imprisoned
      554, 553,       # Nadia: killed, imprisoned
      560, 559,       # Tamira: killed, imprisoned
      564, 563,       # Gertrude: killed, imprisoned
      568, 567,       # Duska: killed, imprisoned
      572, 571,       # Hecate: killed, imprisoned
      576, 575,       # Mary: killed, imprisoned

      # === Scout pass — world-progress flags (high-confidence). See
      # docs/bsmp-coop-sync-scout-report.md §1. Boss-defeat flags follow the same
      # init-clear / set-on-defeat pattern as the kill roster above. ===
      # -- Cross-map story gates --
      60,             # 花海守护者击破 — Flower-sea Guardian defeated
      64,             # 花海帐篷内信息获取 — tent info obtained
      73,             # 解救小女孩 — rescued the little girl
      75,             # 小女孩死亡 — little girl died
      80,             # 咒缚之渊兽击破 — Cursed-abyss Beast defeated
      88,             # 异色结晶石信息获取 — crystal-stone info obtained
      89,             # 异色结晶石解密成功 — crystal puzzle solved (cross-map read)
      68,             # 扭曲花海意志击破 — twisted-flower-sea will defeated (cross-map -> Map112)
      82, 83,         # 艾因委托 开启/达成 — Ain commission opened / done
      86,             # 击杀古代异鱼 — ancient fish killed (cross-map read -> Map126)
      # -- Flower-sea (花海) "find the girl" arc: progress 1/2/3 unlock the passage and
      # the boss pedestal. 63 is CROSS-MAP: set in Map072 but gates the Map111 boss
      # event 13 (appears on 63, despawns on the already-shared kill flag 60). --
      54,             # 花海封锁解除 — flower-sea blockade lifted (passage opens)
      61, 62, 63,     # 花海进度1/2/3 — found-the-girl progress (63 gates Map111 boss)
      72,             # 花海深处解锁 — flower-sea depths unlocked
      # -- Ferry dock unlocks: 90-96 are the PERSISTENT "dock discovered" state. CE88
      # builds the ferry menu by reading `if Switch[9N] ON -> grant that dock's travel
      # key-item` (CE87 then offers those destinations). Set ON on first discovery (dock
      # event Page 0); only flipped OFF for a split-second while standing AT that dock's
      # own menu, then restored ON in the SAME event (both Yes/No branches) -> net durable.
      # (Earlier wrongly dropped as "transient" off a misread of that OFF blip.) --
      90, 91, 92, 93, 94, 95, 96,  # 乘船点: Freud/Cathedral/Tavern/NewEmerald-E/Nancy/Joliet/Bridge-E
      # -- Bosses / story / area unlocks (mid block) --
      306,            # 索斯塞拉击破 — Sothsera defeated
      318,            # 斯科尔神父击破 — Father Skor defeated
      322, 323, 324,  # 伊瓦诺拉: apprentice / final trial / trial passed
      348,            # 湖之主击破 — Lake Lord defeated
      373,            # 汲魂树击破 — Soul-Draining Tree defeated
      378,            # 贪婪金银蛇戒指获得 — greed ring obtained (special item shown)
      379,            # 仓库篝火点绳梯开启 — warehouse rope-ladder opened
      393,            # 鱼头马击破 — Fish-Horse-Head defeated
      396,            # 娜蒂雅解密卷轴 — Nadia scroll (cross-map; sibling of var272)
      338, 342,       # 薇拉死亡 / 薇拉存活 — Vera dead / alive (NPC fate pair, cross-map)
      339, 340,       # Grau escape encounter complete / first defeat (Map323 autorun pages)
      341,            # 村庄教堂门开启 — village church door (cross-map geometry)
      394, 395,       # V1结局达成 / 南希未得救收尾 — V1 ending / Nancy-not-saved ending
      556,            # 塔米拉合作1 — Tamira cooperation 1 (quest gate)
      # -- NG+ / unlocks / passages / doors --
      1004,           # 多周目开启 — NG+ unlocked
      1085,           # 联动职业解锁 — collab class unlocked
      1041, 1042, 1043, 1044, 1045,  # area passages (W/E/S, Qicheng-E-down, port)
      1081, 1082, 1083,              # warehouse gate / Blackhat HQ gate / pursuit
      # -- Boss-defeat / story-route flags --
      1097,           # 漆黑之兽击破 — Black Beast defeated
      1110,           # 贪食龙全灭 — Gluttony Dragon annihilated
      1116, 1117,     # 列车长 / 费提克 — Conductor / Fetik defeated
      1123,           # 小矮人死亡 — dwarf death
      1125, 1127, 1188,  # 贪婪乌鸦 / 鸦人 / 土拨鼠 defeated (1124 REMOVED: per-encounter respawn toggle, ON re-arm in parallel page)
      1130,           # 异变之源消灭 — source-of-mutation destroyed
      # 1138 坠落之屋剧情结束 REMOVED: transient "cutscene playing" toggle (~40 ON / ~20 OFF)
      1149,           # 骸之狩猎者击破 — Bone Hunter defeated
      1150, 1151,     # 狂化屠夫1/2击破 — Berserk Butchers defeated
      1152,           # 地道钥匙出现 — tunnel key appears
      1157,           # 教堂门魔物击破 — church-door monster defeated
      1164,           # 希莉娅魔兽化击破 — Celia beast-form defeated
      1165, 1166,     # 格劳杀害 / 魔兽化击破 — Grau killed / beast-form defeated
      1167,           # 希莉娅救赎失败 — Celia redemption FAILED
      1168,           # 格劳对话完毕 — Grau dialogue done
      1175,           # 芒奇金首领击破 — Munchkin King defeated
      1176,           # 湖港镇船修复 — lake-port boat repaired
      # 1187 多萝西回忆剧情结束 REMOVED: cutscene step state-machine (~100 toggles in Map450)
      1189, 1190,     # 胆小兔击破 / 门开启 — Timid Rabbit defeated / door open
      1192,           # moko商人杀害 — Moko merchant killed
      1194,           # 多萝西监禁事件 — Dorothy imprisonment (cross-map NPC fate)
      1218, 1219,     # 地下新入口开启 / 警笛头击破 — underground entrance / Siren Head
      1236,           # 受诅咒蛙击破 — Cursed Frog defeated
      1409, 1411, 1408,     # 稻草人击破 / 奇特南戈城演出结束 — Scarecrow / Kitenango cutscene / Scarecrow (Dorothy killed, left to other region)
      1410,           # 魔化稻草人 — demonized scarecrow defeat-state (must agree)
      1412,           # 杀害 — Celia killed (cross-map NPC death)
      1436,           # 黑色扭曲击破 — black-distortion defeated (cross-map)
      1413, 1415, 1416, 1430,  # 希莉娅支线: open / complete / redemption success / line open
      1417, 1418, 1419, 1420,  # 圣堂支线: scene1 / scene2 / all-cleared / scene3
      1431, 1432,     # 真父亲离开 / 父亲死亡 — true father leaves / father death
      1433,           # 坠落之屋任务开启 — Fallen-House quest opened
      1437,           # 黑渊之骸击破 — Black-Abyss Husk defeated
      # -- Bonfires --
      1438, 1442, 1443, 1444,  # 黑渊 / 坠落之屋 / 废镇西 / 地下入口 篝火 (bonfires)
    ]
    SHARED_VARIABLE_RANGES = []
    # Covenant rank (world progress): leveling at the covenant NPC (CE909) does
    # var += 1 after paying souls. Sharing the rank var syncs the rank to everyone
    # while only the initiator pays / keeps the personal token. var 110 = Evanora's
    # covenant (Map242). Add other covenant NPCs' rank vars here as identified.
    SHARED_VARIABLE_IDS    = [
      102,    # Covenant lvl: Umeko
      104,    # Covenant lvl: Scarlett
      107,    # Covenant lvl: Klein [Dorothea]
      105,    # Covenant lvl: Nancy
      106,    # Covenant lvl: Ain
      108,    # Covenant lvl: Celia [Tamira, Mary, ...]
      109,    # Covenant lvl: Vera
      110,    # Covenant lvl: Evanora
      112,    # Covenant lvl: Betcy
      111,    # Covenant lvl: Nog
      114,    # Covenant lvl: Isabella
      115,    # Covenant lvl: Gertruda

      # --- Story / world-progress counters (absolute or monotonic) ---
      48,     # "星炬波动计数" — time-overlap beacon oscillation counter; CE55 does
              #  v48 += 1 on each activation. Broadcast carries the absolute value,
              #  so peers converge without double-counting the increment.
      272,    # "娜蒂雅演出1" — Map358: set to 1 on the fish-boss win (IfWin), then 2
              #  after the rope-ladder scene; gates the rope. Absolute set.

      # === Scout pass — idempotent absolute story/scene/sidequest stage markers (same
      # shape as var272). See docs/bsmp-coop-sync-scout-report.md §3. ===
      36,     # ☆主线流程 — main-story progress (central counter, gates NPC dialogue)
      59,     # ☆世界探索进度 — world-exploration progress
      56,     # Map092 Guardian arrival stage; region gate / EV001 autorun
      78, 79, 80,       # 克莱因演出 2-4 — Klein scenes (pure abs sets). 77 REMOVED:
                        #  live cutscene step-sequencer (+= interleaved with animation) -> LOCAL
      82, 84, 85, 86,   # 南希演出 1 / 2 / 3 / 2.5 — Nancy scenes
      88, 89,           # 艾因演出 1 / 2 — Ain scenes
      91,     # 绯红暴君状态 — Crimson Tyrant state
      92,     # 楼演出进度1 — tower scene progress 1
      93,     # 萨卡班甲鱼演出 — Sacaban-fish scene
      99,     # 圣心教堂boss演出1 — Sacred-Heart boss scene 1
      # 100 灼热之触召唤演出 REMOVED: live summon-cutscene step counter (Map221) -> LOCAL
      210,    # 索斯赛拉finale — Sothothera finale
      215,    # 魔女之家演出1 — Witch's House scene 1
      217, 218, 219, 220,  # 薇拉演出 2.5 / 1 / 2 / 3 — Vera scenes
      250,    # 试玩通关 — demo cleared
      266,    # 神秘学者支线 — occultist sidequest
      268,    # 灰猎犬小队支线 — Greyhound-Squad sidequest (VERIFIED: each += gated by
              #  SelfSwitch[D] -> single-fire global, abs converges; safe)
      270,    # 海神封印支线 — Sea-God Seal sidequest (VERIFIED: += behind SelfSwitch[D] one-shot)
      271,    # 鱼头马演出 — Fish-head Horse scene
      273,    # 卧底支线 — undercover sidequest
      274,    # 花庭传送解锁 — Flower-Court teleport unlock
      276,    # 教堂神职人员剧情 — cathedral cleric story
      277,    # 塔米拉开启海德拉 — Tamira opens Hydra
      281, 282,         # 葛特露演出 1 / 2 — Gertruda scenes
      # 286 贪食龙进度 REMOVED: real-time chase/AI state (siblings 285/287 local); the
      #  durable kill is switch 1110 (already shared). Owner-authority fix -> task #31
      289,    # 贪婪与毁灭支线 — Greed & Destruction sidequest
      290,    # 最后幸存者支线 — Last Survivor sidequest
      297,    # 伊瓦诺拉刺杀血迹 — Evanora assassination bloodstain
      298,    # 礼拜堂沉睡演出 — chapel sleeping scene
      299,    # 伊瓦诺拉浇花 — Evanora watering flowers
      1401,   # 八音盒支线进度 — Music-Box sidequest progress
      1402,   # Map053 boss-path progress — SEQUENTIAL counter, += inside Player-Touch
              #  cutscenes (EV047 etc.); the boss path opens at >= 8. Safe to share: linear
              #  (each step gated by a `>= N` page) and one-shot via the var itself (the
              #  increment page deactivates once the count crosses), so the absolute broadcast
              #  converges with no double / lost count. CAVEAT: the += lives inside a cutscene,
              #  so a peer that didn't physically trigger it gets the PROGRESS but not the
              #  VISUAL (and can't re-trigger once the value syncs). Playing the scene for
              #  everyone is a separate planned feature — shared map-event mirror, task #37.
      1404,   # 圣域支线进度 — Sanctuary sidequest progress
      1031,   # 商店进度 — shop progress (VERIFIED: absolute-SET state 1-6, cross-map read; not a counter despite the name)
      203,    # 船送点数量 — ferry dock COUNT. CE87 gates the whole ferry on `203 < 2`
              #  ("no new dock"), so the guest must have it or they're locked out even
              #  with docks 90-96 shared. It's a +=1 counter (split risk) but converges in
              #  practice; the real unlock authority is switches 90-96, this is just the gate.
    ]

    # --- Per-peer PERSONAL state (never shared) ---
    # Switches / variables private to each player that the world snapshot must NEVER copy,
    # in EITHER sync mode. This is the safety blacklist: even the share-everything
    # (:blacklist) mode honours it, so a full re-sync can't clobber a guest's own state.
    # Seed sparingly — only genuinely per-peer state.
    #   var 14 = current character (party-leader actor id; written by the Map180 switch and
    #            by ControlVariables game-data "party member 0"). The host's 14 would else
    #            overwrite the guest's, so level-up (CE92 levels actor[var14]) and every
    #            "current character" CE would target the WRONG actor.
    PERSONAL_VARIABLE_IDS    = [
      14,                 # current character (party leader actor id)
      1, 2, 3,            # respawn point X / Y / MapID — CE3 writes on bonfire rest, CE12
                          #  reads on death. Per-peer; bs2_bonfire_respawn.rb owns the join-time align
                          #  (host's point via a snapshot extra). Blacklist must NOT copy the
                          #  host's onto the guest or BonfireRespawn's personal respawn is defeated.
    ]
    PERSONAL_VARIABLE_RANGES = []
    PERSONAL_SWITCH_IDS      = [
      4,                  # 魂在该地图 — where YOUR soul dropped (per-player death marker)
      18,                 # 状态显示 — per-player UI status-display toggle
      901, 902, 903, 904, 905, 906, 907, 908,  # NPC battle-assist "ally present" flags --
                          #  ChangePartyMember only ran on one peer; LOCAL until a party-
                          #  composition sync exists
      1050, 1051, 1052,   # shop-open UI lock (transient, per-player)
    ]
    PERSONAL_SWITCH_RANGES   = []

    # --- Trade exclusions ---
    # Inventory identities: [type, database ID], 0=item, 1=weapon, 2=armor.
    # CE2 (bonfire rest) and CE12 (death) rebuild flask counts from variables
    # 4/5. Transferring these personal charges would export renewable copies.
    # Key items are excluded separately by Inventory.tradeable?.
    TRADE_ITEM_BLACKLIST = [
      [0, 2],             # Herbal flask: HP
      [0, 3],             # Herbal flask (M): MP
    ]

    # --- Co-op "local" common events ---
    # Common events whose item/gold gains must NOT be instanced to other peers via
    # the Loot broadcast (loot.rb) — they're personal Souls-style operations (Estus
    # refill on rest/death). Both sets run "local" (ChangeItems stays on the running
    # peer); the difference is who runs them:
    #   PERSONAL = only the acting peer runs it (CE 2 = bonfire rest).
    #   SHARED   = additionally mirrored so EVERY peer runs its own (CE 12 = death).
    # The mirror itself is wired separately; this list only governs loot locality.
    PERSONAL_COMMON_EVENT_IDS = [
      2,                  # Bonfire rest (Estus refill)
      # Map108 "Veronika" merchant — soul/material -> gear crafting. Each player
      # spends their OWN souls/materials and must keep their OWN result; the gear
      # grant (ChangeWeapons/Armor/Items, command 126-128) would otherwise instance
      # to every peer via the loot broadcast. Her "buy" options (CE 84/85) use
      # ShopProcessing instead, which is already personal, so they're not listed.
      510, 511, 512,      # Smelt special soul -> weapon / armor / accessory
      540,                # Recycle space-time shards -> items
      87,                 # Ferry ("Переправа"). Builds a throwaway key-item menu: CE88
                          # (called from here) grants one transient destination ticket
                          # (items 525-534) per unlocked dock so SelectKeyItem can list
                          # them, then this CE removes 525-531 again at the end. Those
                          # +1 grants would loot-broadcast and pile up on the OTHER peers
                          # (who never run the matching cleanup), making the normally
                          # invisible service items appear in their bags. Local CE88
                          # inherits the flag (loot.rb command_117), so both ends stay
                          # per-peer. Pure transient bookkeeping -> never a shared grant.
    ]
    SHARED_COMMON_EVENT_IDS   = [
      12,  # Death
    ]

    # Loot granted directly by these map events belongs only to the acting peer,
    # including explicit common events called from them. No shared chest claim.
    PERSONAL_LOOT_MAP_EVENTS = {
      2 => (2..11).to_a,  # Character selection: each player receives their own kit.
    }

    # --- Co-op shared story cutscenes (watched by EVERY peer, not only the owner) ---
    # By default a guest does NOT run an autorun/parallel page gated on a synced flag:
    # the map owner runs it once and the result flags sync (see world_events.rb). That is right
    # for world-progression logic (spawns, counters, battles) but wrong for a STORY
    # cutscene everyone present should watch. Listing an event here (a) lets guests run
    # its autorun too and (b) keeps that event's self-switch latch LOCAL (per-peer), so
    # the first viewer finishing doesn't flip the others' page past the scene before
    # they see it. ONLY for IDEMPOTENT scenes — dialogue, local transfer, absolute flag
    # sets — never loot / battle / relative counters (those would double up).
    # { map_id => [event_id, ...] }
    SHARED_CUTSCENE_EVENTS = {
      358 => [22],   # post-fish "rope ladder" dialogue (Nadia): autorun on var272>=1,
                     #  sets var272=2 + self-switch A. Pure idempotent story beat.
    }

    # Experimental single-writer story runs: [map, event, zero-based page].
    # These are independent entry points, not a list of every continuation.
    # Explicit common events and automatically selected autoruns inherit the run.
    # Keep the later intro pages as entry points for starts outside the full chain.
    STORY_INTERPRETER_PAGES = [[92, 1, 0], [92, 1, 1], [93, 48, 1], [169, 5, 0], [108, 1, 0], [108, 1, 1], [108, 1, 2]]

    # Automatic continuation: after a transfer, the first active map autorun in
    # engine event order; otherwise, the current autorun page of the same event.
    # Only the story author selects it. No active autorun ends the sequence.
    # Overrides: [map, event] picks that event's active autorun; nil ends the run.
    # Use overrides when the first autorun is unrelated or a same-map scene
    # switches to another event. Continuations need not be separate entry points.
    STORY_CONTINUATIONS = {
      [108, 1, 2] => nil
    }

    STORY_VOTE_RESULT_SECONDS = 1.5

    # --- Per-map-event switch-broadcast filter (ControlSwitches command_121) ---
    # Some MAP events toggle a SHARED switch in a way that is partly world progress and
    # partly per-player. The ferry docks are the case: switch 90-96 ON = "dock discovered"
    # (world, must sync), but the dock event also flips it OFF for a split-second while you
    # stand AT that dock (so its own menu, CE88, omits "travel to where I am") then ON again.
    # That transient OFF is per-player and must NOT leak. We can't bracket the map event
    # (its OFF is the page's first command), so we filter at command_121 by (map, event).
    #   :on_only -> broadcast the ON write (carries the discovery), keep OFF local. The ON
    #     also delivers discovery to a peer who never ran the event's Page 0 (its self-switch
    #     synced and flipped them to the menu page). NG+ clears docks via CE18's mass reset,
    #     NOT these events, so the reset OFF still propagates.
    #   :local   -> keep BOTH directions local (a fully per-player switch write). For future.
    # The local set still happens; only the network broadcast is filtered.
    # { map_id => [[event_id, mode], ...] }
    PERSONAL_MAP_EVENTS = {
      80  => [[197, :on_only]],  # ferry dock: New-Emerald East (switch 93)
      82  => [[153, :on_only]],  # ferry dock: Cathedral (switch 91)
      83  => [[20,  :on_only]],  # ferry dock: Freud commercial (switch 90)
      85  => [[55,  :on_only]],  # ferry dock: Tavern (switch 92)
      92  => [[103, :on_only]],  # ferry dock: Emerald-bridge East (switch 96)
      137 => [[22,  :on_only]],  # ferry dock: Joliet port (switch 95)
      210 => [[2,   :on_only]],  # ferry dock: Nancy hideout (switch 94)
    }

    # --- Co-op double-battle sibling groups (cache-by-origin dedup) ---
    # The dedup keys a won battle by its triggering event's (map, event_id). That covers
    # the common case (one cutscene event, slow reader re-reaches its own command_301).
    # It does NOT cover several DIFFERENT events that are copies of the SAME battle placed
    # side by side (e.g. Map54 has three identical scarecrow-fight events on one path): a
    # win on event 10 wouldn't skip a peer standing on event 43. List such copies here as
    # one group; a win on ANY member is cached for ALL members, so the others skip too.
    # ONLY group events that are genuinely the SAME one-shot battle (same troop, shared
    # win-switch) — never distinct fights that merely reuse a troop. { map_id => [[ev,...]] }
    BATTLE_EVENT_GROUPS = {
      # 54 => [[10, 43, 51]],  # Map54: three adjacent scarecrow-fight copies (troop 716)
    }

    # --- Co-op battle scaling ---
    # Enemies scale with the number of PLAYERS in the fight (1 = no scaling). co-op
    # battles are global, so "players" = lobby size; the value is stable for the whole
    # fight and identical on every peer (synced roster), so enemy stats agree.
    # factor = 1 + (players - 1) * rate. The ATB action economy is the main axis — a
    # bigger party simply gets more turns — so enemy SPEED (ATB charge rate) is the
    # primary lever; HP is a secondary "longer fight" knob. Set a rate to 0 to disable
    # that lever. Tune freely in playtest; both are pure multipliers.
    BATTLE_SCALE_SPEED_PER_PLAYER = 0.5  # +50% enemy ATB charge per extra player
    BATTLE_SCALE_HP_PER_PLAYER    = 0.25 # +25% enemy max HP per extra player

    # --- Named consensus gates: map => { stable_name => options } ---
    # Exactly one address: :events (one event or sibling entrances), :region
    # (1..63), or :tiles ([[x,y], ...]). Spatial gates only gather before a step;
    # their autorun scene is a separate STORY_INTERPRETER_PAGES entry.
    # :page, :story and :choice apply only to :events.
    # :page defaults to all action/touch pages; all indices start at zero.
    # :story defaults to true: run one shared scene after gathering the party.
    # :choice => {:menu => N, :branch => M} gates that original choice branch;
    # N counts every Show Choices command on the page, including hidden menus.
    # :predicate => proc { |context| ... } is evaluated once by the host for a
    # pending gathering. context contains :map plus :event/:page/:choice for
    # events, or destination :x/:y/:region for spatial gates.
    # False bypasses this profile. Predicates must be read-only and must not yield.
    # :autorun => true requires an explicit :page and story=true, with no choice
    # or predicate. Each peer enters on its own page condition; waiting cannot be
    # cancelled. This replaces AUTORUN_START only for that independent entry.
    READY_GATES = {
      2 => {
        :character_selected => { :events => [1], :page => 2, :autorun => true }
      },
      92 => {
        :origin_keeper => { :region => 1,
          :predicate => proc { |context| $game_variables[56] == 0 && !$game_switches[37] } },
        :rose_distortion => { :events => [86], :page => 0 }
      },
      80 => {
        :klein_intro => { :events => [99, 100, 123, 124, 125, 126], :page => 0 }
      },
      85 => {
        :nancy_intro => { :events => [47, 57], :page => 0 }
      },
      108 => {
        # Editor page 4: this opening warning sets S51 and exits the event.
        :rose_tindalos_warning => { :events => [1], :page => 3,
          :predicate => proc { |context| $game_switches[39] && !$game_switches[51] } },
        :rose_covenant => { :events => [1], :page => 3,
          :choice => { :menu => 1, :branch => 1 } }
      },
      10  => { :boss => { :events => [11] } },
      44  => { :celia => { :events => [35] } },
      54  => { :scarecrow => { :events => [32, 33, 34] } },
      88  => { :bok => { :events => [55] } },
      # This scene ends before the chase; the death sequence starts separately at EV48.
      93  => { :bridge => { :events => [43, 75, 76, 77, 78] } },
      111 => { :flower => { :events => [13] } },
      153 => { :klein => { :events => [15] } },
      181 => { :scarlet => { :events => [4, 5, 6] } },
      211 => {
        :erick => { :events => [63] },
        :socera => { :events => [43] }
      },
      214 => { :fish => { :events => [49] } },
      220 => { :horse => { :events => [31] } },
      221 => { :firedick => { :events => [25] } },
      238 => { :skeleton => { :events => [12] } },
      243 => { :evanora => { :events => [3] } },
      326 => { :grey => { :events => [12] } },
      # All three tiles enter Map323; EV12 autoruns until the boss is defeated.
      322 => { :grey_escape => { :events => [8, 9, 121], :page => 0,
        :predicate => proc { |context| !$game_switches[339] } } },
      344 => { :hydra => { :events => [31] } },
      393 => { :grey_second => { :events => [89] } },
      395 => { :manchkin => { :events => [9] } },
      404 => { :frog => { :events => [12] } }
    }

    # --- Consensus gate on irreversible dialogue choices ---
    # A Show Choices whose chosen option (after stripping \c[n] colour codes, matched
    # case-insensitively and EXACTLY — not as a substring) equals one of these words is
    # treated as a point of no return (an NPC kill). The acting player parks at a ready
    # gate until EVERY player has reached the SAME choice and confirmed it; a holdout
    # never arrives -> no kill, and the actor can press cancel (B) to back out. Exact
    # match keeps "Не убивать" / "Убить монстра" from tripping it; add wordings here as
    # found. Trailing punctuation (?, !, .) is ignored, so "Изнасиловать?" matches too.
    # Empty disables the feature. Kill (杀害) and rape/imprison (监禁) are both permanent.
    CHOICE_GATE_WORDS = ["убить", "убийство", "изнасиловать", "杀害", "杀", "kill"]

  end
end
