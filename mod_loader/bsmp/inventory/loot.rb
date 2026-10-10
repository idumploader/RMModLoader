#==============================================================================
# BSMP Loot — host-owned distribution of event and battle rewards. By default
# everyone receives a copy. In :single mode ordinary items stay with the finder
# (story author / battle host); key items and gold still reach everyone. Personal
# sources (shops, character choice, local refills) retain their own rules.
#
# Deterministic, sender-broadcast with anti-echo (good for fixed loot). Only
# gains (positive amounts) are instanced, not removals. Loads after the game's
# Game_Interpreter (and mods that reopen these commands), so aliases wrap the
# final versions.
#
# Exception: some common events grant items as a PERSONAL, repeatable action that
# happens to use these same commands — the Estus/flask refill on bonfire rest and
# on death. Those must NOT instance to others (it dups flasks). They're tagged via
# Config::PERSONAL/SHARED_COMMON_EVENT_IDS; the interpreter running such a CE (and
# any CE it calls) carries @bsmp_local_ce, and bsmp_broadcast_loot skips while set.
#==============================================================================

#==============================================================================
# ■ BSMP::Loot — host-side chest-claim arbiter (item-dupe guard)
#==============================================================================
# Two players can open the SAME chest within one RTT window — before either's self-switch
# propagates to gate the other's page — and each grants + broadcasts, doubling the loot.
# The host serializes by (map, event): the first claimer wins and the host emits ONE
# LOOT_GAIN to its recipients; later competing claims are dropped. Entries self-expire after a
# few seconds (the window only needs to outlast self-switch propagation), keeping it
# cross-map / NG+ safe with no reset hook. Key is the chest's placement (map, event) — NOT
# the loot contents — so hundreds of chests with identical loot stay independent.
module BSMP
  module Loot
    @applying_loot = false
    class << self
      attr_accessor :applying_loot
    end

    # Kept by Loot, not Settings: a guest adopts the host's session policy.
    def self.mode; @mode || :everyone; end
    def self.capture_mode
      @mode = BSMP.settings.loot_mode == :single ? :single : :everyone
    end

    def self.shared_gain?(type, id)
      mode == :everyone || type == 3 || Inventory.key_item?(Inventory.item(type, id))
    end

    module Message
      def self.encode(fields); fields.join(';'); end
      def self.decode(data, claim = false)
        return unless data.is_a?(String) && data.bytesize <= 128
        fields = data.split(';', -1)
        return unless fields.size == (claim ? 5 : 3) && fields.all? { |s| s =~ /\A\d{1,10}\z/ }
        type, id, amount, map, event = fields.map { |s| s.to_i }
        return unless (0..3).include?(type) && amount > 0 && amount <= 99999999
        return unless type == 3 ? id == 0 : !!Inventory.item(type, id)
        return if claim && (map <= 0 || event <= 0)
        claim ? [type, id, amount, map, event] : [type, id, amount]
      end
    end

    # Current host keys only, copied additively on join/resync. Personal keys are
    # not removed; consuming a key keeps the game's existing event semantics.
    def self.dump_policy
      keys = $game_party ? $game_party.items.select { |item| Inventory.key_item?(item) } : []
      ([mode.to_s] + keys.map { |item| "#{item.id},#{$game_party.item_number(item)}" }).join(';')
    end

    def self.load_policy(data)
      fields = data.split(';')
      return unless %w[everyone single].include?(fields[0])
      @mode = fields.shift.to_sym
      fields.each do |entry|
        next unless entry =~ /\A(\d+),(\d+)\z/
        item, count = Inventory.item(0, $1.to_i), $2.to_i
        next unless Inventory.key_item?(item) && $game_party
        missing = [count, $game_party.max_item_number(item)].min - $game_party.item_number(item)
        $game_party.gain_item(item, missing) if missing > 0
      end
    end

    # Grant our own copy of loot another player picked up (instanced loot). Runs the
    # real interpreter command on a throwaway interpreter so the game's own
    # command_* hooks fire (item-get popup, any other mod) exactly as if the event
    # granted it here. @params mimics a constant increase: see operate_value.
    # Guarded so the command's own broadcast hook doesn't re-broadcast.
    def self.on_loot_gain(packet)
      fields = Message.decode(packet.data)
      apply_loot_gain(*fields) if fields
    end

    def self.receive_shared_gain(packet)
      fields = Message.decode(packet.data)
      return unless fields && shared_gain?(fields[0], fields[1])
      Runtime.server.clients.each do |client|
        next if client.user_id == packet.from_id
        Runtime.server.send_control(client.user_id, Protocol::LOOT_GAIN, Message.encode(fields))
      end
      apply_loot_gain(*fields)
    end

    # Grant one copy of a loot gain on THIS peer (type 0=item 1=weapon 2=armor 3=gold).
    # Factored out of on_loot_gain so the host's loot-claim arbiter (loot.rb) can apply a
    # winning claim locally with the same item-get popup / command hooks. Runs on a
    # throwaway interpreter (event_id 0, so it never re-enters the claim path);
    # BSMP::Loot.applying_loot suppresses the command's own re-broadcast.
    def self.apply_loot_gain(type, id, amount)
      return if amount <= 0
      BSMP::Loot.applying_loot = true
      begin
        interp = Game_Interpreter.new
        case type
        when 0 then interp.bsmp_run_gain(:command_126, [id, 0, 0, amount])
        when 1 then interp.bsmp_run_gain(:command_127, [id, 0, 0, amount, false])
        when 2 then interp.bsmp_run_gain(:command_128, [id, 0, 0, amount, false])
        when 3 then interp.bsmp_run_gain(:command_125, [0, 0, amount])
        end
      ensure
        BSMP::Loot.applying_loot = false
      end
    end

    # A peer earned a world-unique covenant token: grant our own copy. add_spirit is
    # idempotent (no dup); apply_fact's guard stops our own add_spirit hook re-broadcasting.
    def self.on_spirit_gain(packet)
      return if $game_party.nil? or not $game_party.respond_to?(:add_spirit)
      WorldSync.apply_fact { $game_party.add_spirit(packet.data.to_i) }
    end

    TTL_FRAMES = 300   # ~5s @ 60fps
    @owner = {}        # { [map, event] => claimer (a peer id, or :host for the host's own open) }
    @stamp = {}        # { [map, event] => Graphics.frame_count at first claim }

    class << self
      # First claimer of (map,event) wins; that same claimer's later calls (a multi-item
      # chest fires 12X several times) also pass; a DIFFERENT claimer is rejected. Expired
      # entries are pruned first so a respawn / NG+ re-open isn't wrongly blocked.
      def host_claim(map_id, event_id, claimer)
        key = [map_id, event_id]
        prune
        return @owner[key] == claimer if @owner.key?(key)
        @owner[key] = claimer
        @stamp[key] = Graphics.frame_count
        true
      end

      def reset_session
        @owner.clear
        @stamp.clear
        @mode = :everyone
      end

      def prune
        now = Graphics.frame_count
        @stamp.keys.each do |k|
          t = @stamp[k]
          if t.nil? or now - t > TTL_FRAMES or now < t  # expired, or frame counter reset
            @owner.delete(k); @stamp.delete(k)
          end
        end
      end

      # A winning guest receives a private ordinary drop in single mode. Shared
      # gains still include the host and every guest, including the claimer.
      def on_loot_claim(packet)
        return unless BSMP.host?
        return unless BSMP::Runtime.network_running?
        fields = Message.decode(packet.data, true)
        return unless fields
        type, id, amount, map_id, event_id = fields
        return unless host_claim(map_id, event_id, packet.from_id)
        data = Message.encode([type, id, amount])
        if shared_gain?(type, id)
          Runtime.send_packet(BasicNetworkPacket.new(Protocol::LOOT_GAIN, 0, data))
          apply_loot_gain(type, id, amount)
        else
          Runtime.server.send_control(packet.from_id, Protocol::LOOT_GAIN, data)
        end
      end
    end
  end
