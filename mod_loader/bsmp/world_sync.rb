# BSMP WorldSync — live world-fact handlers and shared anti-echo operation.

# Runtime-only snapshots: never attach these to a saved Game_Variables object.
module BSMP::VariableArraySnapshots
  @owner = nil
  @values = {}

  def self.for_variables(owner)
    if !@owner.equal?(owner)
      @owner = owner
      @values = {}
    end
    @values
  end

  def self.copy(value)
    case value
    when Array
      value.map { |entry| copy(entry) }
    when String
      value.dup
    else
      value
    end
  end
end

module BSMP
  module WorldSync
    class << self
      attr_accessor :applying_fact, :switch_filter
    end

    # Live variable facts use exactly the same value codec as world snapshots.
    # The packet's payload is binary: unsigned variable id, then one typed value.
    def self.encode_variable_fact(id, value)
      w = "".force_encoding("ASCII-8BIT")
      WorldSnapshot.write_uint(w, id)
      WorldSnapshot.encode_value(w, value)
      w
    end

    def self.decode_variable_fact(data)
      r = WorldSnapshot::Reader.new(data)
      [r.uint, WorldSnapshot.decode_value(r)]
    end

    # --- live world-state facts (applied with the anti-echo guard) ---

    def self.on_switch_changed(packet)
      id, val = packet.data.split(';')
      apply_fact { $game_switches[id.to_i] = (val.to_i != 0) }
    end

    def self.on_variable_changed(packet)
      id, value = BSMP::WorldSync.decode_variable_fact(packet.data)
      apply_fact { $game_variables[id] = value }
    end

    def self.on_self_switch_changed(packet)
      map_id, event_id, ch, val = packet.data.split(';')
      # Debug-only: a world-snapshot apply / flag-heavy event sends these in bursts, and
      # BSMP.log is file I/O — logging each visibly stalls. (Pairs with the send-side gate.)
      BSMP.debug_log { "recv self_switch [#{map_id},#{event_id},#{ch}]=#{val}" }
      apply_fact { $game_self_switches[[map_id.to_i, event_id.to_i, ch]] = (val.to_i != 0) }
    end

    # Apply a received world fact without the setter hooks re-broadcasting it.
    def self.apply_fact
      @applying_fact = true
      yield
    ensure
      @applying_fact = false
    end

    Events.register(Protocol::SWITCH_CHANGED, method(:on_switch_changed))
    Events.register(Protocol::VARIABLE_CHANGED, method(:on_variable_changed))
    Events.register(Protocol::SELF_SWITCH_CHANGED, method(:on_self_switch_changed))
  end
end

BSMP::WorldSync.applying_fact = false
BSMP::WorldSync.switch_filter = nil

# --- Live world-state sync: broadcast a fact whenever a SHARED flag is written
# locally. The anti-echo guard (BSMP::WorldSync.applying_fact) suppresses re-broadcast while
# we're applying a received fact / world snapshot. self-switches are all shared.

class Game_Switches
  alias bsmp_orig_set []=
  def []=(switch_id, value)
    bsmp_orig_set(switch_id, value)
    return if BSMP::WorldSync.applying_fact
    return if not BSMP::Runtime.network_running?
    return if not BSMP::WorldPolicy.shared_switch?(switch_id)
    # Per-map-event filter (set by command_121 below from Config::PERSONAL_MAP_EVENTS):
    # :on_only keeps an OFF write LOCAL — the ferry dock's transient "I'm standing here"
    # toggle, vs the ON write which carries the durable "dock discovered" world fact.
    return if BSMP::WorldSync.switch_filter == :on_only and not value
    BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::SWITCH_CHANGED, 0, "#{switch_id};#{value ? 1 : 0}"))
  end
end

