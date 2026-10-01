#==============================================================================
# BSMP Players — remote-player model, packet handlers and engine hooks. Player_Character (a Game_Character
# driven by network packets) and Players (the id => character registry that the
# event handlers and spriteset hooks operate on). See 1200 - BSMP Bootstrap.rb.
#==============================================================================

module BSMP
  # --- map / location naming ------------------------------------------------
  # BSMP.* location helpers shared by player announcements, UI and diagnostics.

  # Best human name for OUR current map: the lore display_name (the on-screen
  # banner) if set, else the editor tree name. Broadcast with PLAYER_CHANGED_MAP
  # so viewers show a real location without loading the peer's map.
  def self.current_location_name
    name = $game_map.display_name.to_s
    if name.empty? and $data_mapinfos and $data_mapinfos[$game_map.map_id]
      name = $data_mapinfos[$game_map.map_id].name.to_s
    end
    name
  end

  # PLAYER_CHANGED_MAP payload: "map_id;location_name".
  def self.current_map_payload
    Players::MapLocation.encode($game_map.map_id, current_location_name)
  end

  # Local fallback name for an arbitrary map id (editor tree name); used when a
  # peer didn't send a name. "?" if unknown.
  def self.location_name(map_id)
    info = $data_mapinfos ? $data_mapinfos[map_id] : nil
    (info and info.name and not info.name.empty?) ? info.name : "?"
  end

  class Player_Character < Game_Character

    attr_reader :player_id
    attr_accessor :character_name
    attr_accessor :character_index
    attr_accessor :map_id
    attr_accessor :move_speed
    attr_accessor :location_name
    attr_accessor :ping

    def bsmp_stealth?
      @bsmp_stealth == true
    end

    def apply_visibility(opacity, transparent, stealth)
      @opacity, @transparent, @bsmp_stealth = opacity, transparent, stealth
    end

    def initialize(player_id, sprite_name, nickname)
      super()
      @player_id = player_id
      @character_name = sprite_name
      @character_index = 0
      @nickname = nickname
      @map_id = 0
      @location_name = ""
      @ping = -1
    end

    def refresh
      super
    end

    def move_to_real(x, y)
      @real_x = x
      @real_y = y
    end

    # Tiles between the interpolated (@real) position and an authoritative one
    # before we hard-snap instead of gliding: small corrections glide, big jumps
    # (teleport / map change / initial spawn) cut.
    SNAP_DISTANCE = 3

    # Advance the authoritative target one tile in d and face that way, leaving
    # @real_x/@real_y for update_move to glide toward. Unlike Game_Character's
    # move_straight this does NOT reset @real to "one tile behind", so overlapping
    # packets accumulate into continuous motion instead of stalling/jerking.
    # Passability is re-checked locally (same map as sender) so blocked moves the
    # sender still broadcasts don't march the ghost through walls.
    def network_move(d)
      return if d == 0
      set_direction(d)
      return unless passable?(@x, @y, d)
      @x = $game_map.round_x_with_direction(@x, d)
      @y = $game_map.round_y_with_direction(@y, d)
    end

    def network_move_diagonal(horz, vert)
      if diagonal_passable?(@x, @y, horz, vert)
        @x = $game_map.round_x_with_direction(@x, horz)
        @y = $game_map.round_y_with_direction(@y, vert)
      end
      set_direction(horz) if @direction == reverse_dir(horz)
      set_direction(vert) if @direction == reverse_dir(vert)
    end

    # Authoritative position: glide for small corrections (the common case, e.g.
    # the on-stop anchor), hard-snap for big jumps.
    def network_moveto(x, y)
      # Only use local geometry/interpolation for a peer on our loaded map.
      # moveto wraps coordinates to our map size; elsewhere (or before the
      # initial map announcement) keep the exact position for later teleports.
      if not $game_map or $game_map.map_id == 0 or @map_id != $game_map.map_id
        @x = x; @y = y; @real_x = x; @real_y = y
        return
      end
      if (x - @real_x).abs + (y - @real_y).abs > SNAP_DISTANCE
        moveto(x, y)
      else
        @x = x
        @y = y
      end
    end

    # How much faster than the base glide we may go to catch up when the target
    # has pulled ahead (capped so a big gap eases in rather than teleporting).
    CATCHUP_MAX = 4.0
    # Per-frame easing of the glide multiplier toward its target (low-pass): the
    # gap is a sawtooth (each packet bumps it a tile, the glide eats it back), so
    # smoothing the multiplier instead of reacting to the raw gap removes the
    # straight-line micro-jitter and the spike on sharp turns.
    CATCHUP_SMOOTH = 0.2
    # Below this gap we don't catch up at all, so in-sync straight walking holds a
    # steady base speed instead of modulating around it.
    CATCHUP_DEADZONE = 1.25

    # Glide speed. Within the dead zone this is the normal move-speed glide
    # (linear, lands exactly). Further behind — e.g. the sender's dash outran our
    # last speed packet, or packets bunched after a network stall — we speed up
    # toward gap-proportional catch-up so continuous movement keeps the sender's
    # pace instead of trailing at a fixed (often half) speed. The gap uses
    # Chebyshev distance so a corner doesn't double-count vs a straight lag, and
    # the multiplier is low-passed so the speed changes smoothly. update_move
    # clamps to the target, so it never overshoots.
    def distance_per_frame
      base = super
      gap = [(@x - @real_x).abs, (@y - @real_y).abs].max
      target_mult = gap <= CATCHUP_DEADZONE ? 1.0 : [gap, CATCHUP_MAX].min
      @glide_mult ||= 1.0
      @glide_mult += (target_mult - @glide_mult) * CATCHUP_SMOOTH
      base * @glide_mult
    end

  end

  class Players
    # Presence payloads are shared by initial announcement and live updates.
    module Character
      def self.encode(name, index, nickname)
        [name, index, nickname].join(';')
      end

      def self.decode(data)
        fields = data.split(';', -1)
        return nil unless fields.size == 3 && !fields[1].empty?
        [fields[0], fields[1].to_i, fields[2]]
      end
    end

    module Position
      def self.encode(x, y); "#{x};#{y}"; end
      def self.decode(data)
        fields = data.split(';', -1)
        return nil unless fields.size == 2 && fields.none? { |v| v.empty? }
        fields.map { |v| v.to_i }
      end
    end

    module MapLocation
      def self.encode(id, name); "#{id};#{name}"; end
      def self.decode(data)
        fields = data.split(';', 2)
        return nil unless fields.size == 2 && !fields[0].empty?
        [fields[0].to_i, fields[1]]
      end
    end

    # Visual opacity is independent of stealth: scripts and map regions can
    # change it, and BS2 temporarily restores it during event execution.
    module Visibility
      def self.encode(opacity, transparent, stealth)
        "#{opacity};#{transparent ? 1 : 0};#{stealth ? 1 : 0}"
      end

      def self.decode(data)
        fields = data.split(';', -1)
        return nil unless fields.size == 3 && fields[0] =~ /\A\d{1,3}\z/
        return nil unless ['0', '1'].include?(fields[1]) && ['0', '1'].include?(fields[2])
        opacity = fields[0].to_i
        return nil unless opacity <= 255
        [opacity, fields[1] == '1', fields[2] == '1']
      end

      def self.for_player(player)
        encode([[player.opacity.to_i, 0].max, 255].min, player.transparent, player.bsmp_stealth?)
      end
    end

    # Both transports announce the same facts; the host additionally sends
    # PLAYER_JOINED to the newcomer. Build separate packets so callers can retain them.
    # A title-screen join has no player/actor yet; Session retries the guest announce.
    def self.announce(from_id, include_join = false)
      player = $game_player
      return false unless player && player.actor && $game_map
      announce_state(from_id, player, player.actor.name, $game_map.map_id,
        BSMP.current_location_name, include_join) { |packet| yield packet }
      true
    end

    # Replay cached peers to a late joiner, including visibility while stationary.
    # The newcomer has no character object until PLAYER_JOINED arrives first.
    def self.announce_peers(except_id)
      Runtime.players.bsmp_players.each do |id, player|
        next if id == except_id
        announce_state(id, player, player.nickname, player.map_id,
          player.location_name, true) { |packet| yield packet }
      end
    end

    def self.announce_state(from_id, player, nickname, map_id, location, include_join)
      if include_join
        yield BasicNetworkPacket.new(Protocol::PLAYER_JOINED, from_id, nickname)
      end
      [
        [Protocol::PLAYER_CHANGED_CHARACTER, Character.encode(player.character_name, player.character_index, nickname)],
        [Protocol::PLAYER_CHANGED_POS, Position.encode(player.x, player.y)],
        [Protocol::PLAYER_CHANGED_MAP, MapLocation.encode(map_id, location)],
        [Protocol::PLAYER_CHANGED_SPEED, player.move_speed.to_s],
        [Protocol::PLAYER_VISIBILITY, Visibility.for_player(player)]
      ].each { |type, data| yield BasicNetworkPacket.new(type, from_id, data) }
      true
    end

    def self.reset_visibility
      @visibility_player = @last_visibility = nil
    end

    # Runs in menus as well: an item can grant stealth without Game_Player#update.
    def self.update_visibility
      return unless Runtime.network_running? && $game_player && $game_map
      if SceneManager.scene.is_a?(Scene_MenuBase) && !Battle.is_battle_scene?
        $game_player.bsmp_refresh_menu_visibility
      end
      data = Visibility.for_player($game_player)
      return if @visibility_player.equal?($game_player) && @last_visibility == data
      @visibility_player, @last_visibility = $game_player, data
      Runtime.send_packet(BasicNetworkPacket.new(Protocol::PLAYER_VISIBILITY, 0, data))
    end

    attr_accessor :bsmp_players

    def initialize
      @bsmp_players ||= {}
    end

    def add(player_id, nickname)
      return if @bsmp_players.key?(player_id)
      new_character = Player_Character.new(player_id, "", nickname)
      @bsmp_players[player_id] = new_character

      SceneManager.scene.spriteset.add_player(new_character) if SceneManager.scene.class == Scene_Map
    end

    def delete(player_id)
      return if not @bsmp_players.key?(player_id)
      character = @bsmp_players.delete(player_id)

      SceneManager.scene.spriteset.delete_player(character) if SceneManager.scene.class == Scene_Map
    end

    # Remove every remote player (and their sprites) — used when we leave a session.
    def clear
      scene = SceneManager.scene
      if scene.is_a?(Scene_Map) and scene.spriteset
        @bsmp_players.each_value { |character| scene.spriteset.delete_player(character) }
      end
      @bsmp_players.clear
    end

    def [](player_id)
      return @bsmp_players[player_id]
    end

    # Number of OTHER players currently known (self is never in here).
    def size
      @bsmp_players.size
    end

    def move_player_real(player_id, x, y)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].move_to_real(x, y)
    end

    def move_player_straight(player_id, d, turn_ok = true)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].network_move(d)
    end

    def move_player_diagonal(player_id, horz, vert)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].network_move_diagonal(horz, vert)
    end

    def player_moveto(player_id, x, y)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].network_moveto(x, y)
    end

    def set_player_character(player_id, character_name, character_index, nickname)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].nickname = nickname
      @bsmp_players[player_id].character_name = character_name
      @bsmp_players[player_id].character_index = character_index
    end

    def set_player_map(player_id, map_id)
      return if not @bsmp_players.key?(player_id)
      player = @bsmp_players[player_id]
      player.map_id = map_id

      SceneManager.scene.spriteset.update_player(player) if SceneManager.scene.class == Scene_Map and SceneManager.scene.spriteset
    end

    def set_player_speed(player_id, speed)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].move_speed = speed
    end

    def set_player_location(player_id, location_name)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].location_name = location_name
    end

    def set_player_ping(player_id, ping)
      return if not @bsmp_players.key?(player_id)
      @bsmp_players[player_id].ping = ping
    end

  end

  class Players
    def self.on_player_joined(packet)
      BSMP.debug_log { "Player #{packet.from_id} joined" }
      Session.peer_joined(packet.from_id, packet.data)
    end

    def self.on_player_leaved(packet)
      BSMP.debug_log { "Player #{packet.from_id} leaved" }
      Session.peer_left(packet.from_id)
    end

    # Off-map steps must not be simulated against our passability/looping rules.
    # Absolute positions are accepted separately: network_moveto stores them
    # without consulting local geometry unless the peer is on our loaded map.
    def self.peer_on_loaded_map?(from_id)
      pl = BSMP::Runtime.players[from_id]
      pl && $game_map && $game_map.map_id != 0 && pl.map_id == $game_map.map_id
    end

    def self.on_player_moved(packet)
      # A menu retains the map geometry. The owner still needs every peer step
      # there; waiting for the next absolute on-stop anchor leaves AI targets stale.
      return unless peer_on_loaded_map?(packet.from_id)
      dir = packet.data.to_i
      BSMP::Runtime.players.move_player_straight(packet.from_id, dir)
    end

    def self.on_player_changed_pos(packet)
      # Keep absolute positions even off-map: the roster's teleport uses them.
      # network_moveto handles unknown/different maps without local geometry.
      pos = Position.decode(packet.data)
      return unless pos
      BSMP::Runtime.players.player_moveto(packet.from_id, *pos)
    end

    def self.on_player_changed_speed(packet)
      speed = packet.data.to_i

      # p "Player #{packet.from_id} changed move speed to #{speed}"
      BSMP::Runtime.players.set_player_speed(packet.from_id, speed)
    end

    def self.on_player_changed_character(packet)
      # No scene guard: this is plain data (graphic/nick); the sprite picks it up
      # when it exists. Dropping it off-map loses a joiner's graphic until it changes.
      fields = Character.decode(packet.data)
      return unless fields
      character_name, character_index, nickname = fields

      # Debug-only: this can arrive in bursts (e.g. a flurry of Game_Player#refresh on a
      # battle/map transition), and console writes are slow enough to visibly stutter.
      BSMP.debug_log { "Player #{packet.from_id} changed sprite to #{character_name}/#{character_index}, nick to #{nickname}" }
      BSMP::Runtime.players.set_player_character(packet.from_id, character_name, character_index.to_i, nickname)
    end

    def self.on_player_changed_map(packet)
      # No scene guard: set map_id ALWAYS (it's the visibility key). A joiner from the
      # title received its peers' CHANGED_MAP before being on a map, the guard dropped
      # it, and the peer stayed invisible (map_id 0) until they next changed maps. The
      # sprite add is handled by the spriteset reconcile once we're on the map; the
      # sprite update inside set_player_map is itself scene-guarded.
      fields = MapLocation.decode(packet.data)
      return unless fields
      map, loc = fields

      BSMP.debug_log { "Player #{packet.from_id} moved to map #{map} (#{loc})" }
      BSMP::Runtime.players.set_player_map(packet.from_id, map)
      BSMP::Runtime.players.set_player_location(packet.from_id, loc.to_s)
      # A peer just arrived on OUR map — re-announce our position so it places us at
      # once, even while we stand still (else we're invisible / offset to it until our
      # next move sends a fresh anchor).
      $game_player.send_pos_packet if $game_player and $game_map and map == $game_map.map_id
    end

    def self.on_player_moved_diag(packet)
      return unless peer_on_loaded_map?(packet.from_id)
      horz, vert = packet.data.split(';')

      BSMP::Runtime.players.move_player_diagonal(packet.from_id, horz.to_i, vert.to_i)
    end

    def self.on_player_ping(packet)
      BSMP::Runtime.players.set_player_ping(packet.from_id, packet.data.to_i)
    end

    def self.on_player_visibility(packet)
      fields = Visibility.decode(packet.data)
      player = Runtime.players[packet.from_id]
      player.apply_visibility(*fields) if fields && player
    end

    Events.register(Protocol::PLAYER_JOINED, :client => method(:on_player_joined))
    Events.register(Protocol::PLAYER_MOVED, method(:on_player_moved))
    Events.register(Protocol::PLAYER_CHANGED_POS, method(:on_player_changed_pos))
    Events.register(Protocol::PLAYER_CHANGED_SPEED, method(:on_player_changed_speed))
    Events.register(Protocol::PLAYER_CHANGED_CHARACTER, method(:on_player_changed_character))
    Events.register(Protocol::PLAYER_CHANGED_MAP, method(:on_player_changed_map))
    Events.register(Protocol::PLAYER_MOVED_DIAG, method(:on_player_moved_diag))
    Events.register(Protocol::PLAYER_LEAVED, :client => method(:on_player_leaved))
    Events.register(Protocol::PLAYER_PING, method(:on_player_ping))
    Events.register(Protocol::PLAYER_VISIBILITY, method(:on_player_visibility))
  end

