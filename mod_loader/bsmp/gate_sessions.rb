# Host-coordinated gatherings for named profiles. Each peer has one current
# request; a completed gathering authorizes exactly one shared story run.
module BSMP
  module GateSessions
    @local, @host_requests, @rounds = {}, {}, {}
    @serial = 0

    def self.encode(token, key, operation, payload)
      StoryInterpreter.encode(token, key, operation, payload)
    end

    def self.decode(packet)
      message = StoryInterpreter.decode_envelope(packet)
      return unless message
      token, key, operation, payload = message
      return unless token =~ /\A\d+-\d+\z/ && token.size <= 64 && GateProfiles.find(key)
      return unless payload.is_a?(Array)
      valid = case operation
      when 'walk'
        payload.size == 3 && payload.all? { |v| v.is_a?(Integer) } &&
          payload[0] >= 0 && payload[1] >= 0 && payload[2].between?(0, 63)
      when 'enter'
        payload.size == 4 && payload.all? { |v| v.is_a?(Integer) } &&
          payload[0] > 0 && payload[1] >= 0 &&
          ((payload[2] == -1 && payload[3] == -1) || (payload[2] >= 0 && payload[3] >= 0))
      when 'waiting'
        payload.size == 2 && payload.all? { |v| v.is_a?(Integer) } &&
          payload[0] >= 0 && payload[1].between?(1, 128) && payload[0] <= payload[1]
      when 'start'
        if payload.size == 4
          author, event, page, requests = payload
          author.is_a?(Integer) && author > 0 && event.is_a?(Integer) && event > 0 &&
            page.is_a?(Integer) && page >= 0 && requests.is_a?(Array) && requests.size.between?(1, 128) &&
            requests.all? { |row| row.is_a?(Array) && row.size == 2 &&
              row[0].is_a?(Integer) && row[0] > 0 && row[1].is_a?(String) &&
              row[1].size <= 64 && row[1] =~ /\A\d+-\d+\z/ } &&
            requests.map { |row| row[0] }.uniq.size == requests.size &&
            requests.any? { |row| row[0] == author }
        end
      when 'cancel', 'cancelled', 'bypass', 'pass', 'abandon', 'aborted' then payload.empty?
      else false
      end
      message if valid
    end

    def self.members
      ([Session.local_id] + Session.peer_ids).uniq
    end

    def self.send_request(request, operation, payload)
      packet = BasicNetworkPacket.new(Protocol::GATE_SESSION, Session.local_id,
        encode(request[:token], request[:key], operation, payload))
      BSMP.host? ? receive_request(packet) : Runtime.send_packet(packet)
    end

    def self.request(profile, context)
      @serial += 1
      token = "#{Session.generation}-#{@serial}"
      request = { :token => token, :key => profile[:id], :generation => Session.generation,
        :status => :waiting, :count => 0, :need => 1 + Session.peer_count }
      @local[token] = request
      if profile[:kind] == :events
        choice = context[:choice]
        send_request(request, 'enter', [context[:event], context[:page],
          choice ? choice[:menu] : -1, choice ? choice[:branch] : -1])
      else
        send_request(request, 'walk', context.values_at(:x, :y, :region))
      end
      request
    end

    def self.cancel(request)
      return unless request[:status] == :waiting
      return if GateProfiles.find(request[:key])[:autorun]
      # Wait for the host's answer. If start won the race with Cancel, everyone
      # must consume that same start rather than abandoning one member's Fiber.
      request[:status] = :cancelling
      send_request(request, 'cancel', [])
    end

    def self.reply(request, operation, payload = [], token = request[:token])
      request[:reply] = [token, request[:key], operation, payload]
      send_reply(request)
    end

    def self.send_reply(request)
      data = encode(*request[:reply])
      if request[:peer] == Session.local_id
        receive_reply(BasicNetworkPacket.new(Protocol::GATE_SESSION, Session.local_id, data))
      else
        Runtime.server.send_control(request[:peer], Protocol::GATE_SESSION, data)
      end
    end

    def self.receive_request(packet)
      return unless BSMP.host? && Runtime.network_running? && members.include?(packet.from_id)
      message = decode(packet)
      return unless message && ['enter', 'walk', 'cancel', 'abandon'].include?(message[2])
      token, key, operation, payload = message
      previous = @host_requests[packet.from_id]
      if operation == 'cancel' || operation == 'abandon'
        return unless previous && previous[:token] == token && previous[:key] == key
        # Autorun resumes as soon as its interpreter becomes free. Only lifecycle
        # abandonment (map/save replacement, disconnect) may withdraw this wait.
        if operation == 'cancel' && GateProfiles.find(key)[:autorun]
          send_reply(previous) if previous[:reply]
          return
        end
        if previous[:round]
          withdraw(previous)
          reply(previous, 'cancelled')
        elsif operation == 'abandon' && previous[:grants]
          previous[:grants].each { |member| reply(member, 'aborted') }
        else
          send_reply(previous) if previous[:reply]
        end
        return
      end
      if previous
        if previous[:token] == token
          send_reply(previous) if previous[:key] == key && previous[:reply]
          return
        end
        # Reliable requests increase monotonically; an old replay cannot gather
        # a new party after the original request has already completed.
        return unless (token.split('-').map { |v| v.to_i } <=> previous[:token].split('-').map { |v| v.to_i }) == 1
      end
      profile = GateProfiles.find(key)
      if operation == 'walk'
        x, y, region = payload
        return unless GateProfiles.includes_position?(profile, x, y, region)
        context = { :map => profile[:map], :x => x, :y => y, :region => region }
      else
        event, page, menu, branch = payload
        choice = menu < 0 ? nil : { :menu => menu, :branch => branch }
        return unless GateProfiles.match(profile[:map], event, page, choice) == profile
        context = { :map => profile[:map], :event => event, :page => page, :choice => choice }
      end
      withdraw(previous) if previous && previous[:round]
      request = { :peer => packet.from_id, :token => token, :key => key,
        :context => context }
      @host_requests[packet.from_id] = request
      round = @rounds[key]
      unless round
        begin
          enabled = StoryInterpreter.with_view(nil) do
            !profile[:predicate] || profile[:predicate].call(request[:context])
          end
        rescue StandardError => error
          BSMP.log("[Gate] predicate #{key}: #{error.message}\n")
          reply(request, 'cancelled')
          return
        end
        unless enabled
          reply(request, 'bypass')
          return
        end
        round = @rounds[key] = { :profile => profile, :requests => {} }
      end
      request[:round] = round
      round[:requests][packet.from_id] = request
      recount(round)
    end

    def self.withdraw(request)
      round = request.delete(:round)
      return unless round
      round[:requests].delete(request[:peer])
      if round[:requests].empty?
        @rounds.delete(request[:key])
      else
        recount(round)
      end
    end

    def self.recount(round)
      requests = round[:requests].values
      current = members
      if (current - requests.map { |request| request[:peer] }).empty?
        @rounds.delete(round[:profile][:id])
        requests.each { |request| request.delete(:round) }
        if round[:profile][:story]
          @serial += 1
          token = "#{Session.generation}-#{@serial}"
          author = requests.first
          context = author[:context]
          payload = [author[:peer], context[:event], context[:page],
            requests.map { |request| [request[:peer], request[:token]] }]
          requests.each { |request| request[:grants] = requests }
          # Queue every remote grant before the local Fiber can publish steps.
          requests.sort_by { |request| request[:peer] == Session.local_id ? 1 : 0 }.
            each { |request| reply(request, 'start', payload, token) }
        else
          requests.each { |request| reply(request, 'pass') }
        end
      else
        requests.each { |request| reply(request, 'waiting', [requests.size, current.size]) }
      end
    end

    def self.receive_reply(packet)
      return unless Runtime.network_running?
      host = BSMP.host? ? Session.local_id : Runtime.client.server_user_id
      return unless packet.from_id == host
      message = decode(packet)
      return unless message
      token, key, operation, payload = message
      if operation == 'start'
        author, event, page, requests = payload
        local = requests.find { |row| row[0] == Session.local_id }
        request = local && @local[local[1]]
      else
        request = @local[token]
      end
      if operation == 'aborted' && request && request[:key] == key
        request[:run][:cancelled] = true if request[:run]
        request[:status] = :cancelled
        return
      end
      return unless request && request[:key] == key &&
        [:waiting, :cancelling].include?(request[:status]) && request[:generation] == Session.generation
      case operation
      when 'waiting'
        request[:count], request[:need] = payload
      when 'bypass', 'pass', 'cancelled'
        request[:status] = operation.to_sym
      when 'start'
        profile = GateProfiles.find(key)
        return unless profile[:story] && GateProfiles.match(profile[:map], event, page, profile[:choice]) == profile
        run = { :token => token, :map => profile[:map], :event => event, :page => page,
          :mirror => author != Session.local_id, :battle => 0, :started => true,
          :participants => requests.map { |row| row[0] }, :gate => key }
        run[:payer] = author if profile[:choice]
        if run[:mirror]
          run[:source] = author
          StoryInterpreter.observe_run(author, token)
        end
        return unless StoryInterpreter.start(run, event, page)
        request[:run], request[:status] = run, :start
      end
    end

    def self.close_window(request)
      window = request.delete(:window)
      window.dispose if window && !window.disposed?
    end

    # Both an event Fiber and a spatial gate's frame update use the same wait UI.
    def self.update_wait(request)
      return false unless [:waiting, :cancelling].include?(request[:status])
      unless Runtime.network_running? && request[:generation] == Session.generation
        request[:status] = :cancelled
        return false
      end
      window = request[:window] ||= Progress_Window.new.place_popup
      window.waiting = true
      window.text = BSMP.t('bsmp.ready_gate_wait') % [request[:count], request[:need]]
      window.progress = request[:count].to_f / request[:need]
      window.update
      cancel(request) if Input.trigger?(:B)
      [:waiting, :cancelling].include?(request[:status])
    end

    def self.await(request)
      Fiber.yield while update_wait(request)
      request
    ensure
      request[:status] == :start ? close_window(request) : discard_request(request)
    end

    def self.discard_request(request)
      close_window(request)
      if request[:run]
        run = request.delete(:run)
        StorySequence.finish(run)
        StoryInterpreter.finish(run)
      end
      @local.delete(request[:token])
    end

    def self.playing(run)
      request = @local.values.find { |entry| entry[:run].equal?(run) }
      request[:playing] = true if request
    end

    def self.finish(run)
      @local.delete_if { |token, request| request[:run].equal?(run) }
    end

    def self.abort(run)
      request = @local.values.find { |entry| entry[:run].equal?(run) }
      send_request(request, 'abandon', []) if request && Runtime.network_running?
    end

    # A map/setup or loaded save can replace the waiting Fiber entirely. Withdraw
    # its request; if the grant won the race, cancel that entire granted scene.
    def self.abandon_local(include_playing = false)
      @local.values.each do |request|
        next if request[:playing] && !include_playing
        abandon(request)
      end
    end

    def self.abandon(request)
      send_request(request, 'abandon', []) if Runtime.network_running?
      request[:status] = :cancelled
      request[:run][:cancelled] = true if request[:run]
      discard_request(request)
    end

    def self.peer_left(peer)
      return unless BSMP.host?
      previous = @host_requests.delete(peer)
      withdraw(previous) if previous && previous[:round]
      @rounds.values.each { |round| recount(round) }
    end

    def self.reset
      @local.each_value do |request|
        request[:status] = :cancelled
        Session.defer { close_window(request) }
      end
      @local, @host_requests, @rounds = {}, {}, {}
    end

    Events.register(Protocol::GATE_SESSION, :relay => :none,
      :server => method(:receive_request), :client => method(:receive_reply))
    Session.on(:peer_left) { |peer| peer_left(peer) }
    Session.on(:peer_joined) { |peer, name| @rounds.values.each { |round| recount(round) } if BSMP.host? }
    Session.on(:disconnected) { reset }
  end
end

class Game_Map
  alias bsmp_gate_session_map_setup setup
  def setup(map_id)
    BSMP::GateSessions.abandon_local
    bsmp_gate_session_map_setup(map_id)
  end
end

module DataManager
  class << self
    alias bsmp_gate_session_load_game load_game
    def load_game(index)
      BSMP::GateSessions.abandon_local(true)
      bsmp_gate_session_load_game(index)
    end

    alias bsmp_gate_session_new_game setup_new_game
    def setup_new_game
      BSMP::GateSessions.abandon_local(true)
      bsmp_gate_session_new_game
    end
  end
end
