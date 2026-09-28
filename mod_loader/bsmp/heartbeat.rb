# BSMP Heartbeat — addressed liveness probes, independent of roster ping and FPS.
module BSMP
  module Heartbeat
    INTERVAL = 1.0
    WARNING_AFTER = 3.0
    LOST_AFTER = 10.0

    module Message
      def self.encode(kind, sequence); "#{kind};#{sequence}"; end
      def self.decode(data)
        match = /\A(request|reply);([1-9][0-9]{0,19})\z/.match(data)
        match && [match[1], match[2].to_i]
      end
    end

    # RGSS Ruby lacks Process.clock_gettime. Use elapsed wall time, with rollback
    # rebasing below; Graphics.frame_count would hide stalls and depend on FPS.
    def self.now; Time.now.to_f; end

    def self.reset
      @active = false
      @peers = {}
      @pending = {}
      @last_reply = @last_send = @last_clock = nil
      @last_ack = 0
      # Do not reuse request numbers on reconnect: a queued old reply must not match.
      @sequence ||= 0
    end

    def self.start
      reset
      @active = true
      @last_reply = @last_clock = now
    end

    def self.clock
      time = now
      if @last_clock && time < @last_clock
        @last_reply = time
        @last_send = nil
        @pending.clear
        @peers.each_value { |peer| peer[:seen] = time }
      end
      @last_clock = time
      time
    end

    def self.peer_joined(id, nickname)
      return unless @active && Session.role == :host
      @peers[id] = { :seen => clock, :sequence => 0, :name => nickname }
    end

    def self.peer_left(id); @peers.delete(id); end

    def self.update
      return unless @active && Session.role == :guest
      time = clock
      @pending.delete_if { |_, sent| time - sent >= WARNING_AFTER }
      return if @last_send && time - @last_send < INTERVAL
      @last_send = time
      @sequence += 1
      @pending[@sequence] = time
      Runtime.client.send_packet(BasicNetworkPacket.new(Protocol::HEARTBEAT, 0,
        Message.encode('request', @sequence)))
    end

    # Called only for packets authenticated by the transport as host-originated.
    def self.receive_reply(data)
      return unless @active && Session.role == :guest
      fields = Message.decode(data)
      return unless fields && fields[0] == 'reply'
      time = clock
      sequence = fields[1]
      sent = @pending.delete(sequence)
      return unless sent && sequence > @last_ack && time - sent < WARNING_AFTER
      @last_ack = sequence
      @last_reply = time
    end

    # Admission is checked by Net before this method. Never relay a probe.
    def self.receive_request(id, data)
      return unless @active && Session.role == :host
      fields = Message.decode(data)
      peer = @peers[id]
      return unless fields && fields[0] == 'request' && peer
      sequence = fields[1]
      return if sequence <= peer[:sequence]
      peer[:sequence], peer[:seen] = sequence, clock
      Runtime.server.send_control(id, Protocol::HEARTBEAT, Message.encode('reply', sequence))
    end

    def self.severity(age)
      return :lost if age >= LOST_AFTER
      return :warning if age >= WARNING_AFTER
      nil
    end

    # Rows for UI: [peer name, severity]. Healthy connections have no indicator.
    def self.warnings
      return [] unless @active
      time = clock
      if Session.role == :guest
        level = severity(time - @last_reply)
        return level ? [[BSMP.t('bsmp.connection_host'), level]] : []
      end
      return [] unless Session.role == :host
      @peers.map do |id, peer|
        level = severity(time - peer[:seen])
        next unless level
        player = Runtime.players[id]
        name = player ? player.nickname.to_s : peer[:name].to_s
        name = BSMP.t('bsmp.name_player') if name.empty?
        [name, level]
      end.compact
    end

    reset
  end
end

BSMP::Session.on(:connected) { BSMP::Heartbeat.start }
BSMP::Session.on(:peer_joined) { |id, nickname| BSMP::Heartbeat.peer_joined(id, nickname) }
BSMP::Session.on(:peer_left) { |id| BSMP::Heartbeat.peer_left(id) }
BSMP::Session.on(:disconnected) { |reason| BSMP::Heartbeat.reset }

BSMP::Events.register(BSMP::Protocol::HEARTBEAT,
  :relay => :none,
  :server => proc { |packet| BSMP::Heartbeat.receive_request(packet.from_id, packet.data) },
  :client => proc { |packet| BSMP::Heartbeat.receive_reply(packet.data) })
