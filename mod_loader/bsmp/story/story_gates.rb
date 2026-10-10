# Engine integration for named gates. Network callbacks authorize a run; only the
# interpreter Fiber executes game commands and owns the local presentation.
module BSMP
  module StoryGates
    def self.play(interpreter, run, profile)
      previous = interpreter.instance_variable_get(:@bsmp_autorun_context)
      GateSessions.playing(run)
      raise StoryInterpreter::Cancelled, 'gate map changed while waiting' unless $game_map.map_id == run[:map]
      interpreter.instance_variable_set(:@bsmp_autorun_context, run)
      BSMP.debug_log { "story gate #{profile[:id]} run=#{run[:token]} author=#{run[:author]} members=#{run[:participants].inspect} mirror=#{run[:mirror]}" }
      child = nil
      StorySequence.play(run, profile[:autorun]) do
        event = $game_map.events[run[:event]]
        definition = AutorunMirror.pages(event)[run[:page]]
        triggers = profile[:autorun] ? [3] : [0, 1, 2]
        raise StoryInterpreter::Cancelled, 'missing gated page' unless definition && triggers.include?(definition.trigger)
        list = definition.list
        if profile[:choice]
          range = GateProfiles.branch_range(list, profile[:choice])
          raise StoryInterpreter::Cancelled, 'missing gated choice branch' unless range
          list = list[range[0]...range[1]] + [RPG::EventCommand.new]
        end
        child = Game_Interpreter.new(1)
        child.setup(list, run[:event])
        child.instance_variable_set(:@bsmp_autorun_context, run)
        child.instance_variable_set(:@bsmp_story_path, 'root')
        child.instance_variable_set(:@bsmp_local_ce, true)
        child.instance_variable_set(:@bsmp_gate_branch, !!profile[:choice])
        child.run
      end
      child.instance_variable_get(:@bsmp_gate_exit) ? :exit : true
    rescue StoryInterpreter::Cancelled => error
      run[:cancelled] = true
      if error.is_a?(StoryAdmission::Rejected)
        interpreter.instance_variable_set(:@bsmp_admission_rejected, true)
      else
        GateSessions.abort(run)
      end
      BSMP.log("[Story] cancelled gate #{profile[:id]}: #{error.message}\n")
      false
    ensure
      interpreter.instance_variable_set(:@bsmp_autorun_context, previous)
      StorySequence.finish(run)
      StoryInterpreter.finish(run)
      GateSessions.finish(run)
    end

    def self.entry(interpreter)
      return unless Runtime.network_running? && !interpreter.instance_variable_get(:@bsmp_autorun_context)
      context = GateProfiles.context(interpreter)
      return unless context
      event = $game_map.events[context[:event]]
      profile = GateProfiles.match(context[:map], context[:event], context[:page])
      return unless profile && event.trigger_in?(profile[:autorun] ? [3] : [0, 1, 2])
      return if !profile[:autorun] && ReadyGate.completed?(profile[:id])
      [profile, context]
    end

    def self.choice(interpreter)
      return unless Runtime.network_running? && !interpreter.instance_variable_get(:@bsmp_autorun_context)
      list = interpreter.instance_variable_get(:@list)
      index = interpreter.instance_variable_get(:@index)
      choice = GateProfiles.choice_at(list, index)
      return unless choice
      context = GateProfiles.context(interpreter, choice)
      return unless context
      BSMP.debug_log { "gate choice map=#{context[:map]} event=#{context[:event]} page=#{context[:page]} menu=#{choice[:menu]} branch=#{choice[:branch]}" }
      profile = GateProfiles.match(context[:map], context[:event], context[:page], choice)
      profile && [profile, context]
    end
  end
end

class Game_Interpreter
  alias bsmp_story_gate_command_115 command_115
  def command_115
    @bsmp_gate_exit = true if @bsmp_gate_branch
    bsmp_story_gate_command_115
  end

  # This method is also the EventLocks boundary: a preconfigured choice must
  # never gather a party while holding a lease that blocks their interaction.
  def bsmp_profile_gate(profile, context)
    BSMP::GateSessions.await(BSMP::GateSessions.request(profile, context))
  end

  def bsmp_finish_profile_step
    step = @bsmp_gate_step
    @bsmp_gate_step = nil
    if step
      $game_player.bsmp_finish_gate_step(step)
      Fiber.yield while $game_player.moving?
    end
  end

  alias bsmp_story_gate_run run
  def run
    match = BSMP::StoryGates.entry(self)
    return bsmp_story_gate_run unless match
    profile, context = match
    request = bsmp_profile_gate(profile, context)
    bsmp_finish_profile_step unless request[:status] == :cancelled
    # The accepted approach step can yield while moving. A peer may abort the
    # granted scene in that interval; never fall back to independent execution.
    if request[:status] == :cancelled
      BSMP::GateSessions.discard_request(request)
      @fiber = nil
      return
    end
    if request[:status] == :start
      completed = BSMP::StoryGates.play(self, request[:run], profile)
      if completed && !profile[:autorun] && $game_map.map_id == context[:map]
        BSMP::ReadyGate.mark_completed(profile[:id])
      end
      @fiber = nil
    else
      BSMP::ReadyGate.mark_completed(profile[:id]) if request[:status] == :pass
      bsmp_story_gate_run
    end
  ensure
    if @bsmp_admission_rejected
      @bsmp_admission_rejected = nil
      clear
    end
  end

  alias bsmp_story_gate_command_402 command_402
  def command_402
    match = @branch[@indent] == @params[0] && BSMP::StoryGates.choice(self)
    return bsmp_story_gate_command_402 unless match
    profile, context = match
    request = bsmp_profile_gate(profile, context)
    case request[:status]
    when :cancelled
      menu_index = (@bsmp_gate_choices || {})[@indent]
      if menu_index
        @branch.delete(@indent)
        @index = menu_index - 1
        Fiber.yield
      else
        command_115
      end
    when :start
      range = BSMP::GateProfiles.branch_range(@list, context[:choice])
      result = BSMP::StoryGates.play(self, request[:run], profile)
      if result && result != :exit
        @index = range[1] - 1
      else
        command_115
      end
    else
      # A configured branch supersedes the text fallback, including when its
      # predicate bypasses the gate. Run stock branch selection exactly once.
      bsmp_killgate_command_402
    end
  end
end
