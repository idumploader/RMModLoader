# Mirrors starts of suppressed map autoruns, not parallel/common autoruns.
# A received page is pinned even if replicated flags have already selected its
# terminal page. This is execution mirroring, NOT deterministic scene lockstep:
# ordinary variable writes and choices still follow the existing BSMP rules.
# Explicit StoryInterpreter profiles add authoritative decisions and one writer.

module BSMP
  module AutorunMirror
    def self.reset(changing_map = false)
      @runs.each_value do |run|
        run[:cancelled] = true unless changing_map && run[:story] && run[:started]
        StoryInterpreter.discard(run) if run[:story] && run[:cancelled]
      end if @runs
      @queue = []
      @runs = {}
      @map = $game_map
      @map_id = $game_map && $game_map.map_id
    end

    def self.prepare
      reset if @map != $game_map || @map_id != $game_map.map_id || !BSMP::Runtime.network_running?
    end

    def self.eligible?(event)
      event && !event.bsmp_shared_cutscene_event? && (event.bsmp_world_owned_event? ||
        event.bsmp_profiled_story_event?)
    end

    def self.pages(event)
      data = event && event.instance_variable_get(:@event)
      data ? data.pages : []
    end

    def self.announce(list, event_id)
      return unless BSMP::Runtime.network_running? && MapAuthority.map_owner_here?
      event = $game_map.events[event_id]
      return unless eligible?(event)
      page = pages(event).index { |p| p.list.equal?(list) && p.trigger == 3 }
      return unless page
      return if GateProfiles.autorun?($game_map.map_id, event_id, page)
      @serial = (@serial || 0) + 1
      @epoch ||= (Time.now.to_f * 1000000).to_i
      token = "#{@epoch}-#{@serial}"
      run = { :token => token, :map => $game_map.map_id, :mirror => false, :battle => 0 }
      StoryInterpreter.attach(run, event_id, page)
      BSMP::Runtime.send_packet(BasicNetworkPacket.new(Protocol::AUTORUN_START, 0,
        "#{run[:map]};#{event_id};#{page};#{token}"))
      BSMP.debug_log { "autorun send #{run[:map]}/#{event_id} page=#{page} run=#{token}" }
      run
    end

    def self.receive(packet)
      return unless BSMP::Runtime.network_running?
      fields = packet.data.to_s.split(';')
      return unless fields.size == 4 && fields[0, 3].all? { |s| s =~ /\A\d+\z/ }
      map, event_id, page = fields[0, 3].map { |s| s.to_i }
      return if GateProfiles.autorun?(map, event_id, page)
      StoryInterpreter.observe_start(packet)
      return unless $game_map
      prepare
      return unless map == $game_map.map_id && !MapAuthority.map_owner_here?
      event = $game_map.events[event_id]
      profiled = StoryInterpreter.profile?(map, event_id, page)
      return unless eligible?(event) || profiled
      definition = pages(event)[page]
      return unless profiled || (definition && definition.trigger == 3)
      key = [packet.from_id, fields[3]]
      return if @runs.key?(key)
      run = { :token => fields[3], :source => packet.from_id, :map => map, :event => event_id,
        :list => definition ? definition.list : [RPG::EventCommand.new],
        :mirror => true, :battle => 0, :results => {} }
      return if StoryInterpreter.attach(run, event_id, page) == false
      @runs[key] = run
      @queue << run
      BSMP.debug_log { "autorun queued #{map}/#{event_id} page=#{page} run=#{fields[3]}" }
    end

    def self.receive_result(packet)
      return unless BSMP::Runtime.network_running? && $game_map
      prepare
      map, token, ordinal, result = packet.data.to_s.split(';')
      return unless map && token && ordinal && result
      return unless map.to_i == $game_map.map_id && ordinal =~ /\A\d+\z/ && result =~ /\A[012]\z/
      run = @runs[[packet.from_id, token]]
      run[:results][ordinal.to_i] = result.to_i if run
    end

    def self.next_run
      prepare
      @queue.reject! { |run| run[:cancelled] }
      if BSMP::Runtime.network_running?
        run = @queue.shift
        run[:started] = true if run
        run
      end
    end

    def self.cancel_sender(id)
      return unless @runs
      @runs.each_value do |run|
        next if run[:story] && run[:story][:ended]
        run[:cancelled] = true if run[:source] == id
      end
    end

    Events.register(Protocol::AUTORUN_START, method(:receive),
      :allow => MapAuthority.method(:sender_owns_map?))
    Events.register(Protocol::AUTORUN_BATTLE_RESULT, method(:receive_result),
      :allow => MapAuthority.method(:sender_owns_map?))
    Session.on(:peer_left) { |id| cancel_sender(id) }
    Session.on(:disconnected) { |reason| reset }
  end