end # module BSMP

class Spriteset_Map
  attr_reader :character_sprites
  attr_reader :bsmp_players

  alias bsmp_orig_initialize initialize
  alias bsmp_orig_create_characters create_characters
  alias bsmp_orig_update update

  def create_characters
    bsmp_orig_create_characters
    @bsmp_players = {}
    BSMP::Runtime.players.bsmp_players.each_value do |player|
      next if player.map_id != $game_map.map_id
      add_player(player)
    end
  end

  def update
    bsmp_orig_update
    bsmp_reconcile_players
  end

  # Self-healing: keep the on-screen sprites matching the players currently on this
  # map, and advance their interpolation. Doing add/remove only on join/leave/map
  # packets was racy -- a player joining mid-map had map_id 0 at add() time and only
  # appeared after a map change (create_characters). Reconciling every frame fixes
  # that; add_player and the dispose below are idempotent/cheap.
  def bsmp_reconcile_players
    BSMP::Runtime.players.bsmp_players.each_value do |character|
      next if character.map_id != $game_map.map_id
      add_player(character)
      character.update
    end
    @bsmp_players.keys.each do |player_id|
      player = BSMP::Runtime.players[player_id]
      next if player and player.map_id == $game_map.map_id
      sprite = @bsmp_players.delete(player_id)
      next if sprite.nil?
      @character_sprites.delete(sprite)
      sprite.dispose
    end
  end

  def add_player(player)
    return if @bsmp_players.key?(player.player_id)
    sprite = Sprite_Character.new(@viewport1, player)
    @bsmp_players[player.player_id] = sprite
    @character_sprites.push(sprite)
  end

  def delete_player(player)
    return if not @bsmp_players.key?(player.player_id)
    sprite = @bsmp_players.delete(player.player_id)
    @character_sprites.delete(sprite)
    sprite.dispose
  end

  def update_player(player)
    on_map = player.map_id == $game_map.map_id
    shown = @bsmp_players.key?(player.player_id)
    if on_map and not shown
      # joined our map
      add_player(player)
    elsif shown and not on_map
      # left our map
      delete_player(player)
    end
  end
