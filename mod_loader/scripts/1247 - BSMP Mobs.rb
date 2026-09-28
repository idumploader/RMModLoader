#==============================================================================
# BSMP Mobs — host-driven moving events (step 4). A "mob" is just a Game_Event
# whose active page moves on its own (random / approach / custom). The host keeps
# simulating them normally and broadcasts their positions (MOB_SYNC, see Spriteset_Map below);
# a guest standing on the host's map turns its own copies into puppets — it stops
# running their autonomous movement and instead glides them to the host's
# positions, reusing the same target+glide interpolation as remote players.
#
# We drive the REAL Game_Event (not a ghost sprite like remote players need): the
# game already draws an event's sprite, and keeping the event means its graphic /
# page / passability stay correct for free — page changes follow from the synced
# world state (self-switches), so only the continuous position needs the wire.
#
# Authority is per-map: each map has a single owner that simulates its mobs
# (BSMP::MapAuthority.map_owner_here?); everyone else on that map puppets them to the
# owner's MOB_SYNC. A peer alone on a map owns it and simulates locally — there's
# no one to desync against. Triggers/battles are untouched here (step 6).
#
# Loads after the game's Game_Event so the alias wraps the final version.
#==============================================================================

$imported ||= {}
if not $imported["IDL-BSMP-Mobs"]
$imported["IDL-BSMP-Mobs"] = "1.0"

if defined?(BSMP)

module BSMP
  module Mobs
    # Shared by MOB_SYNC, the host cache and ownership handoff. Every entry has
    # exactly eight nonempty fields; partial snapshots are not supported.
    module Snapshot
      def self.encode_entry(id, x, y, direction, opacity, speed, transparent, forming)
        "#{id},#{x},#{y},#{direction},#{opacity},#{speed},#{transparent},#{forming}"
      end

      def self.decode_entry(data)
        fields = data.split(',', -1)
        return nil unless fields.size == 8 && fields.none? { |field| field.empty? }
        fields.map { |field| field.to_i }
      end

      def self.encode(map_id, entries)
        ([map_id] + entries).join(';')
      end

      def self.decode(data)
        parts = data.split(';')
        return nil if parts.empty?
        [parts.shift.to_i, parts.map { |entry| decode_entry(entry) }.compact]
      end
    end

    # Owner-driven mobs: apply the owner's positions to our copies of the moving
    # events, but only while we're NOT the owner of this map (otherwise the mobs are
    # ours to simulate). Each entry is "id,x,y,dir,op,speed,trans,forming"; the event
    # glides or snaps to it (see Game_Event#bsmp_apply_sync). Unknown ids are skipped.
    def self.on_mob_sync(packet)
      return if BSMP::MapAuthority.map_owner_here?  # we're the source of this; ignore our echo
      return if not $game_map
      snapshot = Snapshot.decode(packet.data)
      return unless snapshot
      map_id, entries = snapshot
      return if map_id != $game_map.map_id # owner is on another map than us
      entries.each do |fields|
        event = $game_map.events[fields[0]]
        next if not event
        apply_snapshot_entry(event, fields)
      end
    end

    # Display updates and ownership handoff restore the same complete state.
    def self.apply_snapshot_entry(event, fields)
      event.bsmp_apply_sync(*fields[1, 6])
      if event.instance_variable_defined?(:@forming)
        event.instance_variable_set(:@forming, fields[7] == 1)
      end
    end

    # Owner showed a balloon icon on an event (the enemy "!" notice and friends);
    # mirror it onto our copy. Setting balloon_id is read by Sprite_Character, so the
    # animation plays just as locally. Only applies to non-owners on the same map.
    def self.on_mob_balloon(packet)
      return if BSMP::MapAuthority.map_owner_here?  # we're the source; ignore echo
      return if not $game_map
      map_id, event_id, balloon = packet.data.split(';')
      return if map_id.to_i != $game_map.map_id
      event = $game_map.events[event_id.to_i]
      event.balloon_id = balloon.to_i if event
    end

    # Owner erased an event (e.g. a defeated enemy removed itself after battle); erase
    # our copy too so it disappears in lockstep. erase() on a non-owner doesn't re-emit
    # (the hook only broadcasts on the owner).
    def self.on_mob_erase(packet)
      return if BSMP::MapAuthority.map_owner_here?  # we're the source; ignore echo
      return if not $game_map
      map_id, event_id = packet.data.split(';')
      BSMP.debug_log { "recv MOB_ERASE map=#{map_id} ev=#{event_id} (mymap=#{$game_map.map_id})" }
      return if map_id.to_i != $game_map.map_id
      event = $game_map.events[event_id.to_i]
      event.erase if event
    end

    Events.register(Protocol::MOB_SYNC, method(:on_mob_sync))
    Events.register(Protocol::MOB_BALLOON, method(:on_mob_balloon))
    Events.register(Protocol::MOB_ERASE, method(:on_mob_erase))
  end
