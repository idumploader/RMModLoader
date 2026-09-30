# Trade owns its negotiations, coordinator decisions and local reservations.
# The transport only authenticates/routs packets; UI only presents this state.
module BSMP
  module Trade
    class Coordinator
      attr_reader :records

      def initialize(clock, present, valid_offer, &deliver)
        @clock, @present, @valid_offer, @deliver = clock, present, valid_offer, deliver
        @records, @busy, @requested_at = {}, {}, {}
      end

      def terminal?(run)
        %w[committed cancelled].include?(run[:phase])
      end

      def publish(run, peer = nil)
        data = Message.encode(run)
        (peer ? [peer] : run[:peers]).each { |id| @deliver.call(id, data) }
      end

      def receive(peer, message)
        return request(peer, message) if message[:op] == 'request'
        run = @records[message[:token]]
        return unless run && run[:peers].include?(peer)
        index = run[:peers].index(peer)
        bit = 1 << index
        if message[:op] == 'recover'
          publish(run, peer)
          return
        end
        if terminal?(run)
          run[:acked] |= bit if message[:op] == 'ack'
          publish(run, peer) unless message[:op] == 'ack'
          return
        end
        if message[:op] == 'cancel' || message[:op] == 'failed'
          finish(run, 'cancelled', message[:op] == 'failed' ? 'inventory' : 'cancelled')
          return
        end
        return unless message[:revision] == run[:revision]
        return finish(run, 'cancelled', 'unavailable') unless present?(run)
        case message[:op]
        when 'accept'
          return unless run[:phase] == 'invited' && index == 1
          run[:phase] = 'active'
        when 'offer'
          return unless run[:phase] == 'active' && @valid_offer.call(message[:offer])
          return if run[:offers][index] == message[:offer]
          run[:offers][index] = message[:offer]
          run[:revision] += 1
          run[:ready] = 0
        when 'confirm'
          return unless run[:phase] == 'active' && run[:offers].any? { |offer| !offer.empty? }
          run[:ready] |= bit
          if run[:ready] == 3
            run[:phase] = 'preparing'
            run[:prepared] = 0
          end
        when 'prepared'
          return unless run[:phase] == 'preparing'
          run[:prepared] |= bit
          return finish(run, 'committed', 'none') if run[:prepared] == 3
          return
        else
          return
        end
        run[:updated_at] = @clock.call
        publish(run)
      end

      def request(peer, message)
        token = message[:token]
        previous = @records[token]
        if previous
          publish(previous, peer) if previous[:peers][0] == peer
          return
        end
        # Bind a caller-generated nonce to the authenticated sender.
        return unless token.split('-')[0].to_i == peer && peer != message[:peer]
        now = @clock.call
        last = @requested_at[peer]
        @requested_at[peer] = now
        run = { :op => 'state', :token => token, :phase => 'invited', :revision => 0,
          :peers => [peer, message[:peer]], :offers => [[], []], :ready => 0,
          :prepared => 0, :acked => 0, :map => message[:map], :reason => 'none', :updated_at => now }
        if (last && now - last < 2) || run[:peers].any? { |id| @busy[id] }
          run[:phase], run[:reason] = 'cancelled', 'busy'
          return publish(run, peer)
        end
        unless present?(run)
          run[:phase], run[:reason] = 'cancelled', 'unavailable'
          return publish(run, peer)
        end
        @records[token] = run
        run[:peers].each { |id| @busy[id] = token }
        publish(run)
      end

      def present?(run)
        run[:peers].all? { |id| @present.call(id, run[:map]) }
      end

      def finish(run, phase, reason)
        return if terminal?(run)
        run[:phase], run[:reason] = phase, reason
        run[:peers].each { |id| @busy.delete(id) if @busy[id] == run[:token] }
        # Record the decision BEFORE sending either participant a result.
        publish(run)
      end

      def drop(peer)
        token = @busy[peer]
        finish(@records[token], 'cancelled', 'left') if token
      end

      def stop
        @records.values.each { |run| finish(run, 'cancelled', 'left') unless terminal?(run) }
      end

      def update
        now = @clock.call
        @busy.values.uniq.each do |token|
          run = @records[token]
          limit = case run[:phase]
          when 'invited' then INVITE_SECONDS
          when 'preparing' then PREPARE_SECONDS
          else IDLE_SECONDS
          end
          if !present?(run)
            finish(run, 'cancelled', 'unavailable')
          elsif now - run[:updated_at] >= limit
            finish(run, 'cancelled', 'timeout')
          end
        end
      end
    end

    class << self
      attr_reader :view, :reservation, :notice
    end
    @inbox, @completed = [], {}

    def self.coordinator
      @coordinator ||= Coordinator.new(proc { Time.now.to_f }, method(:peer_present?), method(:valid_offer?)) do |peer, data|
        deliver(peer, data)
      end
    end

    def self.host_id
      BSMP.host? ? Session.local_id : Runtime.client.server_user_id
    end

    def self.peer_present?(peer, map)
      if peer == Session.local_id
        Session.state == :ready && $game_map && $game_map.map_id == map
      else
        player = Runtime.players[peer]
        Session.peer_ids.include?(peer) && player && player.map_id == map
      end
    end

    def self.available_here?
      Runtime.network_running? && Session.state == :ready && SceneManager.scene_is?(Scene_Map) &&
        $game_party && !$game_party.in_battle && !Battle.client_session? && !Battle.host_session? &&
        !Battle.pending && $game_map && !$game_map.interpreter.running? &&
        $game_player && !$game_player.transfer? && !$game_message.busy?
    end

    def self.partner
      @view && @view[:peers].find { |peer| peer != Session.local_id }
    end

    def self.incoming?
      @view && @view[:phase] == 'invited' && @view[:peers][1] == Session.local_id
    end

    def self.reservation_disconnected?
      @reservation && (!Runtime.network_running? || Session.state != :ready || host_id != @view_host)
    end

    def self.can_trade_with?(peer)
      return false unless available_here? && !@reservation && peer_present?(peer, $game_map.map_id)
      !@view || (incoming? && partner == peer)
    end

    def self.valid_offer?(offer)
      offer.all? { |type, id, count| Inventory.tradeable?(Inventory.item(type, id)) }
    end

    def self.local_index
      @view && @view[:peers].index(Session.local_id)
    end

    def self.own_offer
      @view && local_index ? @view[:offers][local_index] : []
    end

    def self.other_offer
      @view && local_index ? @view[:offers][1 - local_index] : []
    end

    # UI edits are immediate, but only one offer is sent for each host revision.
    # Held quantity keys accumulate here while the previous edit is in flight.
    # own_offer remains the host-approved offer used for inventory reservation.
    def self.editable_offer
      @pending_offer || own_offer
    end

    def self.offer_pending?
      !!@pending_offer
    end

    def self.clear_offer_edit
      @pending_offer = @offer_revision = nil
    end

    def self.flush_offer_edit
      return unless @pending_offer && @view && @view[:phase] == 'active'
      return if @offer_revision == @view[:revision]
      if @pending_offer == own_offer
        clear_offer_edit
      else
        @offer_revision = @view[:revision]
        action('offer', :offer => @pending_offer)
      end
    end

    def self.request(peer)
      return false unless can_trade_with?(peer)
      return accept if incoming?
      clear_offer_edit
      @serial = (@serial || 0) + 1
      token = [Session.local_id, (Time.now.to_f * 1000000).to_i, Session.generation, @serial].join('-')
      @view = { :token => token, :peers => [Session.local_id, peer], :phase => 'invited',
        :revision => 0, :offers => [[], []], :ready => 0, :map => $game_map.map_id, :reason => 'none' }
      @view_host = host_id
      @request_at = Time.now.to_f
      @notice = nil
      send_action(:op => 'request', :token => token, :peer => peer, :map => $game_map.map_id)
      true
    end

    def self.accept
      return false unless incoming? && available_here?
      action('accept')
      true
    end

    def self.action(op, extra = {})
      return unless @view
      send_action({ :op => op, :token => @view[:token], :revision => @view[:revision] }.merge(extra))
    end

    def self.send_action(message)
      return unless Runtime.network_running?
      data = Message.encode(message)
      if BSMP.host?
        @inbox << [:action, Session.local_id, data]
      else
        Runtime.client.send_packet(BasicNetworkPacket.new(Protocol::TRADE_ACTION, 0, data))
      end
    end

    def self.deliver(peer, data)
      return unless Runtime.network_running?
      if peer == Session.local_id
        @inbox << [:state, Session.local_id, data]
      elsif Session.peer_ids.include?(peer)
        Runtime.server.send_control(peer, Protocol::TRADE_STATE, data)
      end
    end

    def self.set_item(item, count)
      return false unless @view && @view[:phase] == 'active' && !@reservation
      return false unless Inventory.tradeable?(item) && count.is_a?(Integer) && count >= 0 &&
        count <= [MAX_COUNT, $game_party.item_number(item)].min
      key = Inventory.identity(item)
      offer = editable_offer.map { |row| row.dup }
      position = offer.index { |row| row[0, 2] == key }
      if count == 0
        offer.delete_at(position) if position
      elsif position
        offer[position][2] = count
      else
        offer << [*key, count]
      end
      return false if offer.size > MAX_ITEMS
      @pending_offer = offer
      flush_offer_edit
      true
    end

    def self.confirm
      return false unless @view && @view[:phase] == 'active' && !offer_pending?
      return false unless @view[:offers].any? { |items| !items.empty? }
      action('confirm')
      true
    end

    def self.cancel
      return false if @reservation
      action('cancel')
      true
    end

    def self.receive_action(packet)
      message = Message.decode(packet.data)
      return unless BSMP.host? && message && message[:op] != 'state'
      coordinator.receive(packet.from_id, message)
    end

    def self.receive_state(packet)
      message = Message.decode(packet.data)
      return unless message && message[:op] == 'state' && packet.from_id == host_id
      return unless message[:peers].include?(Session.local_id)
      key = [packet.from_id, message[:token]]
      if @completed[key]
        send_action(:op => 'ack', :token => message[:token], :revision => message[:revision])
        return
      end
      if @view && (@view[:token] != message[:token] || @view_host != packet.from_id)
        send_action(:op => 'cancel', :token => message[:token], :revision => message[:revision])
        return
      end
      unless @view
        return unless message[:phase] == 'invited' && message[:peers][1] == Session.local_id
        unless available_here?
          send_action(:op => 'cancel', :token => message[:token], :revision => message[:revision])
          return
        end
        @notice = nil
      end
      return if @view && message[:revision] < @view[:revision]
      # A prepare/result must describe the last displayed, mutually confirmed
      # offer. Never accept unsolicited inventory from a different transaction.
      if %w[preparing committed].include?(message[:phase])
        return unless @view && message[:revision] == @view[:revision] &&
          message[:offers] == @view[:offers] && message[:peers] == @view[:peers]
      end
      @view, @view_host = message, packet.from_id
      @request_at = nil
      case message[:phase]
      when 'active'
        flush_offer_edit
      when 'preparing'
        prepare
      when 'committed', 'cancelled'
        finish_local(message, key)
      end
    end

    def self.prepare
      # A newer local edit can cross the partner's confirmation on the wire.
      # Refuse preparation of the old offer instead of trading unseen changes.
      return action('cancel') if offer_pending?
      if !@reservation
        unless available_here? && $game_map.map_id == @view[:map]
          action('failed')
          return
        end
        begin
          @reservation = Reservation.new($game_party, own_offer, other_offer)
        rescue ArgumentError
          action('failed')
          return
        end
      end
      action('prepared')
    end

    def self.finish_local(message, key)
      return if message[:phase] == 'committed' && !@reservation
      @reservation.finish(message[:phase] == 'committed') if @reservation
      @reservation = nil
      @completed[key] = true
      @notice = message[:phase] == 'committed' ? 'complete' : message[:reason]
      @notice_at = Time.now.to_f
      action('ack')
      @view = @view_host = nil
      clear_offer_edit
    end

    def self.update
      # Host loopback is queued to keep delivery order identical to remote peers.
      32.times do
        entry = @inbox.shift
        break unless entry
        side, peer, data = entry
        packet = BasicNetworkPacket.new(0, peer, data)
        side == :action ? receive_action(packet) : receive_state(packet)
      end
      coordinator.update if BSMP.host?
      if @view && !@reservation
        if !available_here? || !peer_present?(partner, @view[:map])
          action('cancel')
        elsif @request_at && Time.now.to_f - @request_at > INVITE_SECONDS
          action('cancel')
          @view = nil
          clear_offer_edit
          @notice, @notice_at = 'timeout', Time.now.to_f
        end
      end
      if @reservation && Runtime.network_running? && Session.state == :ready && host_id == @view_host
        now = Time.now.to_f
        if !@recovery_at || now - @recovery_at >= 2
          @recovery_at = now
          action('recover')
        end
      end
      @notice = nil if @notice_at && Time.now.to_f - @notice_at > 8
    end

    def self.leaving
      if BSMP.host?
        coordinator.stop
        update # consume the host's own cancellation before losing its identity
      elsif @view
        action('cancel')
      end
    end

    def self.disconnected
      @coordinator.stop if @coordinator
      @inbox.clear
      # A prepared participant cannot infer abort from a broken connection:
      # the other side may already have committed. Keep its reservation and ask
      # the SAME host for the retained decision on reconnect (no guessed refund).
      @view = @view_host = nil unless @reservation
      clear_offer_edit
      @request_at = nil
    end

    def self.before_load
      return false if @reservation
      cancel
      @view = @view_host = nil
      clear_offer_edit
      true
    end

    Events.register(Protocol::TRADE_ACTION, :server => method(:receive_action))
    Events.register(Protocol::TRADE_STATE, :client => method(:receive_state))
    Session.on(:peer_left) { |id| coordinator.drop(id) if BSMP.host? }
    Session.on(:leaving) { leaving }
    Session.on(:disconnected) { disconnected }
  end
end

module BSMP::Runtime
  class << self
    alias bsmp_trade_net_pump net_pump
    def net_pump
      bsmp_trade_net_pump
      BSMP::Trade.update
    end
  end
end

module DataManager
  class << self
    alias bsmp_trade_load_game load_game
    def load_game(index)
      return false unless BSMP::Trade.before_load
      bsmp_trade_load_game(index)
    end

    alias bsmp_trade_setup_new_game setup_new_game
    def setup_new_game
      return false unless BSMP::Trade.before_load
      bsmp_trade_setup_new_game
    end

    alias bsmp_trade_save_game save_game
    def save_game(index)
      return false if BSMP::Trade.reservation
      bsmp_trade_save_game(index)
    end
  end
end
