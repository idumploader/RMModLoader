# BSMP Protocol — fixed wire IDs, transport constants, packet dispatch.

module BSMP
  module Protocol
    # Equal numbers promise compatible packets AND gameplay coordination.
    # Bump for incompatible payloads, semantics or required exchanges; optional
    # extensions may keep it only if older peers still work without them.
    # 3 separates this handshake from the old major/minor protocol (1.x/2.x).
    # 7 replaces the runtime database CRC with a file CRC and adds it to WELCOME.
    # 8 adds host-coordinated trade and a host-owned loot distribution policy.
    # 9 synchronizes per-player visibility/stealth for map-owner AI.
    PROTOCOL_VERSION = 9

    # Lobby title/content rejection is configurable via Settings. File checking
    # always runs: non-strict sessions warn on differences or unavailable hashes.
    # StoryAdmission still checks shared command lists before executing a page.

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
    # Next available BSMP packet ID: 74. Update this comment when adding a packet.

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
    # registered as explicit Session routes, never relayed.
    # HELLO guest -> host: protocol;mod_major;mod_minor;game_title;data_hash
    # WELCOME host -> guest: authenticated_guest_id;protocol;mod_major;mod_minor;data_hash
    # data_hash: decimal uint32 CRC of installed files, or '-' if unreadable.
    # Version fields are a stable prefix; trailing extensions may be ignored.
    # Release versions are informational; protocol must match on both sides.
    HANDSHAKE_HELLO   = 11
    HANDSHAKE_WELCOME = 12
    # REJECT host -> guest: reject_v2;code;protocol;mod_major;mod_minor;message
    # Split at the first 5 semicolons; the rest belong to diagnostic text.
    # Codes: protocol_mismatch, game_mismatch, content_mismatch, kicked.
    # Handshake::Rejection also reads legacy reject_v1/plain-text refusals and
    # answers legacy HELLO in its understood format, without admitting the peer.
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

    # Loot::Message: "type;id;amount" (0=item 1=weapon 2=armor 3=gold).
    # Guest -> host: shared gain, checked before forwarding to other guests.
    # Host -> guest(s): addressed single drop or shared gain; never auto-relayed.
    LOOT_GAIN           = 19

    # Item-dupe guard: a non-host opening a chest sends this INSTEAD of granting locally;
    # the host arbitrates by (map,event) and replies with one LOOT_GAIN, so two players
    # hitting the same chest within one RTT window (before its self-switch propagates) don't
    # both pay out (see loot.rb). Guest -> host only, no relay.
    # Loot::Message: "type;id;amount;map_id;event_id".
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

    # Map-owner broadcast: "map_id;id,x,y,dir,opacity,speed,transparent,forming;...".
    # Mobs::Snapshot defines the eight-field record used for updates and handoff.
    MOB_SYNC            = 21

    # Host-driven balloon icon (e.g. the enemy "!" notice): the host showed a balloon
    # on an event; guests on that map show the same. data = "map_id;event_id;balloon".
    MOB_BALLOON         = 22

    # Host erased an event (e.g. a defeated symbol enemy after battle). erase() is
    # local (not a self-switch), so mirror it. data = "map_id;event_id".
    MOB_ERASE           = 23

    # --- co-op battle ---
    # Lobby-host battle lifecycle: all guests join the shared fight.
    # BATTLE_START = "map_id;troop_id;escape"; map_id records origin, not a join filter.
    # BATTLE_END = "result". Handlers live in battle.rb; IDs 36-39 stay reserved.
    BATTLE_START        = 24
    BATTLE_END          = 25 # Format: "result"

    # Host's periodic battler-state broadcast during a co-op battle, so a guest's mute
    # scene mirrors the screen tone + enemy HP/MP/ATB/states. data =
    # "r.g.b.gray;idx,hp,mp,ap,id:turns.id:turns,enemy_id,hidden;...": a leading screen-tone segment then
    # one entry per enemy (states as id:remaining-turns, dot-joined, empty = none).
    BATTLE_SYNC         = 26

    # Action replay: host pushes the VISUALS of a resolved action
    # so the mute guest plays them without re-rolling. Enemy targets only for now
    # Actor-target visual packets are not implemented.
    # BATTLE_ANIM   = play an animation on enemy targets. data = "anim_id;mirror;idx,idx,...".
    # BATTLE_RESULT = per-enemy action result -> damage pop-up. data = "idx;hp;mp;tp;flags"
    #                 (flags bit0 missed, bit1 evaded, bit2 critical).
    BATTLE_ANIM         = 27
    BATTLE_RESULT       = 28

    # The host's BATTLE screen flashed / shook (Game_Screen#start_flash / start_shake on
    # $game_troop.screen) -> mirror it EXACTLY (variable per attack; never a fixed
    # preset). data: BATTLE_FLASH "r;g;b;a;duration", BATTLE_SHAKE "power;speed;duration".
    # The attack-animation's own flash/shake live in the animation shown on the actor
    # (not a Game_Screen call); only replayed target animations reproduce them.
    BATTLE_FLASH        = 29
    BATTLE_SHAKE        = 31

    # The host's enemy subject is about to act (the pre-attack white blink,
    # sprite_effect_type :whiten) -> play it on our copy. data = "idx".
    BATTLE_WHITEN       = 30

    # Combined party: a player sends a snapshot of one of its battle actors
    # so the host can build a proxy Game_Actor and put it in the fight. One packet per
    # actor; from_id = the owning player. data (see battle_party.rb):
    # "actor_id;name;char_name;char_idx;face_name;face_idx;mhp;mmp;atk;def;mat;mdf;agi;luk;hp;mp;tp;ap;states;auto_battle" (20 required fields).
    BATTLE_ACTOR        = 32

    # Combined party state: the host streams the authoritative HP/MP/ATB/
    # states of EVERY battler in the party (its own actors + every guest's proxy) so each
    # mute guest's combined party tracks the real fight — both the proxies it renders of
    # the others AND its own actor (whose damage is rolled on the host's proxy of it).
    # Keyed by (owner, actor_id), not index, so it's order-independent across peers.
    # data = "owner.actor_id,hp,mp,ap,id:turns.id:turns,param:level:turns;...": one entry per party battler.
    BATTLE_PARTY_SYNC   = 33

    # Remote-turn input. When a guest's proxy reaches its ATB turn on the
    # host, the host asks the owning guest for its command instead of auto-resolving.
    # Request: "actor_id;timeout_frames"; Reply: "actor_id;kind;obj_id;target".
    # BattleInput::Request/Reply own the codecs; target resolution stays in BattleInput.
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

    # Co-op death / scripted-loss mirror. The battle authority runs the
    # real event IfLose branch; when that branch calls a "shared" common event
    # (Config::SHARED_COMMON_EVENT_IDS — e.g. CE 12 = death), it broadcasts MIRROR_CE
    # so every other peer runs the SAME common event locally (everyone dies / sees
    # the same outcome). data = "common_event_id". A non-shared loss (a scripted
    # cutscene driven by switches, not a death CE) broadcasts nothing, so a guest no
    # longer wrongly dies on it. The mirrored run is loot-local (see loot.rb).
    MIRROR_CE             = 44

    # Consensus gate. A map event (boss fog, NG+ stone, ...) calls
    # bsmp_ready_gate: the acting player parks until EVERY player has reached and
    # confirmed the same gate. READY_GATE peer->host = "I'm ready for gate <id>";
    # READY_GATE_CANCEL peer->host = "I backed out"; READY_GATE_SYNC host->all =
    # "<id>;count;need;done" — the host is the single tally authority.
    READY_GATE            = 45
    READY_GATE_CANCEL     = 46
    READY_GATE_SYNC       = 47

    # In-battle dialogue sync + all-confirm barrier. Troop-event ShowText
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

    # Battle-log line mirror. The host's Window_BattleLog ("X strikes!",
    # "Y takes 120 damage", ...) is built by actions that only run on the host; the mute
    # guest's log stayed empty. The host mirrors each log mutation: BATTLE_LOG host->all =
    # "op<US>arg" where op is a=add_text r=replace_text c=clear b=back_to 1=back_one.
    BATTLE_LOG            = 51

    # Map-owner autorun start (map;event;page;run) and per-run battle outcome.
    # Explicit autorun gates use GATE_SESSION instead; this start cannot open them.
    AUTORUN_START         = 57
    AUTORUN_BATTLE_RESULT = 58

    # Addressed request/reply liveness probe; never relayed. See Heartbeat::Message.
    HEARTBEAT = 59
    # Lobby chat: host attributes the name and fans out plain text to admitted peers.
    CHAT = 60

    # Foreground event admission. Requests/releases/cancellations are guest->host;
    # replies are host->one guest. All use the same reliable channel as world facts.
    EVENT_LOCK_REQUEST = 61 # token;unit_id;local structural CRC
    EVENT_LOCK_REPLY   = 62 # three length-framed blobs: token, mode, core world state
    EVENT_LOCK_RELEASE = 63 # token; sent after the last world fact / array flush
    EVENT_LOCK_CANCEL  = 64 # token; waiting request cancelled before executing

    # Profiled autorun decisions, addressed by original run + CE call path.
    # Typed WorldSnapshot value: [token, command_key, kind, value].
    # 2.6: continuation [map, event, page] may name an unprofiled autorun;
    # the author sends continuation=nil at every sequence end, including overrides.
    STORY_STEP = 65

    # Story author -> peers: open/result/drop; participant -> author (relayed): cast.
    # StoryInterpreter typed envelope [token, command_key, operation, payload].
    # open: [members, [[label, branch_id, enabled], ...], cancel_index];
    # cast: [author_id, displayed_index]; result/drop: [author_id, index/peer_id].
    STORY_VOTE = 66

    # Whole story sequence roster and completion barrier. Same typed envelope:
    # [token, "", operation, payload]. Author->peers open: [member_id, ...];
    # participant->peers ready: [author_id]; author->peers release: [author_id].
    STORY_SEQUENCE = 67

    # Named gates, typed StoryInterpreter envelope [request/run token, profile ID,
    # operation, payload]. Peer->host enter [event,page,menu,branch],
    # walk [destination_x,destination_y,region_id], cancel/abandon [].
    # Host->requester waiting [count,need], bypass/pass/cancelled/aborted [], or
    # start [author,event,page,[[peer,request_token],...]]. Never peer-relayed.
    # A start grants the same author, pinned page and participant set to everyone.
    # Autorun entries require each peer's local page condition; cancel is ignored
    # for them, while lifecycle abandon retains the same cleanup semantics.
    GATE_SESSION = 68

    # Required check before each coordinated story page. Typed envelope:
    # [run_token, page_ordinal_string, operation, payload]. Author->peers open:
    # [[map,event,page], autorun, [[0,page_crc], [common_event_id,crc],...]].
    # Missing content has crc=nil. Participant->peers report: [author,differing_id]
    # (nil means match, 0 means root page); author->peers result:
    # [author,failed_peer,differing_id], or [author,0,0] when everyone matched.
    STORY_ADMISSION = 69

    # Optional file-mismatch diagnostics, admitted guest <-> host, no relay.
    # UTF-8: "files_v1" then newline-separated "logical_path\tbyte_size\tcrc32".
    # Paths are lowercase and relative; size/CRC are decimal uint32. No file data.
    # Each side sends once on an accepted mismatch. Older protocol-7 builds can
    # ignore this packet: no response, admission or gameplay depends on it.
    CONTENT_MANIFEST = 70

    # Trade::Message codec (UTF-8, no relay). Guest -> host actions:
    # request;token;peer;map, or op;token;revision (offer adds one offer line).
    # Host -> the two participants: state;token;phase;revision;first;second;
    # ready_mask;map;reason, then two offer lines. Each offer is type,id,count
    # entries separated by |; empty line = gift. Tokens identify one transaction.
    # prepare reserves inventory; committed/cancelled is the retained decision.
    TRADE_ACTION = 71
    TRADE_STATE  = 72

    # Player -> host -> peers (host also broadcasts its own state).
    # Players::Visibility: "opacity;transparent;stealth", opacity 0..255, flags 0/1.
    # Sent on change and in presence snapshots; stealth is independent of opacity.
    PLAYER_VISIBILITY = 73

  end

  module Events
    HANDLERS = {}

    # Short form: admitted guest -> other guests + local handler; host -> client.
    # Explicit form: :server/:client receive one decoded packet each. An omitted
    # side rejects that direction. :relay is :others or :none (explicit default).
    # :admission defaults to :joined; :handshake also admits unknown/banned peers
    # so HELLO can receive a rejection. Its handler must perform authentication.
    # :allow runs before server relay/application; :before_relay observes accepted
    # packets before forwarding (e.g. the ownership handoff cache).
    # Registrations belong to their feature files, never to the transport.
    def self.register(type, handler = nil, options = {})
      if handler.is_a?(Hash)
        options = handler
        handler = nil
      end
      unknown = options.keys - [:server, :client, :relay, :admission, :allow, :before_relay]
      raise ArgumentError, "unknown packet options: #{unknown.inspect}" unless unknown.empty?
      route = { :server => handler, :client => handler,
        :relay => handler ? :others : :none, :admission => :joined }.merge(options)
      raise ArgumentError, "invalid relay" unless [:others, :none].include?(route[:relay])
      raise ArgumentError, "invalid admission" unless [:joined, :handshake].include?(route[:admission])
      raise ArgumentError, "packet needs a handler" unless route[:server] || route[:client]
      raise ArgumentError, "relay needs a server handler" if route[:relay] == :others && !route[:server]
      if route[:admission] == :handshake && (route[:relay] != :none || !route[:server])
        raise ArgumentError, "handshake must be handled on the server without relay"
      end
      raise ArgumentError, "duplicate packet #{type}" if HANDLERS.key?(type)
      HANDLERS[type] = route.freeze
    end

    # Trusted local delivery (host roster events and the optional ghost harness).
    # Network entry points below must not fall back to the opposite side's handler.
    def self.on_packet(packet)
      route = HANDLERS[packet.type]
      return unless route
      (route[:client] || route[:server]).call(packet)
    end

    def self.receive_client(packet)
      route = HANDLERS[packet.type]
      return unless route && route[:client]
      BSMP.debug_packet_log { "Client got packet from #{packet.from_id}, type=#{packet.type}" }
      route[:client].call(packet)
    end

    def self.receive_server(packet, server)
      route = HANDLERS[packet.type]
      return unless route && route[:server]
      client = server.find_client(packet.from_id)
      unless route[:admission] == :handshake
        return if server.banned?(packet.from_id) || !client
      end
      return if route[:allow] && !route[:allow].call(packet)
      BSMP.debug_packet_log { "Server got packet from #{packet.from_id}, type=#{packet.type}" }
      if route[:relay] == :others
        route[:before_relay].call(packet) if route[:before_relay]
        server.send_packet_to_all_except(packet, client)
      end
      route[:server].call(packet)
    end

    # Legacy packet retained as a no-op for compatibility.
    def self.on_save_contents_part(packet)

    end

    register(Protocol::SAVE_CONTENTS_PART, method(:on_save_contents_part), :relay => :none)
  end

end # module BSMP