class Game_Variables
  def bsmp_array_snapshots
    # Discard the serialized cache carried by saves made with the old code.
    remove_instance_variable(:@bsmp_array_facts) if instance_variable_defined?(:@bsmp_array_facts)
    BSMP::VariableArraySnapshots.for_variables(self)
  end

  alias bsmp_orig_set []=
  def []=(variable_id, value)
    bsmp_orig_set(variable_id, value)
    snapshots = bsmp_array_snapshots
    shared = BSMP::WorldPolicy.shared_variable?(variable_id)
    if value.is_a?(Array) && shared
      # Also remember incoming facts, so polling does not echo them back.
      snapshots[variable_id] = BSMP::VariableArraySnapshots.copy(value)
    else
      snapshots.delete(variable_id)
    end
    return if BSMP::WorldSync.applying_fact
    return if not BSMP::Runtime.network_running?
    return if not shared
    data = BSMP::WorldSync.encode_variable_fact(variable_id, value)
    BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::VARIABLE_CHANGED, 0, data))
  end

  # In-place array mutations bypass []=. Compare independent snapshots first;
  # serialize only changed arrays. Keep the ordinary scan, without an ID registry.
  def bsmp_poll_array_changes
    snapshots = bsmp_array_snapshots
    return if not BSMP::Runtime.network_running?
    @data.each_with_index do |value, id|
      next if not value.is_a?(Array) or not BSMP::WorldPolicy.shared_variable?(id)
      # eql? distinguishes Integer from Float, as does the network value codec.
      next if snapshots.key?(id) && snapshots[id].eql?(value)
      data = BSMP::WorldSync.encode_variable_fact(id, value)
      snapshots[id] = BSMP::VariableArraySnapshots.copy(value)
      BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::VARIABLE_CHANGED, 0, data))
    end
  end
end

class Game_SelfSwitches
  alias bsmp_orig_set []=
  def []=(key, value)
    bsmp_orig_set(key, value)
    # Debug-only: fires on EVERY self-switch write — including the hundreds set while
    # APPLYING a world snapshot / live deltas (the guard below only stops re-broadcast,
    # not this log). debug_log's block form keeps the message unbuilt unless debug is
    # on, so a snapshot apply / flag-heavy battle event pays nothing here when off.
    BSMP.debug_log { "set self_switch #{key.inspect}=#{value} applying=#{BSMP::WorldSync.applying_fact} net=#{BSMP::Runtime.network_running?}" }
    return if BSMP::WorldSync.applying_fact
    return if not BSMP::Runtime.network_running?
    # A shared-cutscene event's self-switch is the per-peer "I watched it" latch —
    # keep it LOCAL so the first viewer doesn't flip everyone else past the scene
    # (the event itself runs on every peer; see world_events.rb / Config::SHARED_CUTSCENE_EVENTS).
    return if BSMP::WorldPolicy.shared_cutscene_event?(key[0], key[1])
    BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::SELF_SWITCH_CHANGED, 0, "#{key[0]};#{key[1]};#{key[2]};#{value ? 1 : 0}"))
  end
end

# command_121 = "Control Switches". A MAP event listed in Config::PERSONAL_MAP_EVENTS gets
# its switch broadcast filtered (see the dock note there): we set BSMP::WorldSync.switch_filter for the
# duration of this ONE command so Game_Switches#[]= above can drop the per-player direction.
# command_121 is synchronous (no Fiber.yield, unlike a CE that ShowTexts), so the guard can't
# leak across a yield; the ensure clears it even if the set raises. event_id 0 (common events)
# never matches, so NG+'s CE18 mass reset is unaffected and its dock OFF still propagates.
class Game_Interpreter
  alias bsmp_orig_command_121 command_121
  def command_121
    mode = $game_map ?
             BSMP::WorldPolicy.personal_map_event_mode($game_map.map_id, @event_id) : nil
    return bsmp_orig_command_121 unless mode
    BSMP::WorldSync.switch_filter = mode
    begin
      bsmp_orig_command_121
    ensure
      BSMP::WorldSync.switch_filter = nil
    end
  end
end