end

class Sprite_Character

  attr_reader :nickname_sprite

  alias bsmp_orig_initialize initialize
  alias bsmp_orig_update update
  alias bsmp_orig_dispose dispose
  alias bsmp_orig_update_position update_position

  def initialize(viewport, character)
    bsmp_orig_initialize(viewport, character)
    @character_nickname = nil
  end

  def dispose
    bsmp_orig_dispose
    @nickname_sprite.dispose if @nickname_sprite
  end

  def nickname_width
    return 64
  end

  def nickname_height
    return 20
  end

  def create_nickname_sprite
    @nickname_sprite = Sprite_Base.new(self.viewport)
    @nickname_sprite.bitmap = Bitmap.new(nickname_width, nickname_height)
    @nickname_sprite.bitmap.font.size = 21
    @nickname_sprite.x = self.x - nickname_width / 2
    @nickname_sprite.y = self.y - 32 - nickname_height
    # Above ALL map content in this viewport — character sprites (screen_z up to ~200) and
    # "above-priority" / star tiles (tree tops, roofs, signs) that otherwise drew over the
    # nick. Still below scene windows (those live in a separate viewport).
    @nickname_sprite.z = 1000
  end

  def nickname_changed?
    return @character_nickname != @character.nickname
  end

  def update
    bsmp_orig_update
    update_nickname if nickname_changed?
    # Only show the floating nickname while in a co-op session — hide it in single-player
    # (the local player still carries a nickname, so the sprite would otherwise show solo).
    @nickname_sprite.visible = BSMP::Runtime.network_running? if @nickname_sprite
  end

  def update_nickname
    @character_nickname = @character.nickname

    create_nickname_sprite if not @nickname_sprite
    @nickname_sprite.bitmap.fill_rect(0, 0, @nickname_sprite.bitmap.width, @nickname_sprite.bitmap.height, Color.new(0, 0, 0, 0))

    off_x = [0, @nickname_sprite.bitmap.width - @nickname_sprite.bitmap.text_size(@character_nickname).width].max / 2
    @nickname_sprite.bitmap.draw_text(off_x, 0, @nickname_sprite.bitmap.width, @nickname_sprite.bitmap.height, @character_nickname)
  end

  def update_position
    bsmp_orig_update_position
    if @nickname_sprite
      @nickname_sprite.x = self.x - nickname_width / 2
      @nickname_sprite.y = self.y - 32 - nickname_height
    end
  end

  def character_pos_changed?
    @old_x != self.x or @old_y != self.y
  end

  def update_nickname_pos
    @nickname_sprite.x = self.x - nickname_width / 2
    @nickname_sprite.y = self.y - 32 - nickname_height
  end