end

BSMP::Events.register(BSMP::Protocol::LOOT_GAIN,
  :server => BSMP::Loot.method(:receive_shared_gain), :client => BSMP::Loot.method(:on_loot_gain))
BSMP::Events.register(BSMP::Protocol::SPIRIT_GAIN, BSMP::Loot.method(:on_spirit_gain))
BSMP::Events.register(BSMP::Protocol::LOOT_CLAIM, :server => BSMP::Loot.method(:on_loot_claim))

class Game_Interpreter

  alias bsmp_orig_command_125 command_125
  def command_125
    amount = operate_value(@params[0], @params[1], @params[2])
    return if bsmp_loot_claim_handled?(3, 0, amount)
    bsmp_orig_command_125
    bsmp_broadcast_loot(3, 0, amount)
  end

  alias bsmp_orig_command_126 command_126
  def command_126
    amount = operate_value(@params[1], @params[2], @params[3])
    return if bsmp_skip_story_loot?(0, @params[0], amount)
    return if bsmp_loot_claim_handled?(0, @params[0], amount)
    bsmp_orig_command_126
    bsmp_broadcast_loot(0, @params[0], amount)
  end

  alias bsmp_orig_command_127 command_127
  def command_127
    amount = operate_value(@params[1], @params[2], @params[3])
    return if bsmp_skip_story_loot?(1, @params[0], amount)
    return if bsmp_loot_claim_handled?(1, @params[0], amount)
    bsmp_orig_command_127
    bsmp_broadcast_loot(1, @params[0], amount)
  end

  alias bsmp_orig_command_128 command_128
  def command_128
    amount = operate_value(@params[1], @params[2], @params[3])
    return if bsmp_skip_story_loot?(2, @params[0], amount)
    return if bsmp_loot_claim_handled?(2, @params[0], amount)
    bsmp_orig_command_128
    bsmp_broadcast_loot(2, @params[0], amount)
  end

  # Recompute locality for every new list; command_117 also inherits it from the
  # caller. Never leak a personal grant onto the next event of this interpreter.
  alias bsmp_orig_setup_loot setup
  def setup(*args)
    bsmp_orig_setup_loot(*args)
    @bsmp_local_ce = BSMP::WorldPolicy.local_map_loot?(@map_id, @event_id)
    @bsmp_personal_loot = @bsmp_local_ce
  end

  # Full override of BS2's command_117 (39 - Game_Interpreter): it runs the called
  # common event on a SYNCHRONOUS child (child.run) and keeps `child` in a local
  # var an alias can't reach. We replicate it verbatim and tag the child
  # @bsmp_local_ce when the CE is a "local" one (Config::*_COMMON_EVENT_IDS) or when
  # WE already are, so nested CEs inherit it. The tag is per-interpreter (NOT a
  # global) so it survives the CE's ShowText/wait Fiber.yields without leaking onto
  # other interpreters. Item/gold gains inside a local CE then stay per-peer (Souls
  # Estus refill on bonfire rest / death) instead of dup-instancing via
  # bsmp_broadcast_loot below.
  def command_117
    common_event = $data_common_events[@params[0]]
    if common_event
      child = Game_Interpreter.new(@depth + 1)
      child.setup(common_event.list, same_map? ? @event_id : 0)
      # Explicit interpreter-local inheritance works on RGSS's cut-down Ruby
      # 1.9.2 and cannot leak across Fiber.yield to parallel events.
      child.instance_variable_set(:@bsmp_autorun_context, @bsmp_autorun_context)
      child.instance_variable_set(:@bsmp_story_path,
        "#{@bsmp_story_path}/#{@index}:#{@params[0]}") if @bsmp_story_path
      child.instance_variable_set(:@bsmp_local_ce, @bsmp_local_ce || BSMP::WorldPolicy.local_ce?(@params[0]))
      child.instance_variable_set(:@bsmp_personal_loot, @bsmp_personal_loot || BSMP::WorldPolicy.local_ce?(@params[0]))
      # Co-op death/loss mirror: when the battle authority's real IfLose
      # calls a SHARED common event (death), tell every other peer to run the same
      # one. Gated on !@bsmp_local_ce so a peer REPLAYING a received mirror (its run
      # is loot-local) can't re-broadcast and loop. A non-shared loss broadcasts
      # nothing, so guests no longer wrongly die on scripted cutscene losses.
      if BSMP::WorldPolicy.shared_ce?(@params[0]) and not @bsmp_local_ce and BSMP::Runtime.network_running?
        BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::MIRROR_CE, 0, @params[0].to_s))
      end
      child.run
    end
  end

  # type: 0=item 1=weapon 2=armor 3=gold. Only positive (gains) are instanced; not
  # while applying a received loot fact (anti-echo) and only when networked.
  def bsmp_broadcast_loot(type, id, amount)
    return if amount <= 0
    return if @bsmp_local_ce  # inside a personal/death CE: items stay on this peer
    return if BSMP::Loot.applying_loot or not BSMP::Runtime.network_running?
    return unless BSMP::Loot.shared_gain?(type, id)
    data = BSMP::Loot::Message.encode([type, id, amount])
    BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::LOOT_GAIN, 0, data))
  end

  # Mirrored stories may reach a grant far apart in time, beyond the chest claim
  # window. Only their author receives single-copy rewards. Personal refills and
  # character choices retain their per-player behavior even inside a story.
  def bsmp_skip_story_loot?(type, id, amount)
    return false if amount <= 0 || @bsmp_personal_loot || BSMP::Loot.applying_loot
    run = @bsmp_autorun_context
    BSMP::Runtime.network_running? && run && run[:mirror] &&
      !BSMP::Loot.shared_gain?(type, id)
  end

  # Claimable loot = a real chest/pickup we can arbitrate: networked, NOT mid-apply of a
  # received gain, NOT a personal/death CE, tied to a map event, out of battle (battle
  # rewards are already host-authoritative). Doors/NPCs carry no 12X grant command so they
  # never reach here — the personal-vs-world split falls out for free.
  def bsmp_claimable_loot?
    return false unless BSMP::Runtime.network_running?
    return false if BSMP::Loot.applying_loot or @bsmp_local_ce
    return false if @event_id.nil? or @event_id <= 0
    return false if $game_party and $game_party.in_battle
    true
  end

  # Route a claimable grant through the host arbiter to kill the same-chest dupe race
  # (two players open one chest within an RTT window, before its self-switch propagates).
  # Returns true if HANDLED (caller must NOT grant locally): the host LOST the claim (another
  # peer already took this chest this window), or a non-host DEFERRED to the host. Returns
  # false to grant + broadcast normally (not claimable, or the host WON the claim).
  def bsmp_loot_claim_handled?(type, id, amount)
    return false unless bsmp_claimable_loot?
    return false if amount <= 0
    if BSMP.host?
      return false if BSMP::Loot.host_claim($game_map.map_id, @event_id, :host)  # won -> grant+broadcast
      true                                                                        # lost -> drop
    else
      BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::LOOT_CLAIM, 0,
        BSMP::Loot::Message.encode([type, id, amount, $game_map.map_id, @event_id])))
      true   # deferred: the host applies it and echoes one LOOT_GAIN back to us
    end
  end

  # Apply a received loot gain by running the real command on this (throwaway)
  # interpreter, with @params shaped as a constant increase. Honors the game's own
  # command_* hooks (popup etc.). The re-broadcast is suppressed by BSMP::Loot.applying_loot.
  def bsmp_run_gain(command_id, params)
    @params = params
    send(command_id)
  end

