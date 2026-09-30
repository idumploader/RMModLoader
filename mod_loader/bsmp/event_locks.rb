# Experimental admission for foreground map interactions. Story/autorun, parallel
# updates and non-interpreter world writers are deliberately outside this prototype.
# Unknown profiles also run without a lease; mismatched profiles remain exclusive.
module BSMP
  module EventLocks
    class Cancelled < StandardError; end

    class Scheduler
      attr_reader :active, :waiting

      def initialize(&grant)
        @active, @waiting, @finished = {}, [], {}
        @grant = grant
      end

      def conflict?(a, b)
        return true if a[:exclusive] || b[:exclusive]
        return true if a[:object] && a[:object] == b[:object]
        !(a[:writes] & (b[:reads] + b[:writes])).empty? || !(b[:writes] & a[:reads]).empty?
      end

      def request(peer, token, id, spec)
        key = [peer, token]
        return if @finished[key] || @active[key] || @waiting.any? { |r| r[:key] == key }
        @waiting << { :key => key, :id => id, :spec => spec }
        dispatch
      end

      def finish(peer, token)
        key = [peer, token]
        @active.delete(key)
        @waiting.reject! { |r| r[:key] == key }
        @finished[key] = true
        dispatch
      end

      def drop(peer)
        @active.delete_if { |key, _| key[0] == peer }
        @waiting.reject! { |r| r[:key][0] == peer }
        @finished.delete_if { |key, _| key[0] == peer }
        dispatch
      end

      def dispatch
        blocked, grants = [], []
        @waiting.each do |request|
          # Earlier conflicting waiters keep their place; unrelated requests may pass.
          if (@active.values + blocked).any? { |other| conflict?(request[:spec], other[:spec]) }
            blocked << request
          else
            @active[request[:key]] = request
            grants << request
          end
        end
        @waiting = blocked
        grants.each { |request| @grant.call(request) }
      end
    end

    class << self
      attr_accessor :current
      attr_reader :scheduler
    end

    def self.reset
      @local.each_value { |run| close_wait_window(run) } if @local
      @local = {}
      @current = nil
      @host_enabled = true
      @session_enabled = !!BSMP.settings.event_locks
      @scheduler = Scheduler.new { |request| grant(request) }
    end

    def self.enabled?
      Runtime.network_running? && Session.state == :ready &&
        (BSMP.host? ? @session_enabled : @host_enabled)
    end

    def self.log(text)
      BSMP.log("[EventLocks] #{text}\n")
    end

    def self.request(description)
      @serial = (@serial || 0) + 1
      token = "#{Session.generation}-#{@serial}"
      run = { :token => token, :generation => Session.generation, :status => :waiting,
        :description => description }
      @local[token] = run
      payload = [token, description[:id], description[:signature]].join(';')
      log("request #{token} #{description[:id]}")
      if BSMP.host?
        receive_request(BasicNetworkPacket.new(Protocol::EVENT_LOCK_REQUEST, Runtime.server.server_user_id, payload))
      else
        Runtime.send_packet(BasicNetworkPacket.new(Protocol::EVENT_LOCK_REQUEST, 0, payload))
      end
      run
    end

    def self.receive_request(packet)
      token, id, signature = packet.data.to_s.split(';', 3)
      return unless token && token.size < 64 && token =~ /\A\d+-\d+\z/ && id && id.size < 128 &&
        signature && signature.size <= 10 && signature =~ /\A\d+\z/ && signature.to_i <= 0xffffffff
      if !@session_enabled
        reply(packet.from_id, token, 'bypass')
      elsif !WorldSnapshot.ready?
        reply(packet.from_id, token, 'unavailable')
      else
        spec = EventAccess.spec(id, signature.to_i)
        if spec[:bypass]
          # No queue entry, object lock or snapshot: a concurrent unprotected run
          # must not replace the guest's live tables with an admission snapshot.
          log("bypass #{packet.from_id}/#{token} #{id} #{spec[:reason]}")
          reply(packet.from_id, token, 'bypass')
        else
          @scheduler.request(packet.from_id, token, id, spec)
        end
      end
    end

    def self.grant(request)
      peer, token = request[:key]
      log("grant #{peer}/#{token} #{request[:id]} #{request[:spec][:reason]}")
      reply(peer, token, request[:spec][:reason], world_state)
    end

    # Core world tables only: a normal admission must not invoke join/respawn
    # snapshot extensions or overwrite a player's personal inventory.
    def self.world_state
      w = ''.force_encoding('ASCII-8BIT')
      full = WorldPolicy.own_sync_mode == :blacklist
      w << [full ? 1 : 0].pack('C')
      WorldSnapshot.dump_switches(w, full)
      WorldSnapshot.dump_variables(w, full)
      WorldSnapshot.dump_self_switches(w)
      w
    end

    def self.apply_world_state(data)
      reader = WorldSnapshot::Reader.new(data)
      full = reader.u8 == 1
      WorldPolicy.applied_mode = full ? :blacklist : :whitelist
      WorldSync.apply_fact do
        WorldSnapshot.load_switches(reader, full)
        WorldSnapshot.load_variables(reader, full)
        WorldSnapshot.load_self_switches(reader)
      end
      $game_map.need_refresh = true if $game_map
    end

    def self.reply(peer, token, result, state = '')
      if peer == Runtime.server.server_user_id
        accept(token, result, '') # the host already has the authoritative state
      else
        data = ''.force_encoding('ASCII-8BIT')
        [token, result, state].each { |part| WorldSnapshot.write_blob(data, part) }
        Runtime.server.send_control(peer, Protocol::EVENT_LOCK_REPLY, data)
      end
    end

    def self.receive_reply(packet)
      reader = WorldSnapshot::Reader.new(packet.data)
      token, result, state = 3.times.map { WorldSnapshot.read_blob(reader) }
      accept(token, result, state)
    end

    def self.accept(token, result, state)
      run = @local[token]
      return unless run && run[:status] == :waiting && run[:generation] == Session.generation
      if %w[resources unknown profile_mismatch bypass].include?(result)
        apply_world_state(state) unless state.empty?
        run[:status] = :granted
        run[:mode] = result
        log("accepted #{token} #{result}")
      else
        run[:status] = :cancelled
      end
    end

    def self.finish(run)
      close_wait_window(run)
      return unless @local.delete(run[:token])
      return if run[:mode] == 'bypass' # no lease was acquired on the host
      return unless run[:generation] == Session.generation && Runtime.network_running?
      # Array writes can bypass []=. Flush before the ordered release packet.
      $game_variables.bsmp_poll_array_changes if run[:status] == :granted
      type = run[:status] == :granted ? Protocol::EVENT_LOCK_RELEASE : Protocol::EVENT_LOCK_CANCEL
      if BSMP.host?
        receive_finish(BasicNetworkPacket.new(type, Runtime.server.server_user_id, run[:token]))
      else
        Runtime.send_packet(BasicNetworkPacket.new(type, 0, run[:token]))
      end
      log("finish #{run[:token]} #{run[:status]}")
    end

    def self.receive_finish(packet)
      @scheduler.finish(packet.from_id, packet.data.to_s)
    end

    def self.alive?(run)
      run[:generation] == Session.generation && Runtime.network_running? && @local[run[:token]].equal?(run)
    end

    def self.cancel_local
      @local.values.each { |run| finish(run) }
    end

    def self.close_wait_window(run)
      ModLoader::InputCapture.release(:event_lock_wait) if run.delete(:input_captured)
      window = run.delete(:window)
      window.dispose if window
    end

    class WaitWindow < BSMP::CaptionWindow
      def initialize
        super(BSMP.t('bsmp.event_lock_wait'), true)
        recenter
        self.y = Graphics.height / 4
        self.z = 1000
      end
    end

    def self.wait_window
      WaitWindow.new
    end

    def self.await(run)
      while run[:status] == :waiting
        raise Cancelled unless alive?(run)
        run[:window] ||= wait_window
        run[:window].update
        # Raw input belongs to this wait only after acquiring capture. Release
        # keeps the closing key muted until key-up, including the map's menu.
        run[:input_captured] ||= ModLoader::InputCapture.acquire(:event_lock_wait)
        if run[:input_captured] && ModLoader.input_trigger?(ModLoader::Keyboard::ESC)
          run[:status] = :cancelled
          raise Cancelled
        end
        Fiber.yield
      end
      raise Cancelled unless run[:status] == :granted && alive?(run)
    ensure
      close_wait_window(run)
    end

    reset
    Events.register(Protocol::EVENT_LOCK_REQUEST, :server => method(:receive_request))
    Events.register(Protocol::EVENT_LOCK_REPLY, :client => method(:receive_reply))
    Events.register(Protocol::EVENT_LOCK_RELEASE, :server => method(:receive_finish))
    Events.register(Protocol::EVENT_LOCK_CANCEL, :server => method(:receive_finish))
    Session.on(:connected) { reset }
    Session.on(:disconnected) { reset }
    Session.on(:peer_left) { |peer| @scheduler.drop(peer) if BSMP.host? }
    WorldSnapshot.register_extra(:event_locks,
      proc { @session_enabled ? '1' : '0' }, proc { |data| @host_enabled = data == '1' })
  end
