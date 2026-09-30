# Limited story execution on top of AutorunMirror. The map owner decides shared
# branches, variable results and transfers; viewers run their own presentation
# and personal consequences. STORY_INTERPRETER_PAGES defines entry points;
# StorySequence selects further autoruns, retaining this run and its table view.
module BSMP
  module StoryInterpreter
    class Cancelled < StandardError; end
    MAX_STEPS = 4096
    @origins, @runs, @view = {}, {}, nil

    def self.profile?(map, event, page)
      Config::STORY_INTERPRETER_PAGES.include?([map, event, page])
    end

    # Observe even when the lobby host is on another map. The existing
    # AUTORUN_START route authenticates map ownership before reaching this hook.
    # Subsequent steps belong to this run's author, even after it leaves that map.
    def self.observe_start(packet)
      fields = packet.data.to_s.split(';')
      return unless fields.size == 4 && fields[0, 3].all? { |s| s =~ /\A\d+\z/ }
      return unless profile?(*fields[0, 3].map { |s| s.to_i })
      observe_run(packet.from_id, fields[3])
    end

    def self.observe_run(author, token)
      @origins[[author, token]] ||= { :open => true, :seen => {} }
    end

    def self.attach(run, event, page)
      return unless profile?(run[:map], event, page)
      start(run, event, page)
    end

    # The caller must authenticate the start: map ownership for autoruns, or the
    # host's completed gathering for a named gate. Continuations share this run.
    def self.start(run, event, page)
      origin = @origins[[run[:source], run[:token]]]
      return false if origin && origin[:attached]
      origin[:attached] = true if origin
      run[:story] = { :mirror => run[:mirror], :steps => {}, :counts => {}, :seen => {},
        :switches => {}, :variables => {}, :self_switches => {}, :transfers => 0 }
      run[:entry] = [run[:map], event, page]
      @runs[[run[:source], run[:token]]] = run
      StoryVotes.capture_members(run)
      BSMP.debug_log { "story start #{run[:map]}/#{event}/#{page} run=#{run[:token]} mirror=#{run[:mirror]}" }
      true
    end

    def self.encode(token, key, kind, value)
      data = ''.force_encoding('ASCII-8BIT')
      WorldSnapshot.encode_value(data, [token, key, kind, value])
      data
    end

    def self.decode_envelope(packet)
      return unless packet.data.is_a?(String) && packet.data.bytesize <= 65536
      reader = WorldSnapshot::Reader.new(packet.data)
      value = read_value(reader)
      return unless reader.eof? && value.is_a?(Array) && value.size == 4
      token, key, kind, payload = value
      return unless token.is_a?(String) && key.is_a?(String) && key.size <= 1024
      return unless kind.is_a?(String)
      value
    rescue ArgumentError, TypeError, RangeError
      nil
    end

    def self.decode(packet)
      value = decode_envelope(packet)
      return unless value
      token, key, kind, payload = value
      valid = case kind
      when 'branch' then payload == true || payload == false
      when 'battle' then [0, 1, 2].include?(payload)
      when 'continuation'
        payload.nil? || (payload.is_a?(Array) && payload.size == 3 &&
          payload.all? { |v| v.is_a?(Integer) } &&
          payload[0] > 0 && payload[1] > 0 && payload[2] >= 0)
      when 'transfer'
        payload.is_a?(Array) && payload.size == 6 &&
          payload.all? { |v| v.is_a?(Integer) } && payload[0] == 0 && payload[1] > 0
      when 'variables'
        payload.is_a?(Array) && payload.size <= 2000 && payload.all? { |entry|
          entry.is_a?(Array) && entry.size == 2 && entry[0].is_a?(Integer) && entry[0] > 0 }
      when 'end', 'cancel' then payload.nil? && key.empty?
      else false
      end
      value if valid
    rescue ArgumentError, TypeError, RangeError
      nil
    end

    def self.author_active?(author, token)
      origin = @origins[[author, token]]
      local = @runs[[nil, token]]
      (origin && origin[:open]) || (local && local[:author] == author && !local[:cancelled])
    end

    # Same typed wire values as WorldSnapshot, with bounds before allocation.
    # A truncated/invalid step must be rejected instead of breaking the net pump.
    def self.read_uint(reader)
      result = 0
      10.times do |i|
        byte = reader.u8
        raise ArgumentError, 'truncated integer' unless byte
        result |= (byte & 127) << (i * 7)
        return result if byte < 128
      end
      raise ArgumentError, 'oversized integer'
    end

    def self.read_bytes(reader, size)
      raise ArgumentError, 'oversized value' if size > 65536
      value = reader.bytes(size)
      raise ArgumentError, 'truncated value' unless value.bytesize == size
      value
    end

    def self.read_value(reader, depth = 0)
      raise ArgumentError, 'nested value limit' if depth > 8
      case reader.u8
      when 0
        value = read_uint(reader)
        value.even? ? value >> 1 : -((value + 1) >> 1)
      when 1 then read_bytes(reader, read_uint(reader)).force_encoding('UTF-8')
      when 2
        size = read_uint(reader)
        raise ArgumentError, 'array limit' if size > 4096
        Array.new(size) { read_value(reader, depth + 1) }
      when 3 then true
      when 4 then false
      when 5 then nil
      when 6 then read_bytes(reader, 8).unpack('E')[0]
      else raise ArgumentError, 'invalid value tag'
      end
    end

    def self.allowed?(packet)
      message = decode(packet)
      origin = message && @origins[[packet.from_id, message[0]]]
      origin && origin[:open] && origin[:seen].size < MAX_STEPS
    end

    def self.receive(packet)
      return unless Runtime.network_running? && allowed?(packet)
      token, key, kind, value = decode(packet)
      origin = @origins[[packet.from_id, token]]
      run = @runs[[packet.from_id, token]]
      BSMP.debug_log { "story step recv run=#{token} author=#{packet.from_id} key=#{key.inspect} kind=#{kind} attached=#{!!run}" }
      if kind == 'end' || kind == 'cancel'
        origin[:open] = false
        if run
          run[:story][:ended] = true
          run[:cancelled] = true if kind == 'cancel'
        end
      else
        return if origin[:seen][key]
        origin[:seen][key] = true
        run[:story][:steps][key] = [kind, value] if run && !run[:cancelled]
      end
    end

    def self.publish(run, key, kind, value)
      BSMP.debug_log { "story step send run=#{run[:token]} key=#{key.inspect} kind=#{kind}" }
      Runtime.send_packet(BasicNetworkPacket.new(Protocol::STORY_STEP, 0,
        encode(run[:token], key, kind, value)))
    end

    def self.check(run)
      raise Cancelled, 'author left or execution cancelled' if run[:cancelled]
      raise Cancelled, 'disconnected' unless Runtime.network_running?
    end

    def self.next_key(run, path, index, kind)
      check(run)
      story = run[:story]
      base = "#{path}:#{index}:#{kind}"
      count = story[:counts][base] = (story[:counts][base] || 0) + 1
      key = "#{base}:#{count}"
      raise Cancelled, 'story step limit exceeded' if story[:seen].size >= MAX_STEPS - 1
      story[:seen][key] = true
      key
    end

    def self.decision(run, path, index, kind)
      key = next_key(run, path, index, kind)
      story = run[:story]
      if run[:mirror]
        await_author(run, "missing #{key} at end of run") { story[:steps].key?(key) }
        actual_kind, value = story[:steps].delete(key)
        raise Cancelled, "unexpected step #{actual_kind} at #{key}" unless actual_kind == kind
        value
      else
        value = yield
        publish(run, key, kind, value)
        value
      end
    end

    # Decisions, voting menus and the sequence roster all wait for the same
    # author. Keep this state on the run so UI survives map changes and can
    # stop displaying it even if a cancelled interpreter never resumes.
    def self.await_author(run, missing)
      waited = false
      until yield
        check(run)
        raise Cancelled, missing if run[:story][:ended]
        unless waited
          BSMP.debug_log do
            "story wait run=#{run[:token]} author=#{run[:author]} reason=#{missing} buffered=#{run[:story][:steps].keys.first(8).inspect}"
          end
          waited = true
        end
        run[:story][:waiting_for_author] = true
        Fiber.yield
      end
      BSMP.debug_log { "story resume run=#{run[:token]} reason=#{missing}" } if waited
    ensure
      run[:story][:waiting_for_author] = false
    end

    def self.waiting_for_author?
      return false unless Runtime.network_running?
      @runs.any? do |identity, run|
        run[:mirror] && !run[:cancelled] && run[:story][:waiting_for_author]
      end
    end

    def self.finish(run)
      # Admission already sent one shared rejection. A generic cancel would
      # interrupt slower peers on the preceding page before they reach the same
      # checked boundary and can park a clean interpreter there.
      if !run[:mirror] && !run[:admission_rejected] && Runtime.network_running?
        publish(run, '', run[:cancelled] ? 'cancel' : 'end', nil)
      end
      discard(run)
      BSMP.debug_log { "story finished #{run[:token]} mirror=#{run[:mirror]}" }
    end

    def self.discard(run)
      if run[:admission_rejected]
        origin = @origins[[run[:source], run[:token]]]
        origin[:open] = false if origin
      end
      @runs.delete([run[:source], run[:token]])
      StoryVotes.finish(run)
    end

    def self.cancel_sender(id)
      @runs.each_value do |run|
        run[:cancelled] = true if run[:source] == id && !run[:story][:ended]
      end
      @origins.delete_if { |key, _| key[0] == id }
    end

    def self.reset
      @runs.each_value { |run| run[:cancelled] = true }
      @origins, @runs = {}, {}
      @view = nil
    end

    # update installs the view only during Fiber#resume and restores it as soon
    # as that resume yields. RGSS lacks Fiber.current; no thread/Fiber extensions
    # are needed. Synchronous command_117 children inherit the same run.
    def self.with_view(run)
      previous = @view
      @view = run && run[:story]
      yield
    ensure
      @view = previous
    end

    def self.view
      @view unless WorldSync.applying_fact
    end

    def self.shared_branch?(params)
      case params[0]
      when 0 then WorldPolicy.shared_switch?(params[1])
      when 1
        WorldPolicy.shared_variable?(params[1]) ||
          (params[2] == 1 && WorldPolicy.shared_variable?(params[3]))
      when 2 then true
      else false # Actor, inventory, gold, etc. are personal consequences.
      end
    end

    Events.register(Protocol::STORY_STEP, method(:receive), :allow => method(:allowed?))
    Session.on(:peer_left) { |id| cancel_sender(id) }
    Session.on(:disconnected) { |reason| reset }
  end
