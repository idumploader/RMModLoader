# Automatic continuations with optional authored overrides. Each uses a fresh
# child interpreter, while the original map interpreter retains control and the
# StoryInterpreter run keeps its author, participants, decisions and table view.
module BSMP
  module StorySequence
    @states = {}

    def self.enabled?(run)
      StoryInterpreter.profile?(*run[:entry])
    end

    def self.encode(token, operation, payload)
      StoryInterpreter.encode(token, '', operation, payload)
    end

    def self.decode(packet)
      message = StoryInterpreter.decode_envelope(packet)
      return unless message
      token, key, operation, payload = message
      return if token.empty? || !key.empty? || !payload.is_a?(Array)
      return unless payload.all? { |id| id.is_a?(Integer) && id > 0 }
      if operation == 'open'
        return unless payload.size.between?(1, 128) && payload.uniq == payload
      else
        return unless ['ready', 'release'].include?(operation) && payload.size == 1
      end
      message
    end

    def self.allowed?(packet)
      message = decode(packet)
      return false unless message
      token, key, operation, payload = message
      author = operation == 'open' ? packet.from_id : payload[0]
      return false unless StoryInterpreter.author_active?(author, token)
      state = @states[[author, token]]
      case operation
      when 'open' then !state && payload.include?(author)
      when 'ready'
        state && !state[:cancelled] && !state[:released] &&
          state[:members].include?(packet.from_id) && !state[:done].include?(packet.from_id)
      when 'release'
        state && packet.from_id == author && !state[:cancelled] &&
          !state[:released] && complete?(state)
      end
    end

    def self.send_message(state, operation, payload)
      Runtime.send_packet(BasicNetworkPacket.new(Protocol::STORY_SEQUENCE, 0,
        encode(state[:token], operation, payload)))
    end

    def self.new_state(author, token, members)
      { :author => author, :token => token, :members => members.dup, :done => [],
        :released => false, :cancelled => false }
    end

    def self.members_for(author, token)
      state = @states[[author, token]]
      state && !state[:cancelled] && !state[:released] ? state[:members] : nil
    end

    def self.receive(packet)
      return unless Runtime.network_running? && allowed?(packet)
      token, key, operation, payload = decode(packet)
      if operation == 'open'
        @states[[packet.from_id, token]] = new_state(packet.from_id, token, payload)
      else
        state = @states[[payload[0], token]]
        if operation == 'ready'
          state[:done] << packet.from_id
          release_if_complete(state)
        else
          state[:released] = true
        end
      end
    end

    def self.complete?(state)
      (state[:members] - state[:done]).empty?
    end

    def self.release_if_complete(state)
      return unless state[:author] == Session.local_id && !state[:released] &&
        !state[:cancelled] && complete?(state)
      send_message(state, 'release', [state[:author]])
      state[:released] = true
    end

    def self.begin_run(run)
      identity = [run[:author], run[:token]]
      if run[:mirror]
        StoryInterpreter.await_author(run, 'missing sequence roster') { @states[identity] }
      else
        state = @states[identity] = new_state(run[:author], run[:token], run[:participants])
        send_message(state, 'open', state[:members])
      end
      state = @states[identity]
      run[:participants] = state[:members]
      run[:sequence] = state
      BSMP.debug_log { "story sequence run=#{run[:token]} author=#{run[:author]} members=#{state[:members].inspect} mirror=#{run[:mirror]}" }
      state
    end

    def self.active_page(event_id)
      event = $game_map.events[event_id]
      return unless event
      event.refresh
      pages = AutorunMirror.pages(event)
      page = pages.index(event.instance_variable_get(:@page))
      return unless page && pages[page].trigger == 3 && pages[page].list.size > 1
      [$game_map.map_id, event_id, page]
    end

    def self.next_page(entry, transferred)
      if Config::STORY_CONTINUATIONS.key?(entry)
        destination = Config::STORY_CONTINUATIONS[entry]
        return unless destination
        map, event_id = destination
        raise StoryInterpreter::Cancelled, "expected continuation on map #{map}" unless $game_map.map_id == map
        raise StoryInterpreter::Cancelled, "missing continuation #{map}/#{event_id}" unless $game_map.events[event_id]
        return active_page(event_id)
      end
      # Do not follow stale @starting flags or independently select on viewers.
      # Refresh actual page conditions in the author's story view. Same-map
      # transfers (including leaving and returning) also count as arrival.
      arrived = transferred || $game_map.map_id != entry[0]
      ids = arrived ? $game_map.events.keys : [entry[1]]
      candidates = ids.map { |event_id| active_page(event_id) }.compact
      BSMP.debug_log { "story auto continuation from=#{entry.inspect} candidates=#{candidates.inspect}" }
      candidates.first
    end

    def self.run_page(run, target, ordinal)
      map, event_id, page = target
      raise StoryInterpreter::Cancelled, "continuation arrived on map #{$game_map.map_id}, expected #{map}" unless $game_map.map_id == map
      event = $game_map.events[event_id]
      definition = AutorunMirror.pages(event)[page]
      unless definition && definition.trigger == 3 && definition.list.size > 1
        raise StoryInterpreter::Cancelled, "invalid continuation autorun #{target.inspect}"
      end
      event.clear_starting_flag
      child = Game_Interpreter.new(1)
      child.setup(definition.list, event_id)
      child.instance_variable_set(:@bsmp_autorun_context, run)
      child.instance_variable_set(:@bsmp_story_path, "continuation:#{ordinal}")
      child.instance_variable_set(:@bsmp_local_ce, true)
      BSMP.debug_log { "story continuation #{target.inspect} run=#{run[:token]} mirror=#{run[:mirror]}" }
      child.run
    end

    def self.wait_for_group(run)
      state = run[:sequence]
      @waiting = state
      StoryInterpreter.check(run)
      peer = Session.local_id
      unless state[:done].include?(peer)
        send_message(state, 'ready', [state[:author]])
        state[:done] << peer
        BSMP.debug_log { "story waiting run=#{run[:token]} done=#{state[:done].size}/#{state[:members].size}" }
        release_if_complete(state)
      end
      until state[:released]
        StoryInterpreter.check(run)
        raise StoryInterpreter::Cancelled, 'sequence cancelled' if state[:cancelled]
        Fiber.yield
      end
    ensure
      @waiting = nil if @waiting == state
    end

    def self.waiting
      @waiting
    end

    def self.execute(interpreter, run)
      # Game_Interpreter#run clears its own @fiber on return. Retain the original
      # Fiber while executing follow-up pages and the final group barrier, so the
      # engine keeps running? true and does not unlock movement or start autoruns.
      fiber = interpreter.instance_variable_get(:@fiber)
      play(run) do
        yield
        interpreter.instance_variable_set(:@fiber, fiber)
      end
      interpreter.instance_variable_set(:@fiber, nil)
    end

    # Also used by a gated branch nested inside a still-running map event. Its
    # parent Fiber stays alive after the shared branch and must not be cleared.
    # The entry type controls the admission refusal UI, not continuation selection.
    def self.play(run, autorun = true)
      begin_run(run)
      StoryAdmission.verify(run, run[:entry], 0, autorun)
      transfers = run[:story][:transfers]
      yield
      entry, ordinal = run[:entry], 0
      loop do
        target = StoryInterpreter.decision(run, 'sequence', ordinal, 'continuation') do
          StoryInterpreter.with_view(run) { next_page(entry, run[:story][:transfers] != transfers) }
        end
        break unless target
        ordinal += 1
        transfers = run[:story][:transfers]
        StoryAdmission.verify(run, target, ordinal, true)
        run_page(run, target, ordinal)
        entry = target
      end
      wait_for_group(run)
    end

    def self.finish(run)
      @states.delete([run[:author], run[:token]])
      StoryAdmission.finish(run)
    end

    def self.peer_left(id)
      @states.each_value do |state|
        next if state[:released]
        if state[:author] == id
          state[:cancelled] = true
        else
          state[:members].delete(id)
          state[:done].delete(id)
          release_if_complete(state)
        end
      end
    end

    def self.reset
      @states.each_value { |state| state[:cancelled] = true }
      @states = {}
      @waiting = nil
    end

    Events.register(Protocol::STORY_SEQUENCE, method(:receive), :allow => method(:allowed?))
    Session.on(:peer_left) { |id| peer_left(id) }
    Session.on(:disconnected) { |reason| reset }
  end
end