end

class Game_Interpreter
  alias bsmp_event_lock_run run
  def run
    description = BSMP::EventLocks.enabled? && BSMP::EventAccess.describe(self)
    return bsmp_event_lock_run unless description
    run = BSMP::EventLocks.request(description)
    @bsmp_event_lock = run
    begin
      BSMP::EventLocks.await(run)
      unless BSMP::EventAccess.current_page?(description)
        BSMP::EventLocks.log("stale page #{description[:id]}; skipped")
        return
      end
      if run[:mode] == 'bypass'
        # Drop the admission context as well: ordinary consensus choices and
        # subsequent offline execution must not behave as if a lease were held.
        BSMP::EventLocks.finish(run)
        @bsmp_event_lock = nil
        BSMP::EventLocks.current = nil
      else
        BSMP::EventLocks.current = run
      end
      bsmp_event_lock_run
    rescue BSMP::EventLocks::Cancelled
      BSMP::EventLocks.log("cancelled #{run[:token]}")
    ensure
      BSMP::EventLocks.finish(run)
      BSMP::EventLocks.current = nil
      @bsmp_event_lock = nil
      @fiber = nil
    end
  end

  # Context is scoped to a Fiber resume, never left global across Fiber.yield.
  # Nested command_117 runs inside this context and takes no second permission.
  alias bsmp_event_lock_update update
  def update
    previous = BSMP::EventLocks.current
    if @bsmp_event_lock && !BSMP::EventLocks.alive?(@bsmp_event_lock)
      # Do not resume even the remainder of a Script command after losing its
      # session. It may write before reaching the next execute_command hook.
      BSMP::EventLocks.finish(@bsmp_event_lock)
      @bsmp_event_lock = nil
      @fiber = nil
      return
    end
    BSMP::EventLocks.current = @bsmp_event_lock
    bsmp_event_lock_update
  ensure
    BSMP::EventLocks.current = previous
  end

  alias bsmp_event_lock_execute execute_command
  def execute_command
    run = BSMP::EventLocks.current
    raise BSMP::EventLocks::Cancelled if run && !BSMP::EventLocks.alive?(run)
    bsmp_event_lock_execute
  end

  alias bsmp_event_lock_clear clear
  def clear
    BSMP::EventLocks.finish(@bsmp_event_lock) if @bsmp_event_lock
    @bsmp_event_lock = nil
    bsmp_event_lock_clear
  end

  # A consensus gate inside an already admitted interaction would wait for peers
  # whom its own lease blocks. Preserve the veto: do not run the selected payoff.
  # Preconfigured entry gates are excluded by EventAccess.describe altogether.
  alias bsmp_event_lock_ready_gate bsmp_ready_gate
  def bsmp_ready_gate(gate_id = nil, abort_on_cancel = true)
    if BSMP::EventLocks.current
      BSMP::EventLocks.log('consensus choice cannot run inside an event lease; cancel selected branch')
      $game_message.add(BSMP.t('bsmp.event_lock_consensus'))
      command_115 if abort_on_cancel
      return false
    end
    bsmp_event_lock_ready_gate(gate_id, abort_on_cancel)
  end

  alias bsmp_event_lock_profile_gate bsmp_profile_gate
  def bsmp_profile_gate(profile, context)
    if BSMP::EventLocks.current
      BSMP::EventLocks.log('configured consensus choice encountered an event lease')
      $game_message.add(BSMP.t('bsmp.event_lock_consensus'))
      return { :status => :cancelled }
    end
    bsmp_event_lock_profile_gate(profile, context)
  end
end

# A replaced Game_Map never resumes its old interpreter to release its lease.
module DataManager
  class << self
    alias bsmp_event_lock_load_game load_game
    def load_game(index)
      BSMP::EventLocks.cancel_local
      bsmp_event_lock_load_game(index)
    end

    alias bsmp_event_lock_new_game setup_new_game
    def setup_new_game
      BSMP::EventLocks.cancel_local
      bsmp_event_lock_new_game
    end
  end
end