end

class Game_Map
  alias bsmp_autorun_setup setup
  def setup(map_id)
    bsmp_autorun_setup(map_id)
    BSMP::AutorunMirror.reset(true)
  end

  alias bsmp_autorun_setup_starting setup_starting_event
  def setup_starting_event
    return false if @interpreter.running?
    return false if $game_party.in_battle || $game_player.transfer?
    run = BSMP::AutorunMirror.next_run
    if run
      @interpreter.setup(run[:list], run[:event])
      @interpreter.instance_variable_set(:@bsmp_mirrored_autorun, run)
      return true
    end
    bsmp_autorun_setup_starting
  end
end

class Game_Interpreter
  alias bsmp_autorun_interpreter_setup setup
  def setup(list, event_id = 0)
    @bsmp_mirrored_autorun = nil
    @bsmp_autorun_context = nil
    bsmp_autorun_interpreter_setup(list, event_id)
  end

  alias bsmp_autorun_run run
  def run
    run = @bsmp_mirrored_autorun || @bsmp_autorun_context
    if !run && @depth == 0 && $game_map && $game_map.interpreter.equal?(self)
      run = BSMP::AutorunMirror.announce(@list, @event_id)
    end
    @bsmp_autorun_context = run
    if run && run[:story]
      @bsmp_story_path ||= 'root'
      @bsmp_local_ce = true
      begin
        if @depth == 0 && BSMP::StorySequence.enabled?(run)
          BSMP::StorySequence.execute(self, run) { bsmp_autorun_run }
        else
          bsmp_autorun_run
        end
      rescue BSMP::StoryInterpreter::Cancelled => error
        raise if @depth > 0
        run[:cancelled] = true
        BSMP.log("[Story] cancelled #{run[:token]}: #{error.message}\n")
        if error.is_a?(BSMP::StoryAdmission::Rejected)
          clear
        else
          @fiber = nil
        end
      ensure
        BSMP::StorySequence.finish(run) if @depth == 0
        BSMP::StoryInterpreter.finish(run) if @depth == 0
      end
    else
      bsmp_autorun_run
    end
  ensure
    @bsmp_autorun_context = nil
  end

  # The normal global BATTLE_START still pulls everyone into the actual fight.
  # A mirrored command waits for THIS run's result, even if it reaches the command
  # after that fight ended. Never request another battle or assume every result won.
  alias bsmp_autorun_command_301 command_301
  def command_301
    run = @bsmp_autorun_context
    return bsmp_autorun_command_301 unless run && BSMP::Runtime.network_running?
    run[:battle] += 1
    ordinal = run[:battle]
    if run[:story]
      @branch[@indent] = bsmp_story_decision('battle') do
        bsmp_autorun_command_301
        @branch[@indent]
      end
      return
    end
    if run[:mirror]
      until run[:results].key?(ordinal)
        unless !run[:cancelled] && BSMP::Runtime.network_running? && $game_map.map_id == run[:map]
          @index = @list.size
          return
        end
        Fiber.yield
      end
      @branch[@indent] = run[:results][ordinal]
    else
      bsmp_autorun_command_301
      result = @branch[@indent]
      if BSMP::Runtime.network_running? && [0, 1, 2].include?(result)
        BSMP::Runtime.send_packet(BasicNetworkPacket.new(BSMP::Protocol::AUTORUN_BATTLE_RESULT, 0,
          "#{run[:map]};#{run[:token]};#{ordinal};#{result}"))
      end
    end
  end
end
