# BSMP WorldSync — live world-fact handlers and shared anti-echo operation.

$imported ||= {}
if not $imported["IDL-BSMP-WorldSync"]
$imported["IDL-BSMP-WorldSync"] = "1.0"

if defined?(BSMP)
module BSMP
  module WorldSync
    # --- live world-state facts (applied with the anti-echo guard) ---

    def self.on_switch_changed(packet)
      id, val = packet.data.split(';')
      apply_fact { $game_switches[id.to_i] = (val.to_i != 0) }
    end

    def self.on_variable_changed(packet)
      id, value = BSMP::World.decode_variable_fact(packet.data)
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
      $bsmp_applying_fact = true
      yield
    ensure
      $bsmp_applying_fact = false
    end


    Events.register(Protocol::SWITCH_CHANGED, method(:on_switch_changed))
    Events.register(Protocol::VARIABLE_CHANGED, method(:on_variable_changed))
    Events.register(Protocol::SELF_SWITCH_CHANGED, method(:on_self_switch_changed))
  end
end

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-WorldSync"]