end

#==============================================================================
# ■ Game_Party — broadcast world-unique covenant tokens (spirits)
#==============================================================================
# add_spirit is a Script call (CE817 on covenant level-up), not a ChangeItems command,
# so the loot hooks above miss it. The token should reach every co-op player. Broadcast on
# EVERY grant — not just a locally-new one: when the granter already owns the token the add
# is a no-op here but the OTHER peer may still lack it, so it must hear about it. The
# receiver's add_spirit is idempotent (no dup), and apply_fact's guard stops the echo. Never
# rebroadcast while applying a received fact/snapshot, never offline.
class Game_Party
  # Guard: add_spirit is BS2's covenant system; in a game without it, aliasing a method
  # that doesn't exist would raise at load and break this whole script. Skip cleanly.
  if method_defined?(:add_spirit)
    alias bsmp_orig_add_spirit add_spirit
    def add_spirit(spirit_id)
      bsmp_orig_add_spirit(spirit_id)
      if not BSMP::WorldSync.applying_fact and BSMP::Runtime.network_running?
        BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::SPIRIT_GAIN, 0, spirit_id.to_s))
      end
    end
  end
end

BSMP::Session.on(:disconnected) { |reason| BSMP::Loot.reset_session }
BSMP::Session.on(:connected) { BSMP::Loot.capture_mode }
BSMP::WorldSnapshot.register_extra(:loot, BSMP::Loot.method(:dump_policy), BSMP::Loot.method(:load_policy))
