require 'minitest/autorun'
require 'ostruct'
require_relative 'support/bsmp_rgss'

module RPG
  class BaseItem
    attr_accessor :id, :name, :description, :params, :key
    def initialize(id, key = false)
      @id, @key, @name, @description, @params = id, key, "Item #{id}", 'Description', [0] * 8
    end
    def key_item?; @key; end
  end
  class Item < BaseItem; end
  class Weapon < BaseItem; end
  class Armor < BaseItem; end
end

load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class TradeParty < Game_Party
  attr_accessor :in_battle
  def initialize; @items, @in_battle = Hash.new(0), false; end
  def bsmp_trade_item_number(item); @items[item]; end
  def max_item_number(item); 99; end
  def bsmp_trade_gain_item(item, amount, include_equip = false)
    @items[item] = [[@items[item] + amount, 0].max, max_item_number(item)].min
  end
  def all_items; @items.keys.select { |item| @items[item] > 0 }; end
end

# Three independent runtime states and inventories with explicit, delayable wire
# delivery. Runs the actual facade/coordinator/codec/reservation on every node.
class TradeNetwork
  T = BSMP::Trade
  attr_reader :nodes, :packets
  attr_accessor :current
  FIELDS = [:@view, :@view_host, :@reservation, :@notice, :@notice_at, :@inbox,
    :@completed, :@coordinator, :@serial, :@request_at, :@recovery_at,
    :@pending_offer, :@offer_revision]
  def initialize
    @packets = []
    @nodes = {}
    [1, 2, 3].each do |id|
      @nodes[id] = { :party => TradeParty.new, :online => true,
        :map => OpenStruct.new(:map_id => 8, :interpreter => OpenStruct.new(:running? => false)),
        :state => { :@inbox => [], :@completed => {} } }
    end
  end

  def on(id)
    if @current
      FIELDS.each { |field| @nodes[@current][:state][field] = T.instance_variable_get(field) }
    end
    @current = id
    node = @nodes[id]
    FIELDS.each { |field| T.instance_variable_set(field, node[:state][field]) }
    $game_party, $game_map = node.values_at(:party, :map)
    $game_player = OpenStruct.new(:transfer? => false)
    $game_message = OpenStruct.new(:busy? => false)
    BSMP::Session.instance_variable_set(:@local_id, id)
    BSMP::Session.instance_variable_set(:@role, id == 1 ? :host : :guest)
    BSMP::Session.instance_variable_set(:@state, node[:online] ? :ready : :disconnected)
    BSMP::Session.instance_variable_set(:@generation, 1)
    peers = @nodes.keys.select { |peer| peer != id && @nodes[peer][:online] }
    BSMP::Session.instance_variable_set(:@peers, Hash[peers.map { |peer| [peer, true] }])
    BSMP::Runtime.players = Hash[peers.map { |peer| [peer, OpenStruct.new(:map_id => @nodes[peer][:map].map_id)] }]
    BSMP::Runtime.server = Server.new(self, id)
    BSMP::Runtime.client = Client.new(self, id)
    yield if block_given?
  end

  class Server
    attr_reader :server_user_id
    def initialize(net, id); @net, @id, @server_user_id = net, id, 1; end
    def running?; @id == 1 && @net.nodes[@id][:online]; end
    def send_control(peer, type, data); @net.packets << [@id, peer, type, data]; end
  end
  class Client
    attr_reader :server_user_id
    def initialize(net, id); @net, @id, @server_user_id = net, id, 1; end
    def connected?; @id != 1 && @net.nodes[@id][:online]; end
    def send_packet(packet); @net.packets << [@id, 1, packet.type, packet.data]; end
  end

  def pump
    100.times do
      @nodes.each_key { |id| on(id) { T.update } if @nodes[id][:online] }
      break if @packets.empty? && @nodes.values.all? { |node| node[:state][:@inbox].empty? }
      deliver(@packets.shift) unless @packets.empty?
    end
  end

  def deliver(packet)
    from, to, type, data = packet
    return unless @nodes[to][:online]
    on(to) do
      message = BasicNetworkPacket.new(type, from, data)
      type == BSMP::Protocol::TRADE_ACTION ? T.receive_action(message) : T.receive_state(message)
    end
  end

  def view(id); on(id) { return T.view }; end
  def disconnect(id)
    on(1) { T.coordinator.drop(id) } unless id == 1
    on(id) { T.disconnected }
    @nodes[id][:online] = false
    @packets.reject! { |packet| packet[1] == id }
  end