end

# Both roles read their own writes throughout this run, even across network
# updates. Only the author also commits shared writes to the actual world.
# Replaying v67=10 must not roll the world back from the author's v67=20. Local
# variables (respawn coordinates, character) still use the ordinary game table.
[[Game_Switches, :switches, :shared_switch?],
 [Game_Variables, :variables, :shared_variable?],
 [Game_SelfSwitches, :self_switches, nil]].each do |klass, table, predicate|
  klass.class_eval do
    alias_method :bsmp_story_get, :[]
    alias_method :bsmp_story_set, :[]=
    define_method(:[]) do |id|
      view = BSMP::StoryInterpreter.view
      if view && view[table].key?(id)
        view[table][id]
      else
        bsmp_story_get(id)
      end
    end
    define_method(:[]=) do |id, value|
      view = BSMP::StoryInterpreter.view
      if view && (!predicate || BSMP::WorldPolicy.send(predicate, id))
        view[table][id] = value
        bsmp_story_set(id, value) unless view[:mirror]
      else
        bsmp_story_set(id, value)
      end
    end
  end
end

class Game_Interpreter
  alias bsmp_story_setup setup
  def setup(list, event_id = 0)
    @bsmp_story_path = nil
    bsmp_story_setup(list, event_id)
  end

  def bsmp_story_run
    run = @bsmp_autorun_context
    run if run && run[:story]
  end

  def bsmp_story_decision(kind, &block)
    BSMP::StoryInterpreter.decision(bsmp_story_run, @bsmp_story_path, @index, kind, &block)
  end

  alias bsmp_story_update update
  def update
    BSMP::StoryInterpreter.with_view(bsmp_story_run) { bsmp_story_update }
  end

  alias bsmp_story_execute_command execute_command
  def execute_command
    run = bsmp_story_run
    BSMP::StoryInterpreter.check(run) if run
    BSMP::StoryInterpreter.with_view(run) { bsmp_story_execute_command }
  end

  alias bsmp_story_command_111 command_111
  def command_111
    run = bsmp_story_run
    return bsmp_story_command_111 unless run
    shared = BSMP::StoryInterpreter.shared_branch?(@params)
    # In a shared choice the initiator pays. Everyone follows that payer's
    # affordability check even when their own soul balances differ.
    shared ||= run[:payer] && @params[0] == 7
    return bsmp_story_command_111 unless shared
    result = bsmp_story_decision('branch') do
      bsmp_story_command_111
      !!@branch[@indent]
    end
    if bsmp_story_run[:mirror]
      @branch[@indent] = result
      command_skip unless result
    end
  end

  alias bsmp_story_command_125 command_125
  def command_125
    run = bsmp_story_run
    return if run && run[:payer] && run[:mirror] && @params[0] == 1
    bsmp_story_command_125
  end

  alias bsmp_story_command_122 command_122
  def command_122
    run = bsmp_story_run
    return bsmp_story_command_122 unless run
    # Game-data operands (own gold, actor, coordinates, items) remain personal.
    # Their shared scratch writes are isolated on viewers by the table view.
    shared = (@params[0]..@params[1]).select { |id| BSMP::WorldPolicy.shared_variable?(id) }
    return bsmp_story_command_122 if shared.empty? || @params[3] == 3
    values = bsmp_story_decision('variables') do
      bsmp_story_command_122
      shared.map { |id| [id, $game_variables[id]] }
    end
    if run[:mirror]
      # Preserve personal writes in a mixed range, without replaying shared +=,
      # random values, or script operands for a wholly shared range.
      if shared.size < @params[1] - @params[0] + 1
        @bsmp_story_skip_shared = true
        begin
          bsmp_story_command_122
        ensure
          @bsmp_story_skip_shared = false
        end
      end
      values.each { |id, value| $game_variables[id] = value }
    end
  end

  alias bsmp_story_operate_variable operate_variable
  def operate_variable(id, operation, value)
    return if @bsmp_story_skip_shared && BSMP::WorldPolicy.shared_variable?(id)
    bsmp_story_operate_variable(id, operation, value)
  end

  alias bsmp_story_command_201 command_201
  def command_201
    return bsmp_story_command_201 unless bsmp_story_run
    return if $game_party.in_battle
    Fiber.yield while $game_player.transfer? || $game_message.visible
    original = @params
    resolved = bsmp_story_decision('transfer') do
      if @params[0] == 0
        @params.dup
      else
        [0, $game_variables[@params[1]], $game_variables[@params[2]],
          $game_variables[@params[3]], @params[4], @params[5]]
      end
    end
    BSMP.debug_log { "story transfer run=#{bsmp_story_run[:token]} path=#{@bsmp_story_path} target=#{resolved.inspect}" }
    # This run already has an ordered transfer per viewer. Do not also send the
    # legacy immediate STORY_TRANSFER, which would interrupt a slower dialogue.
    @bsmp_post_battle_xfer = false
    begin
      @params = resolved
      bsmp_story_command_201
      bsmp_story_run[:story][:transfers] += 1
    ensure
      @params = original
    end
  end
end