end

class Game_Event < Game_Character

  # An event the host positions for everyone: an autonomous mover (active page has
  # random/approach/custom movement) OR a BS2 symbol-encounter enemy. The latter is
  # crucial — symbol enemies move via a custom AI (怪物行为设定) with @move_type 0,
  # so the plain move_type test misses them and they'd run fully locally on guests
  # (own movement, own reaction, own opacity), desynced from the host.
  def bsmp_mover?
    return false if @erased # erased (e.g. defeated) events aren't positioned anymore
    # Sticky latch: once an event is ever a symbol mob, keep treating it as one. Its
    # @symbol_encount drops to false on the dead/respawn page (event 202 Page 2: a
    # move-route fades opacity to 0, waits, back to 255, then clears the self-switch),
    # but we must KEEP syncing it through there so guests mirror the hide + respawn —
    # otherwise the host stops being a mover the instant it dies and the opacity-0
    # never reaches the guest, leaving a live-looking ghost. Latched every frame (not
    # at setup_page): BS2 turns the symbol on via a page Script command that runs
    # AFTER setup_page, so a setup-time check missed it.
    @bsmp_is_mob = true if @symbol_encount
    (!@move_type.nil? && @move_type != 0) || @symbol_encount || @bsmp_is_mob
  end

  # True when this mob's movement is currently the map owner's to drive: we're not
  # the owner (someone else — the lobby host or another guest — was granted this map).
  # The owner simulates; we puppet. Offline / single-player map_owner_here? is true,
  # so it pays nothing.
  def bsmp_puppet?
    not BSMP::MapAuthority.map_owner_here? and bsmp_mover?
  end

  # Suppress local autonomous movement while the host drives this mob; its position
  # arrives via MOB_SYNC instead. When the host leaves our map this stops returning
  # early and the event resumes simulating itself.
  alias bsmp_orig_update_self_movement update_self_movement
  def update_self_movement
    return if bsmp_puppet?
    bsmp_orig_update_self_movement
  end

  # The BASE opacity the symbol logic restores @opacity to every frame
  # (update_symbol_opacity does `@opacity = @origin_opacity`). The death move-route
  # drops @origin_opacity to 0 on the host, but that route is suppressed on the
  # guest, so the guest kept restoring @opacity to a stale full value. We sync THIS
  # source (not the derived @opacity), so the guest's own logic computes the right
  # visibility — this is what finally hides/respawns a defeated enemy on the guest.
  def bsmp_base_opacity
    @origin_opacity || @opacity
  end

  # Apply an authoritative position (and visibility) from the host: glide for small
  # corrections (the common per-tick case), hard-snap for big jumps (teleport / map
  # seam / first sync). Mirrors Player_Character#network_moveto — leaving @x/@y ahead
  # of @real lets Game_CharacterBase#update glide there and play the walk animation.
  def bsmp_apply_sync(x, y, dir, opacity = nil, speed = nil, transparent = nil)
    set_direction(dir) if dir && dir != 0
    # opacity here is the host's @origin_opacity (see bsmp_base_opacity). Set the
    # source so the game's per-frame restore lands on the right value, and @opacity
    # too for an immediate effect.
    unless opacity.nil?
      @origin_opacity = opacity
      @opacity = opacity
    end
    # Match the host's current move_speed so the glide keeps pace: when an enemy
    # starts chasing the host bumps it to @reaction_after_speed; without this the
    # puppet glided at its idle speed, fell behind and then hard-snapped (teleport).
    @move_speed = speed unless speed.nil?
    @transparent = (transparent == 1) unless transparent.nil?
    if (x - @real_x).abs + (y - @real_y).abs > BSMP::Config::MOB_SNAP_DISTANCE
      moveto(x, y)
    else
      @x = x
      @y = y
    end
  end

  # Suppress the BS2 symbol-encounter AI on a puppet so it doesn't fight the host's
  # sync: reaction (the local "!" / forming against OUR player — the balloon is
  # synced from the host instead) and the distance-based opacity recompute (opacity
  # is synced too). Movement is already suppressed via update_self_movement. Guarded
  # by method_defined? so a non-BS2 game without 怪物行为设定 still loads.
  if method_defined?(:update_symbol_reaction)
    alias_method :bsmp_orig_update_symbol_reaction, :update_symbol_reaction
    def update_symbol_reaction
      return if bsmp_puppet?
      bsmp_orig_update_symbol_reaction
    end
  end

  if method_defined?(:update_symbol_opacity)
    alias_method :bsmp_orig_update_symbol_opacity, :update_symbol_opacity
    def update_symbol_opacity
      return if bsmp_puppet?
      bsmp_orig_update_symbol_opacity
    end
  end

  # Host-authoritative removal: erasing an event (a defeated symbol enemy removes
  # itself via the event's post-battle "Erase Event") is local — not a self-switch —
  # so it never reached guests and the enemy lingered. Broadcast it; the guest erases
  # its copy (Mobs.on_mob_erase). Only the host emits, so a guest applying the erase
  # doesn't echo.
  alias_method :bsmp_orig_erase, :erase
  def erase
    bsmp_orig_erase
    BSMP.log("erase ev=#{@id} map=#{$game_map ? $game_map.map_id : '?'} owner=#{BSMP::MapAuthority.map_owner_here?}")
    return if not BSMP::MapAuthority.map_owner_here?
    return if not bsmp_network_running?
    return if not $game_map
    bsmp_send_packet(BasicNetworkPacket.new(BSMP::Protocol::MOB_ERASE, 0, "#{$game_map.map_id};#{@id}"))
  end

  # --- Co-op-aware AI targeting (host computes; guests are puppets) --------------
  # The monster AI (怪物行为设定) only knows $game_player, so enemies ignored guests.
  # Teach it about everyone: target the NEAREST player among the host and the remote
  # guests on this map. We only override the two choke points — distance_from_player
  # (drives "notice?" + the distance opacity fade) and reaction_movement (the chase) —
  # both guarded by method_defined? so a game without the AI still loads.

  # Nearest player character (local player + remote guests on this map). Uses the
  # stock distance helpers, so it's safe even without the monster-AI script.
  def bsmp_target_player
    nearest = $game_player
    best = distance_x_from($game_player.x).abs + distance_y_from($game_player.y).abs
    if $bsmp_players and $game_map
      $bsmp_players.bsmp_players.each_value do |pl|
        next if pl.map_id != $game_map.map_id
        d = distance_x_from(pl.x).abs + distance_y_from(pl.y).abs
        next if d >= best
        best = d
        nearest = pl
      end
    end
    nearest
  end

  if method_defined?(:distance_from_player)
    alias_method :bsmp_orig_distance_from_player, :distance_from_player
    def distance_from_player
      t = bsmp_target_player
      distance_x_from(t.x).abs + distance_y_from(t.y).abs
    end
  end

  if method_defined?(:reaction_movement)
    alias_method :bsmp_orig_reaction_movement, :reaction_movement
    def reaction_movement
      target = bsmp_target_player
      return bsmp_orig_reaction_movement if target.equal?($game_player) # host nearest: stock behaviour
      @move_speed = @reaction_after_speed
      @move_frequency = @reaction_after_frequency
      if @symbol_away_level && @symbol_away_level != 0 && away?
        move_away_from_character(target)
      else
        move_toward_character(target)
      end
    end
  end

  # Autonomous movement (incl. the symbol-AI chase) is gated by near_the_screen?,
  # which measures distance from the HOST's camera ($game_player). So an enemy off
  # the host's screen never moved even when right next to a guest (it would notice —
  # balloon — but not chase). On the host, also count "near a remote guest on this
  # map" as on-screen, so the host keeps simulating it for the guest. dx/dy are the
  # stock screen half-extents in tiles.
  if method_defined?(:near_the_screen?)
    alias_method :bsmp_orig_near_the_screen?, :near_the_screen?
    def near_the_screen?(dx = 12, dy = 8)
      return true if bsmp_orig_near_the_screen?(dx, dy)
      return false if not BSMP::MapAuthority.map_owner_here?
      return false if not $bsmp_players
      $bsmp_players.bsmp_players.each_value do |pl|
        next if pl.map_id != $game_map.map_id
        return true if distance_x_from(pl.x).abs <= dx && distance_y_from(pl.y).abs <= dy
      end
      false
    end
  end

  # Suppress collision (trigger=2) for symbol-encounter mobs on a non-owner map:
  # the owner's mob runs the battle via BATTLE_REQUEST; a non-owner's local touch
  # would start a parallel battle. Other event types (animated items with a move
  # route, NPCs, etc.) still react normally — they're interactive world objects, not
  # hostiles, so a non-owner should be able to pick them up / talk to them.
  alias bsmp_orig_trigger_in? trigger_in?
  def trigger_in?(triggers)
    if BSMP::MapAuthority.map_owner_here?
      # While the owner is sweeping touch events at a REMOTE player's tile (co-op mob
      # battles, see bsmp_check_touch_event), only a mob may fire — a door / NPC /
      # other player-touch event there must NOT trigger on the owner just because a
      # guest stepped on it (it would, e.g., transfer the owner through the guest's door).
      if $game_player and $game_player.bsmp_remote_touch? and not (@symbol_encount || @bsmp_is_mob)
        return false
      end
      return bsmp_orig_trigger_in?(triggers)
    end
    return bsmp_orig_trigger_in?(triggers) unless @symbol_encount || @bsmp_is_mob
    false
  end
