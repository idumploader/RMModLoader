# BSMP Protocol — fixed wire IDs, transport constants, packet dispatch and Packet.

$imported ||= {}
if not $imported["IDL-BSMP-Protocol"]
$imported["IDL-BSMP-Protocol"] = "1.0"

if defined?(BSMP)
module BSMP
  module Protocol
    MAJOR_VERSION = 1
    MINOR_VERSION = 0

    # Protocol compatibility (handshake). Same MAJOR is mandatory (breaking wire
    # changes bump it); a peer MINOR is accepted iff it falls in this range on BOTH
    # sides (mutual acceptance). Divergence inside the range is fine.
    ACCEPTED_MINOR_MIN = 0
    ACCEPTED_MINOR_MAX = 0

    # NB both game_title and the content hash are translation-sensitive: a translated
    # vs original copy of the SAME game differs in display strings but is structurally
    # identical (sync is by id), so it's co-op-compatible. The enforcement toggles for
    # both live in Settings (check_game / check_data_hash) so a menu can flip them; see
    # there for why the data-hash gate defaults off (BS2 patches $data_* at runtime).

    DEFAULT_SERVER_CHANNEL_ID = 0
    DEFAULT_SERVER_CLIENT_ID = 1

    # Steam ELobbyType (cast straight to ELobbyType by the native create_lobby
    # binding and handed to CreateLobby). Default visibility when hosting;
    # Settings.lobby_type defaults to LOBBY_ONLY_FRIENDS.
    LOBBY_PRIVATE      = 0   # invite-only, never listed
    LOBBY_FRIENDS_ONLY = 1   # friends/invitees see it; not in the public list
    LOBBY_PUBLIC       = 2   # friends + public lobby list
    LOBBY_INVISIBLE    = 3   # search-only, hidden from friends
    LOBBY_ONLY_FRIENDS = LOBBY_FRIENDS_ONLY   # was a stray 10 (out-of-range enum)

    LOBBY_CHAT_UPDATE_JOINED = 1

    CALL_RESULT_LOBBY_JOINED = 504
    CALL_RESULT_LOBBY_CREATED = 513

    CALLBACK_JOIN_REQUESTED = 333
    CALLBACK_LOBBY_ENTERED = 504
    CALLBACK_LOBBY_CHAT_UPDATE = 506

    SEND_FLAG_RELIABLE = 8

    # --- BSMP packet types (Reserved types for the core 0-2048) ---
    # Next available BSMP packet ID: 59. Update this comment when adding a packet.

    INVALID_PACKET = 0
    PLAYER_JOINED = 1
    # Format: "direction"
    PLAYER_MOVED = 2
    # Format: "x;y"
    PLAYER_CHANGED_POS = 3
    PLAYER_CHANGED_NICK = 4
    # Format: "speed"
    PLAYER_CHANGED_SPEED = 5
    # Format: "sprite_name;sprite_index;nickname"
    PLAYER_CHANGED_CHARACTER = 6
    # Format: "map_id;location_name"
    PLAYER_CHANGED_MAP = 7
    # Format: "horz_direction;vert_direction"
    PLAYER_MOVED_DIAG = 8
    PLAYER_LEAVED = 9

    # Unused
    SAVE_CONTENTS_PART = 10

    # Handshake / world-transfer control messages. Point-to-point host<->guest,
    # handled directly in Client/Server#on_packet_read (NOT relayed, NOT in HANDLERS).
    HANDSHAKE_HELLO   = 11
    HANDSHAKE_WELCOME = 12
    HANDSHAKE_REJECT  = 13
    WORLD_SNAPSHOT    = 14
    # Guest -> host: "I'm in-game now, send me the current world." Lets a guest that
    # joined from the title/menu pull a fresh snapshot the moment it loads in, instead
    # of relying on the (possibly never received, or pre-load) WELCOME-time snapshot.
    WORLD_REQUEST     = 20

    # Live world-state facts (shared switches/variables + all self-switches).
    SWITCH_CHANGED      = 15
    VARIABLE_CHANGED    = 16
    SELF_SWITCH_CHANGED = 17

    # A player's round-trip ping to the host (ms), self-reported by each guest.
    PLAYER_PING         = 18

    # Instanced loot: an event gave someone an item/gold; each peer grants its own
    # copy. data = "type;id;amount" (type 0=item 1=weapon 2=armor 3=gold).
    LOOT_GAIN           = 19

    # Item-dupe guard: a non-host opening a chest sends this INSTEAD of granting locally;
    # the host arbitrates by (map,event) and replies with one LOOT_GAIN, so two players
    # hitting the same chest within one RTT window (before its self-switch propagates) don't
    # both pay out (see 1246). data = "type;id;amount;map_id;event_id".
    LOOT_CLAIM          = 55

    # Host -> one guest: "you've been kicked." Point-to-point (NOT relayed, NOT in
    # HANDLERS) — the guest's Client#on_packet_read leaves the lobby. Enforcement is
    # host-side (a session ban-list): even a guest that ignores this is dropped, has its
    # packets ignored, and is REJECTed if it tries to re-handshake. data = "".
    KICK                = 56

    # World-unique covenant token ("spirit"): granted via $game_party.add_spirit (a
    # Script call, NOT ChangeItems, so LOOT_GAIN misses it). When one player earns it
    # (covenant level-up, CE817) every peer gets their own copy. data = "spirit_id".
    SPIRIT_GAIN         = 52

    # Mid-battle battle-background change (event command 283 / script 180). Troop events
    # run only on the host, so a phase-change backdrop swap never reached guests. The host
    # mirrors it; the guest applies the same battleback. data = "bb1<US>bb2" (file names).
    BATTLE_BACK         = 53

    # Story transfer-follow: a co-op battle's aftermath (IfWin TransferPlayer, e.g. boss
    # victory or a kill that moves to another map) runs only in the interpreter of the
    # peer that ran the battle event — the others, pulled in as mute clients, never run
    # that branch and so stayed behind. That peer broadcasts the resolved transfer; every
    # other peer reserves the SAME one so the party moves together. data = "map;x;y;dir".
    STORY_TRANSFER      = 54

    # Host-driven mobs: the host's periodic position broadcast for every moving
    # event on its current map. data = "map_id;id,x,y,dir;id,x,y,dir;...". Guests on
    # that same map glide their event copies to match (see 1247 - BSMP Mobs.rb).
    MOB_SYNC            = 21

    # Host-driven balloon icon (e.g. the enemy "!" notice): the host showed a balloon
    # on an event; guests on that map show the same. data = "map_id;event_id;balloon".
    MOB_BALLOON         = 22

    # Host erased an event (e.g. a defeated symbol enemy after battle). erase() is
    # local (not a self-switch), so mirror it. data = "map_id;event_id".
    MOB_ERASE           = 23

    # --- co-op battle (step 6) ---
    # Battle lifecycle. The map owner announces its battle so non-owners on the SAME
    # map join as mute clients (BATTLE_START = "map_id;troop_id;escape") and the
    # authoritative end so they leave (BATTLE_END = "result"). The leading map_id in
    # BATTLE_START lets peers on OTHER maps (e.g. the lobby host on its own map) ignore
    # a battle they aren't part of. Handlers live in 1250 - BSMP Battle.rb (registered
    # into HANDLERS there). 26-39 reserved for the rest of the battle epic (snapshot,
    # ATB / HP / state facts, input request/response).
    BATTLE_START        = 24
    BATTLE_END          = 25 # Format: "result"

    # Host's periodic battler-state broadcast during a co-op battle, so a guest's mute
    # scene mirrors the screen tone + enemy HP/MP/ATB/states. data =
    # "r.g.b.gray;idx,hp,mp,ap,id:turns.id:turns;...": a leading screen-tone segment then
    # one entry per enemy (states as id:remaining-turns, dot-joined, empty = none).
    BATTLE_SYNC         = 26

    # Action replay (step 6.2 slice 2): host pushes the VISUALS of a resolved action
    # so the mute guest plays them without re-rolling. Enemy targets only for now
    # (the actor side is each guest's own party until the combined party, 6.3).
    # BATTLE_ANIM   = play an animation on enemy targets. data = "anim_id;mirror;idx,idx,...".
    # BATTLE_RESULT = per-enemy action result -> damage pop-up. data = "idx;hp;mp;tp;flags"
    #                 (flags bit0 missed, bit1 evaded, bit2 critical).
    BATTLE_ANIM         = 27
    BATTLE_RESULT       = 28

    # The host's BATTLE screen flashed / shook (Game_Screen#start_flash / start_shake on
    # $game_troop.screen) -> mirror it EXACTLY (variable per attack; never a fixed
    # preset). data: BATTLE_FLASH "r;g;b;a;duration", BATTLE_SHAKE "power;speed;duration".
    # The attack-animation's own flash/shake live in the animation shown on the actor
    # (not a Game_Screen call), so they arrive for free in 6.3 when it replays there.
    BATTLE_FLASH        = 29
    BATTLE_SHAKE        = 31

    # The host's enemy subject is about to act (the pre-attack white blink,
    # sprite_effect_type :whiten) -> play it on our copy. data = "idx".
    BATTLE_WHITEN       = 30

    # Combined party (step 6.3): a player sends a snapshot of one of its battle actors
    # so the host can build a proxy Game_Actor and put it in the fight. One packet per
    # actor; from_id = the owning player. data (see 1251 - BSMP Battle Party.rb):
    # "actor_id;name;char_name;char_idx;face_name;face_idx;mhp;mmp;atk;def;mat;mdf;agi;luk;hp;mp;tp;ap;states".
    BATTLE_ACTOR        = 32

    # Combined party state (step 6.3b): the host streams the authoritative HP/MP/ATB/
    # states of EVERY battler in the party (its own actors + every guest's proxy) so each
    # mute guest's combined party tracks the real fight — both the proxies it renders of
    # the others AND its own actor (whose damage is rolled on the host's proxy of it).
    # Keyed by (owner, actor_id), not index, so it's order-independent across peers.
    # data = "owner.actor_id,hp,mp,ap,id:turns.id:turns;...": one entry per party battler.
    BATTLE_PARTY_SYNC   = 33

    # Remote-turn input (step 6.4). When a guest's proxy reaches its ATB turn on the
    # host, the host asks the owning guest for its command instead of auto-resolving.
    # BATTLE_INPUT_REQUEST host->owner (point-to-point): data = "actor_id" (which of the
    # guest's actors). BATTLE_INPUT owner->host (reply): data = "actor_id;kind;obj_id;
    # target_index" — kind a=attack g=guard s=skill i=item, obj_id = skill/item id (0 for
    # attack/guard), target_index = index into $game_troop.members (opponent) or
    # $game_party.battle_members (friend), resolved by the action's scope on the host.
    BATTLE_INPUT_REQUEST = 34
    BATTLE_INPUT         = 35

    # --- map ownership (per-map authority registrar) ---------------------------
    # Per-map mob authority is handed out by the lobby host on a first-come-first-served
    # basis. Whoever claims a map becomes its "owner": it simulates the mobs locally,
    # streams MOB_SYNC, runs command_301 (battle start) on touch, and broadcasts the
    # outcome (SELF_SWITCH_CHANGED / MOB_ERASE / BATTLE_*). Everyone else on that map
    # (including the lobby host, if it's not the owner) puppets and acts as a mute client
    # for any battle. Lets two guests on a map without the host still play co-op (the
    # owner's battle rejoins the others), without loading every map onto the host.
    #
    # MAP_OWNERSHIP_REQUEST  peer->host  data = "map_id"  — "may I own this map?"
    # MAP_OWNERSHIP_REPLY    host->peer  data = "map_id;1|0[;snapshot]" — yes/no, with a
    #   cached mob snapshot appended on grant so the new owner resumes mid-state instead
    #   of resetting (forming flag included so the chase "!" persists across handoff).
    # MAP_OWNERSHIP_RELEASE  owner->host data = "map_id"  — "I left, reassign if anyone
    #   else is here". The host keeps the last relayed MOB_SYNC per map for exactly this.
    MAP_OWNERSHIP_REQUEST = 40
    MAP_OWNERSHIP_REPLY   = 41
    MAP_OWNERSHIP_RELEASE = 42

    # A non-host peer touched a hostile on its map and wants the host to start the
    # co-op battle for everyone. data = "troop_id;can_escape;can_lose". The host
    # runs the real Scene_Battle; the requester (and everyone else) joins as a mute
    # client via the normal BATTLE_START. After BATTLE_END, the requester's
    # Game_Interpreter#command_301 Fiber resumes with @branch[@indent] set, so the
    # event page's IfWin / IfEscape / IfLose branches run on the requester's side
    # (set_self_switch / common event) and propagate via the world-sync. This keeps
    # the host as the single battle authority even for battles triggered on a map
    # the host isn't standing on.
    BATTLE_REQUEST        = 43

    # Co-op death / scripted-loss mirror (step 6.5). The battle authority runs the
    # real event IfLose branch; when that branch calls a "shared" common event
    # (Config::SHARED_COMMON_EVENT_IDS — e.g. CE 12 = death), it broadcasts MIRROR_CE
    # so every other peer runs the SAME common event locally (everyone dies / sees
    # the same outcome). data = "common_event_id". A non-shared loss (a scripted
    # cutscene driven by switches, not a death CE) broadcasts nothing, so a guest no
    # longer wrongly dies on it. The mirrored run is loot-local (see 1246).
    MIRROR_CE             = 44

    # Consensus gate (step 6.7). A map event (boss fog, NG+ stone, ...) calls
    # bsmp_ready_gate: the acting player parks until EVERY player has reached and
    # confirmed the same gate. READY_GATE peer->host = "I'm ready for gate <id>";
    # READY_GATE_CANCEL peer->host = "I backed out"; READY_GATE_SYNC host->all =
    # "<id>;count;need;done" — the host is the single tally authority.
    READY_GATE            = 45
    READY_GATE_CANCEL     = 46
    READY_GATE_SYNC       = 47

    # In-battle dialogue sync + all-confirm barrier (step 6.8). Troop-event ShowText
    # runs only on the host (guests are mute, no troop events), so the host mirrors
    # each battle dialogue: BATTLE_MSG_SHOW host->all = "seq<US>face<US>idx<US>bg<US>
    # pos<US>line<US>line..." populates the guest's $game_message. The barrier lives in
    # Window_Message#input_pause: each peer that dismisses a dialogue sends
    # BATTLE_MSG_ACK peer->host = "seq"; the host tallies and, at all-confirmed, sends
    # BATTLE_MSG_CLOSE host->all = "seq" so everyone un-pauses together. Keyed by the
    # host-assigned seq (identical on every peer), so no fragile per-page counter.
    BATTLE_MSG_SHOW       = 48
    BATTLE_MSG_ACK        = 49
    BATTLE_MSG_CLOSE      = 50

    # Battle-log line mirror (step 6.8). The host's Window_BattleLog ("X strikes!",
    # "Y takes 120 damage", ...) is built by actions that only run on the host; the mute
    # guest's log stayed empty. The host mirrors each log mutation: BATTLE_LOG host->all =
    # "op<US>arg" where op is a=add_text r=replace_text c=clear b=back_to 1=back_one.
    BATTLE_LOG            = 51

    # Map-owner autorun start (map;event;page;run) and per-run battle outcome.
    AUTORUN_START         = 57
    AUTORUN_BATTLE_RESULT = 58

  end

  module Events
    HANDLERS = {}

    def self.register(type, handler)
      HANDLERS[type] = handler
    end

    def self.on_packet(packet)
      # packet.data is UTF-8 for free now — BasicNetworkPacket#data re-tags on every read
      # (see 1206 - BSMP Wire.rb), so handlers never need force_encoding.
      handler = HANDLERS[packet.type]
      handler.call(packet) if handler
    end

    # Legacy packet retained as a no-op for compatibility.
    def self.on_save_contents_part(packet)

    end

    register(Protocol::SAVE_CONTENTS_PART, method(:on_save_contents_part))
  end

  class Packet

    # Serialized values delimiter, transferred in BasicNetworkPacket.data.
    # Needed to transfer multiple values in one packet.
    DATA_DELIMITER = ';'

    # this method should return unique packet identifier
    def self.type
      return Protocol::INVALID_PACKET
    end

    # this method should return array of values to be transferred
    def serialize
      raise NotImplementedError
    end

    # this method should return BasicNetworkPacket from its contents
    def serialize_raw
      data = serialize.join(DATA_DELIMITER)
      return BasicNetworkPacket.new(self.type, 0, data)
    end

    # this method should parse BasicNetworkPacket and return self
    def self.parse_raw(packet)
      args = packet.data.split(DATA_DELIMITER)
      return self.parse(packet, args)
    end

    # this method should parse args and return self instance
    def self.parse(packet, args)
      raise NotImplementedError
    end

  end


end # module BSMP

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-Protocol"]