end

class BSMPTradeTest < Minitest::Test
  T = BSMP::Trade
  M = T::Message
  def setup
    $data_items = [nil, RPG::Item.new(1), RPG::Item.new(2, true)]
    $data_weapons = [nil, RPG::Weapon.new(1)]
    $data_armors = [nil, RPG::Armor.new(1)]
    @item, @key, @weapon = $data_items[1], $data_items[2], $data_weapons[1]
    @network = TradeNetwork.new
    @network.on(1)
    @scene = Scene_Map.new
    SceneManager.define_singleton_method(:scene_is?) { |klass| klass == Scene_Map }
    @network.nodes[2][:party].bsmp_trade_gain_item(@item, 10)
    @network.nodes[3][:party].bsmp_trade_gain_item(@weapon, 2)
  end

  def active(first = 2, second = 3)
    @network.on(first) { assert T.request(second) }
    @network.pump
    @network.on(second) { assert T.incoming?; assert T.accept }
    @network.pump
    assert_equal 'active', @network.view(first)[:phase]
  end

  def offers(first = 2, second = 3)
    active(first, second)
    @network.on(first) { assert T.set_item(@item, 4) }
    @network.pump
    @network.on(second) { assert T.set_item(@weapon, 1) }
    @network.pump
  end

  def counts(id)
    party = @network.nodes[id][:party]
    [party.item_number(@item), party.item_number(@weapon)]
  end

  def test_fixed_wire_bytes_gift_and_malformed_payloads
    state = { :op => 'state', :token => '2-100-1-1', :phase => 'active', :revision => 3,
      :peers => [2, 3], :ready => 1, :map => 8, :reason => 'none', :offers => [[[0, 1, 4]], []] }
    bytes = "state;2-100-1-1;active;3;2;3;1;8;none\n0,1,4\n"
    assert_equal bytes, M.encode(state)
    assert_equal state, M.decode(bytes)
    assert_equal({ :op => 'offer', :token => '2-100-1-1', :revision => 3, :offer => [] },
      M.decode("offer;2-100-1-1;3\n"))
    ['', bytes + '\n', bytes.sub(';2;3;', ';2;2;'), bytes.sub(';1;8;', ';4;8;'),
     "offer;2-100-1-1;3\n0,1,4|0,1,5", "offer;2-100-1-1;3\n0,1,0",
     "offer;2-100-1-1;3\n3,1,1", "offer;2-100-1-1;3\n0,-1,2", "cancel;x;1",
     "confirm;2-100-1-1;3;extra", "request;2-100-1-1;3;0", 'x' * 2049].each do |data|
      assert_nil M.decode(data), data.inspect
    end
  end

  def test_guest_to_guest_exchange_needs_two_confirmations_and_never_rewards_host
    offers
    @network.on(2) { assert T.confirm }
    @network.pump
    assert_equal [10, 0], counts(2)
    assert_equal [0, 2], counts(3)
    @network.on(3) { assert T.confirm }
    @network.pump
    assert_equal [6, 1], counts(2)
    assert_equal [4, 1], counts(3)
    assert_equal [0, 0], counts(1)
    assert_nil @network.view(2)
    assert_nil @network.view(3)
    @network.on(1) do
      run = T.coordinator.records.values.first
      assert_equal 'committed', run[:phase]
      data = M.encode(run)
      2.times { @network.deliver([1, 2, BSMP::Protocol::TRADE_STATE, data]) }
    end
    assert_equal [6, 1], counts(2)
  end

  def test_host_can_give_a_gift
    @network.nodes[1][:party].bsmp_trade_gain_item(@item, 3)
    active(1, 2)
    @network.on(1) { assert T.set_item(@item, 3) }
    @network.pump
    [1, 2].each { |id| @network.on(id) { T.confirm }; @network.pump }
    assert_equal [0, 0], counts(1)
    assert_equal [13, 0], counts(2)
  end

  def test_offer_change_clears_both_confirmations_and_stale_confirm_is_ignored
    offers
    @network.on(2) { T.confirm }
    @network.pump
    old = @network.view(3).dup
    @network.on(3) { T.set_item(@weapon, 2) }
    @network.pump
    assert_equal 0, @network.view(2)[:ready]
    @network.deliver([3, 1, BSMP::Protocol::TRADE_ACTION,
      M.encode(:op => 'confirm', :token => old[:token], :revision => old[:revision])])
    @network.pump
    assert_equal 0, @network.view(2)[:ready]
    assert_equal [10, 0], counts(2)
  end

  def test_key_items_equipped_only_items_and_invalid_quantities_are_rejected
    active
    @network.on(2) do
      $game_party.gain_item(@key, 1)
      refute T.set_item(@key, 1)
      refute T.set_item(@weapon, 1) # only bag stock counts
      refute T.set_item(@item, 11)
      refute T.set_item(@item, -1)
      refute T.set_item(@item, 1.5)
    end
    @network.on(1) do
      run = T.coordinator.records.values.first
      T.coordinator.receive(2, :op => 'offer', :token => run[:token], :revision => 0, :offer => [[0, 2, 1]])
      assert_empty run[:offers][0]
    end
  end

  def test_refillable_flasks_are_rejected_locally_and_in_direct_network_offers
    active
    [2, 3].each do |id|
      flask = $data_items[id] = RPG::Item.new(id)
      @network.on(2) do
        $game_party.gain_item(flask, 5)
        refute flask.key_item?
        refute T.set_item(flask, 1)
        refute T.offer_pending?
      end
      state = @network.view(2)
      forged = M.encode(:op => 'offer', :token => state[:token],
        :revision => state[:revision], :offer => [[0, id, 1]])
      @network.deliver([2, 1, BSMP::Protocol::TRADE_ACTION, forged])
      @network.on(1) do
        run = T.coordinator.records[state[:token]]
        assert_equal [[], []], run[:offers]
        assert_equal state[:revision], run[:revision]
      end
    end
  end

  def test_refillable_flasks_cannot_be_reserved_in_either_trade_direction
    [2, 3].each do |id|
      flask = $data_items[id] = RPG::Item.new(id)
      @network.on(2) do
        $game_party.gain_item(flask, 5)
        [ [ [[0, id, 1]], [] ], [ [], [[0, id, 1]] ] ].each do |outgoing, incoming|
          error = assert_raises(ArgumentError) { T::Reservation.new($game_party, outgoing, incoming) }
          assert_equal 'untradeable item', error.message
        end
        assert_equal 5, $game_party.item_number(flask)
      end
    end
  end

  def test_blacklist_is_scoped_to_item_type_and_keeps_ordinary_consumables_tradeable
    assert BSMP::Inventory.tradeable?(RPG::Item.new(15)) # ordinary healing potion
    assert BSMP::Inventory.tradeable?(RPG::Weapon.new(2))
    assert BSMP::Inventory.tradeable?(RPG::Armor.new(3))
    refute BSMP::Inventory.tradeable?(RPG::Item.new(4, true)) # key outside the blacklist
    refute BSMP::Inventory.tradeable?(nil)
  end

  def test_fast_quantity_changes_are_coalesced_and_do_not_reorder_offer_rows
    active
    @network.nodes[2][:party].bsmp_trade_gain_item(@weapon, 1)
    @network.on(2) do
      (1..8).each { |count| assert T.set_item(@item, count) }
      assert_equal [[[0, 1, 1]]], @network.packets.map { |packet| M.decode(packet[3])[:offer] }
      assert_equal [[0, 1, 8]], T.editable_offer
      assert_empty T.own_offer
      assert T.offer_pending?
      refute T.confirm
      assert T.set_item(@weapon, 1)
      assert T.set_item(@item, 7)
      assert_equal [[0, 1, 7], [1, 1, 1]], T.editable_offer
    end
    @network.pump
    [2, 3].each do |id|
      @network.on(id) do
        assert_equal [[0, 1, 7], [1, 1, 1]], T.view[:offers][0]
        refute T.offer_pending?
      end
    end
    @network.on(2) { assert T.confirm }
  end

  def test_reversing_a_quantity_edit_waits_for_in_flight_offer_before_confirmation
    offers
    @network.on(2) do
      assert T.set_item(@item, 5)
      assert T.set_item(@item, 4)
      assert T.offer_pending?
      refute T.confirm
    end
    @network.pump
    @network.on(2) do
      assert_equal [[0, 1, 4]], T.own_offer
      refute T.offer_pending?
      assert T.confirm
    end
    assert_equal [[0, 1, 4]], @network.view(3)[:offers][0]
  end

  def test_concurrent_edits_converge_when_one_request_has_an_old_revision
    offers
    @network.on(2) { assert T.set_item(@item, 6) }
    @network.on(3) { assert T.set_item(@weapon, 2) }
    @network.pump
    [2, 3].each do |id|
      @network.on(id) do
        assert_equal [[[0, 1, 6]], [[1, 1, 2]]], T.view[:offers]
        assert_equal 0, T.view[:ready]
        refute T.offer_pending?
      end
    end
  end

  def test_quantity_edit_crossing_partner_confirmation_cancels_old_offer_without_loss
    offers
    @network.on(2) { assert T.confirm }
    @network.pump
    @network.on(3) { assert T.confirm }
    @network.deliver(@network.packets.shift) # host starts preparing; clients have not seen it yet
    @network.on(2) { assert T.set_item(@item, 5) }
    @network.pump
    assert_equal [10, 0], counts(2)
    assert_equal [0, 2], counts(3)
    [2, 3].each do |id|
      @network.on(id) do
        assert_nil T.view
        assert_nil T.reservation
        refute T.offer_pending?
      end
    end
  end

  def test_disconnect_drops_pending_quantity_edits
    active
    @network.on(2) { assert T.set_item(@item, 5) }
    @network.disconnect(2)
    @network.on(2) do
      refute T.offer_pending?
      assert_empty T.editable_offer
    end
  end

  def test_inventory_capacity_failure_aborts_both_without_item_loss
    @network.nodes[3][:party].bsmp_trade_gain_item(@item, 99)
    offers
    [2, 3].each { |id| @network.on(id) { T.confirm }; @network.pump }
    assert_equal [10, 0], counts(2)
    assert_equal [99, 2], counts(3)
    assert_nil @network.view(2)
    @network.on(2) { assert_nil T.reservation; assert_equal 'inventory', T.notice }
  end

  def test_missing_stock_during_prepare_cancels_exchange
    offers
    @network.nodes[2][:party].bsmp_trade_gain_item(@item, -9)
    [2, 3].each { |id| @network.on(id) { T.confirm }; @network.pump }
    assert_equal [1, 0], counts(2)
    assert_equal [0, 2], counts(3)
  end

  def test_reservation_queues_concurrent_changes_and_checks_net_capacity
    @network.on(2) do
      $game_party.bsmp_trade_gain_item(@item, 89)
      reservation = T::Reservation.new($game_party, [[0, 1, 4]], [[0, 1, 4]])
      T.instance_variable_set(:@reservation, reservation)
      $game_party.gain_item(@item, -2)
      assert_equal 93, $game_party.item_number(@item) # four reserved, two consumed
      reservation.finish(true)
      reservation.finish(true)
      T.instance_variable_set(:@reservation, nil)
      assert_equal 97, $game_party.item_number(@item)
      T.instance_variable_set(:@reservation, reservation)
      refute DataManager.load_game(0)
      refute DataManager.save_game(0)
    end
  end

  def test_departure_before_confirm_cancels_and_keeps_inventory
    offers
    @network.disconnect(3)
    @network.pump
    assert_nil @network.view(2)
    assert_equal [10, 0], counts(2)
    assert_equal [0, 2], counts(3)
  end

  def test_commit_interrupted_after_one_delivery_recovers_without_a_second_grant
    offers
    [2, 3].each { |id| @network.on(id) { T.confirm } }
    # Hold final delivery to node 3, while letting node 2 commit.
    held = nil
    100.times do
      [1, 2, 3].each { |id| @network.on(id) { T.update } }
      packet = @network.packets.shift
      break unless packet
      message = M.decode(packet[3])
      if packet[1] == 3 && message[:phase] == 'committed'
        held = packet
        break
      end
      @network.deliver(packet)
    end
    assert held
    assert_equal [6, 1], counts(2)
    assert_equal [0, 1], counts(3) # its offered weapon is reserved
    @network.disconnect(3)
    @network.on(3) { assert T.reservation; refute T.before_load }
    @network.nodes[3][:online] = true
    @network.on(3) { T.instance_variable_set(:@recovery_at, nil) }
    @network.pump
    assert_equal [4, 1], counts(3)
    @network.deliver(held)
    assert_equal [4, 1], counts(3)
    @network.on(3) { assert_nil T.reservation }
  end

  def test_unrelated_peer_cannot_accept_change_or_commit_someone_elses_trade
    active
    @network.on(1) do
      run = T.coordinator.records.values.first
      T.coordinator.receive(1, :op => 'offer', :token => run[:token], :revision => 0, :offer => [[0, 1, 5]])
      assert_equal [[], []], run[:offers]
    end
    @network.on(2) do
      state = T.view.merge(:op => 'state', :phase => 'committed')
      T.receive_state(BasicNetworkPacket.new(72, 3, M.encode(state)))
      assert_equal 'active', T.view[:phase]
    end
  end

  def test_busy_cross_requests_and_different_maps
    active
    @network.on(1) { assert T.request(2) }
    @network.pump
    assert_nil @network.view(1)
    assert_equal 'active', @network.view(2)[:phase]
    @network.nodes[3][:map].map_id = 9
    @network.pump
    assert_nil @network.view(2)
    @network.on(2) { refute T.request(3) }
  end

  def test_invitation_and_prepare_timeout_cancel_without_a_commit
    now, deliveries = 0.0, []
    coordinator = T::Coordinator.new(proc { now }, proc { |*| true }, proc { |*| true }) do |peer, data|
      deliveries << [peer, M.decode(data)]
    end
    token = '2-100-1-1'
    coordinator.receive(2, :op => 'request', :token => token, :peer => 3, :map => 8)
    now = 31
    coordinator.update
    assert_equal 'cancelled', coordinator.records[token][:phase]
    assert_equal 'timeout', deliveries.last[1][:reason]
    token = '2-100-1-2'
    coordinator.receive(2, :op => 'request', :token => token, :peer => 3, :map => 8)
    coordinator.receive(3, :op => 'accept', :token => token, :revision => 0)
    coordinator.receive(2, :op => 'offer', :token => token, :revision => 0, :offer => [[0, 1, 1]])
    [2, 3].each { |peer| coordinator.receive(peer, :op => 'confirm', :token => token, :revision => 1) }
    coordinator.receive(2, :op => 'prepared', :token => token, :revision => 1)
    now += 16
    coordinator.update
    assert_equal 'cancelled', coordinator.records[token][:phase]
    coordinator.receive(3, :op => 'prepared', :token => token, :revision => 1)
    assert_equal 'cancelled', deliveries.last[1][:phase]
    refute deliveries.any? { |_, state| state[:phase] == 'committed' }
  end

  def test_abort_after_prepare_unlocks_stock_only_after_coordinator_decision
    offers
    [2, 3].each { |id| @network.on(id) { T.confirm } }
    100.times do
      [1, 2, 3].each { |id| @network.on(id) { T.update } }
      packet = @network.packets.shift
      break unless packet
      if packet[1] == 3 && M.decode(packet[3])[:phase] == 'preparing'
        break
      end
      @network.deliver(packet)
    end
    @network.on(2) { assert T.reservation }
    assert_equal [6, 0], counts(2)
    @network.disconnect(3)
    @network.pump
    assert_equal [10, 0], counts(2)
    @network.on(2) { assert_nil T.reservation }
  end

  def test_malformed_or_unrequested_results_cannot_create_items
    @network.on(2) do
      message = { :op => 'state', :token => '2-100-1-1', :phase => 'committed', :revision => 0,
        :peers => [2, 3], :ready => 3, :map => 8, :reason => 'none', :offers => [[], [[1, 1, 2]]] }
      T.receive_state(BasicNetworkPacket.new(72, 1, M.encode(message)))
      assert_nil T.view
      assert_nil T.reservation
    end
    assert_equal [10, 0], counts(2)
  end
end