end

class Game_Player
  
  # Owner checks for remote players touching this map's mobs (hostiles trigger=2).
  # The owner runs the real battle; remote peers on this map rely on the owner's
  # check, so they don't start a parallel local battle.
  alias bsmp_orig_update_nonmoving update_nonmoving
  def update_nonmoving(last_moving)
    bsmp_orig_update_nonmoving(last_moving)
    bsmp_check_touch_event if BSMP::MapAuthority.map_owner_here?
  end

  # True only during the sweep below, so trigger_in? can fire mobs but suppress
  # doors/NPCs for a REMOTE player's tile (they'd otherwise run on the owner).
  def bsmp_remote_touch?
    @bsmp_remote_touch
  end

  # Check if some client touched a mob (trigger=2 hostile) on this map. The flag
  # restricts the stock touch-check to mobs only (see trigger_in? above), so a
  # guest stepping on a door / NPC tile doesn't trigger it on the owner.
  def bsmp_check_touch_event
    @bsmp_remote_touch = true
    $bsmp_players.bsmp_players.each_value do |pl|
      next if pl.map_id != $game_map.map_id
      check_event_trigger_touch(pl.x, pl.y)
    end
  ensure
    @bsmp_remote_touch = false
  end
end

# Balloon icons (the enemy "!" notice, "?", "..." etc.) are NOT shown via a single
# hookable path here: BS2's monster AI sets `@balloon_id = ...` directly (an ivar
# write — see "怪物行为设定" start_forming), bypassing both the Show Balloon Icon
# command and the balloon_id= setter. So instead of catching the *write*, the host
# watches the *value*: Spriteset_Map#bsmp_detect_balloon (below) broadcasts MOB_BALLOON
# on a 0 -> N rising edge of a mob's balloon_id. The guest sets balloon_id on its
# copy (Mobs.on_mob_balloon) and Sprite_Character plays it; the sprite zeroes it
# again when the animation ends, so the edge re-arms for the next notice.