end

class Game_Player

  # Stealth and its opacity update belong to BS2's optional symbol AI script.
  def bsmp_stealth?; false; end
  def bsmp_refresh_menu_visibility; end
  alias bsmp_stealth? stealth? if method_defined?(:stealth?)
  alias bsmp_refresh_menu_visibility update_symbol_opacity if method_defined?(:update_symbol_opacity)

  alias bsmp_orig_update update
  alias bsmp_orig_refresh refresh
  alias bsmp_orig_move_straight move_straight
  alias bsmp_orig_move_diagonal move_diagonal

  attr_accessor :last_real_move_speed

  def update
    last_moving = moving?
    bsmp_orig_update
    bsmp_update_network_state(last_moving)
  end

  def bsmp_update_network_state(last_moving)
    send_pos_packet if last_moving and not moving?
    # Just arrived on a new map: announce our (now settled) position so peers already
    # here see us at once, even if we never take a step. Game_Map#setup runs BEFORE
    # the transfer's moveto, so its coords are stale — do it here, post-transfer.
    if BSMP::Runtime.network_running? and $game_map and @bsmp_last_map != $game_map.map_id
      @bsmp_last_map = $game_map.map_id
      send_pos_packet
    end
    if @last_real_move_speed != real_move_speed
      @last_real_move_speed = real_move_speed
      send_speed_packet
    end
  end

  def refresh
    bsmp_orig_refresh
    bsmp_send_character
  end

  def bsmp_send_character
    return if not BSMP::Runtime.network_running?
    # Game_Player#refresh fires in bursts (party/leader changes, transfers, battle entry),
    # almost always with the SAME graphic/nick — broadcasting each one floods peers (and
    # their console logging) and visibly stutters on a battle transition. Send only when
    # it actually changed.
    sig = BSMP::Players::Character.encode(@character_name, @character_index, self.actor ? self.actor.name : '')
    return if sig == @bsmp_last_char_sig
    @bsmp_last_char_sig = sig
    BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::PLAYER_CHANGED_CHARACTER, 0, sig))
  end

  def move_straight(d, turn_ok = true)
    bsmp_orig_move_straight(d, turn_ok) if not $disable_player_move

    return if not BSMP::Runtime.network_running?
    packet = BasicNetworkPacket.new(BSMP::Protocol::PLAYER_MOVED, 0, d.to_s)
    BSMP::Runtime.send_packet(packet)
  end

  def move_diagonal(horz, vert)
    bsmp_orig_move_diagonal(horz, vert)

    return if not BSMP::Runtime.network_running?
    packet = BasicNetworkPacket.new(BSMP::Protocol::PLAYER_MOVED_DIAG, 0, "#{horz};#{vert}")
    BSMP::Runtime.send_packet(packet)
  end

  def send_pos_packet
    return if not BSMP::Runtime.network_running?
    packet = BasicNetworkPacket.new(BSMP::Protocol::PLAYER_CHANGED_POS, 0, BSMP::Players::Position.encode(self.x, self.y))
    BSMP::Runtime.send_packet(packet)
  end

  def send_speed_packet
    return if not BSMP::Runtime.network_running?
    packet = BasicNetworkPacket.new(BSMP::Protocol::PLAYER_CHANGED_SPEED, 0, self.real_move_speed.to_s)
    BSMP::Runtime.send_packet(packet)
  end

  def bsmp_enable_nickname
    @nickname = $game_party.battle_members[0].name
  end

end

class Game_Character

  attr_accessor :nickname

end

class Scene_Map

  attr_reader :spriteset

end

class Game_Map

  alias bsmp_orig_setup setup

  def setup(map_id)
    bsmp_orig_setup(map_id)
    # Note: ownership re-evaluation lives in the Scene_Base#update polling path
    # (one level up), not here. Some BS2 mods redefine Game_Map#setup without
    # preserving aliases, which would blow this hook away; the polling fallback is
    # independent and idempotent on the same map_id, so it covers every case.
    return if not BSMP::Runtime.network_running?
    BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::PLAYER_CHANGED_MAP, 0, BSMP.current_map_payload))
  end

end

BSMP::Session.on(:peer_joined) { |id, nickname| BSMP::Runtime.players.add(id, nickname) }
BSMP::Session.on(:peer_left) { |id| BSMP::Runtime.players.delete(id) }
BSMP::Session.on(:disconnected) { |reason| BSMP::Runtime.players.clear }
BSMP::Session.on(:connected) { BSMP::Players.reset_visibility }
BSMP::Session.on(:disconnected) { BSMP::Players.reset_visibility }