class Spriteset_Map
  alias bsmp_mobs_update update
  def update
    bsmp_mobs_update
    bsmp_broadcast_mobs
  end

  # Map owner only: every MOB_SYNC_INTERVAL frames, broadcast the positions of all
  # moving events on this map so non-owners glide their copies to match. Skipped when
  # no remote player shares our map (no one to render them), so an owner wandering
  # alone spends nothing. "Only movers" + zlib keep the packet small.
  def bsmp_broadcast_mobs
    return if not BSMP::MapAuthority.map_owner_here?
    return if not $game_map
    @bsmp_mob_tick = (@bsmp_mob_tick || 0) + 1
    return if @bsmp_mob_tick < BSMP::Config::MOB_SYNC_INTERVAL
    @bsmp_mob_tick = 0
    return if not bsmp_guest_on_this_map?
    events = $game_map.events.values
    # Balloons can appear on any event (a static enemy shows "!" before it starts
    # moving), so scan all of them; positions only matter for movers.
    events.each { |e| bsmp_detect_balloon(e) }
    movers = events.select { |e| e.bsmp_mover? }
    return if movers.empty?
    entries = []
    movers.each do |e|
      forming = e.instance_variable_get(:@forming) ? 1 : 0 rescue 0
      entries << BSMP::Mobs::Snapshot.encode_entry(e.id, e.x, e.y, e.direction,
        e.bsmp_base_opacity, e.move_speed, e.transparent ? 1 : 0, forming)
      BSMP.debug_log { "bcast mob #{e.id} base_op=#{e.bsmp_base_opacity} op=#{e.opacity} tr=#{e.transparent}" } if e.bsmp_base_opacity != 255 or e.transparent
    end
    bsmp_send_packet(BasicNetworkPacket.new(BSMP::Protocol::MOB_SYNC, 0,
      BSMP::Mobs::Snapshot.encode($game_map.map_id, entries)))
  end

  # Rising-edge balloon detection. A mob's balloon_id (the "!" notice etc.) is set
  # by AI as a direct ivar write, so we watch the value rather than the write: when
  # it goes 0 -> N (or N -> M), broadcast MOB_BALLOON once. Sprite_Character zeroes
  # balloon_id when the animation ends, which re-arms the edge. Per-map state in
  # @bsmp_balloons (Scene_Map is recreated per map, so it resets on transfer).
  def bsmp_detect_balloon(event)
    @bsmp_balloons ||= {}
    current = event.balloon_id
    if current > 0 and @bsmp_balloons[event.id] != current
      bsmp_send_packet(BasicNetworkPacket.new(BSMP::Protocol::MOB_BALLOON, 0,
        "#{$game_map.map_id};#{event.id};#{current}"))
    end
    @bsmp_balloons[event.id] = current
  end

  def bsmp_guest_on_this_map?
    return false if not $bsmp_players
    $bsmp_players.bsmp_players.each_value do |pl|
      return true if pl.map_id == $game_map.map_id
    end
    false
  end

end

end # if defined?(BSMP)

end # not $imported["IDL-BSMP-Mobs"]
