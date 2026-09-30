require_relative 'support/bsmp_story_world'

module BSMP
  class Progress_Window
    attr_accessor :text, :progress, :waiting
    def place_popup; self; end
    def update; end
    def dispose; @disposed = true; end
    def disposed?; !!@disposed; end
  end
end
module Input
  def self.trigger?(key); key == :B && $story_peer[:cancel]; end
end
module Graphics
  def self.frame_count; $story_peer[:frame] || 0; end
  def self.frame_count=(value); $story_peer[:frame] = value; end
end
class SpatialGateServer
  def server_user_id; 1; end
  def send_control(peer, type, data)
    packet = BasicNetworkPacket.new(type, 1, data)
    packet.instance_variable_set(:@recipient, peer)
    $story_peer[:packets] << packet
  end
end
class Game_Player
  attr_accessor :x, :y, :blocked
  def initialize; @x, @y, @direction = 77, 14, 4; end
  def set_direction(d); @direction = d; end
  def reverse_dir(d); 10 - d; end
  def moving?; false; end
  def passable?(*); !@blocked; end
  def diagonal_passable?(*); !@blocked; end
  # The stock movement endpoint beneath the real ReadyGate hooks.
  def bsmp_gate_move_straight(d, turn_ok = true)
    return unless passable?(@x, @y, d)
    @x = $game_map.round_x_with_direction(@x, d)
    @y = $game_map.round_y_with_direction(@y, d)
  end
  def bsmp_gate_move_diagonal(h, v)
    return unless diagonal_passable?(@x, @y, h, v)
    @x = $game_map.round_x_with_direction(@x, h)
    @y = $game_map.round_y_with_direction(@y, v)
  end
end
class Game_Map
  def region_id(x, y)
    map_id == 92 && SpatialGatesTest::FIXTURE['region1'].include?([x, y]) ? 1 : 0
  end
  def events_xy(x, y); []; end
  def round_x_with_direction(x, d); (x + {4 => -1, 6 => 1}.fetch(d, 0)) % 100; end
  def round_y_with_direction(y, d); (y + {8 => -1, 2 => 1}.fetch(d, 0)) % 30; end
end
class SpatialBossEvent < Game_Event
  def initialize(pages); @event = StoryEventData.new(pages); refresh; end
  def refresh
    stage = $game_variables[56]
    @page = @event.pages[$game_switches[37] ? 2 : (stage >= 2 ? 1 : 0)] if stage > 0 || $game_switches[37]
  end
end
class Game_Interpreter
  alias spatial_test_common_event command_117
  def command_117
    raise "Missing CE #{@params[0]} in Map092 fixture" unless $data_common_events[@params[0]]
    spatial_test_common_event
  end
  # Extracted Get Location Info (285), including the region mode used by EV032.
  def command_285
    if @params[2] == 0
      x, y = @params[3], @params[4]
    else
      x, y = $game_variables[@params[3]], $game_variables[@params[4]]
    end
    value = case @params[1]
    when 0 then $game_map.terrain_tag(x, y)
    when 1 then $game_map.event_id_xy(x, y)
    when 2..4 then $game_map.tile_id(x, y, @params[1] - 2)
    else $game_map.region_id(x, y)
    end
    $game_variables[@params[0]] = value
  end
end

class SpatialGatesTest < StoryWorldTest
  GP = BSMP::GateProfiles
  SG = BSMP::SpatialGates
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_map092.json', __dir__)))

  def setup
    super
    GP.build_index
    @offsets = Hash.new(0)
    $disable_player_move = false
    FIXTURE.each { |key, rows| $data_common_events[key[2..-1].to_i] = StoryCommon.new(commands(rows)) if key.start_with?('ce') }
  end

  def teardown
    @peers.each { |p| select(p); SG.reset }
    GP.build_index
  end

  def select(p)
    super
    BSMP::Runtime.server = SpatialGateServer.new
  end

  def pair(owner_id = 1, outcome = 0)
    [1, 2].map do |id|
      p = peer(id, id == owner_id, outcome)
      p[:map].map_id = 92
      pages = (0..3).map { |page| StoryPage.new(page < 2 ? 3 : 0, commands(FIXTURE["92/1/#{page}"])) }
      p[:map].events = {1 => SpatialBossEvent.new(pages)}
      p[:parallel] = Game_Interpreter.new
      p
    end
  end

  def flush
    @peers.each do |from|
      packets = from[:packets][@offsets[from[:id]]..-1]
      @offsets[from[:id]] = from[:packets].size
      packets.each do |packet|
        @peers.each do |to|
          next if to == from
          target = packet.instance_variable_get(:@recipient)
          next if target && target != to[:id]
          next if packet.type == P::GATE_SESSION && !target && to[:id] != 1
          select(to)
          if packet.type == P::GATE_SESSION
            target ? G.receive_reply(packet) : G.receive_request(packet)
          else
            BSMP::Events.on_packet(packet)
          end
        end
      end
    end
  end

  def step(p, method = :move_straight, args = [4])
    select(p)
    p[:player].send(method, *args)
  end

  def frame(p, scene = false)
    select(p)
    Graphics.frame_count += 1
    if scene && p[:owner] && !p[:switches][37] && !p[:self_switches][[92, 32, 'A']]
      parallel = p[:parallel]
      parallel.setup(commands(FIXTURE['92/32/0']), 32) unless parallel.running?
      parallel.update
    end
    if scene && p[:owner] && p[:variables][56] > 0 && !p[:started] && !SG.active?
      p[:started] = true
      p[:map].events[1].refresh
      p[:map].interpreter.setup(p[:map].events[1].instance_variable_get(:@page).list, 1)
    end
    tick(p)
    p[:player].update
  end

  def pump(scene = false, count = 4)
    count.times { flush; @peers.each { |p| frame(p, scene) }; flush }
  end

  def position(p); [p[:player].x, p[:player].y]; end

  def test_real_guardian_scene_waits_for_both_then_plays_both_pages_and_one_battle
    [:blacklist, :whitelist].each do |mode|
      [[1, 0], [2, 0], [1, 2], [2, 2]].each do |owner_id, outcome|
        setup
        BSMP.settings.world_sync_mode = mode
        host, guest = pair(owner_id, outcome)
        step(guest)
        pump(true, 10)
        assert_equal [77, 14], position(guest)
        assert_equal [0, 0], @peers.map { |p| p[:variables][56] }
        assert @peers.all? { |p| p[:messages].empty? && p[:battles] == 0 }
        step(host)
        # Delay the viewer: its queued start must pin page 0 even after the
        # author advanced V56 and began page 1.
        pump(true, 4)
        owner = @peers.find { |p| p[:owner] }
        12.times { frame(owner, true); flush }
        pump(true, 200)
        assert_equal host[:messages], guest[:messages]
        assert_equal host[:transfers], guest[:transfers]
        assert_equal(outcome == 2 ? 1 : 0, host[:transfers].size)
        assert host[:messages].any? { |text| text.include?('Структура корпуса') }
        assert_equal 1, @peers.map { |p| p[:battles] }.inject(:+)
        @peers.each do |p|
          select(p)
          assert_equal 2, p[:variables][56]
          assert p[:switches][37]
          refute p[:map].interpreter.running?
          assert_empty S.instance_variable_get(:@runs)
        end
      end
    end
  end

  def test_cancel_retry_and_diagonal_arrival_on_another_region_cell
    host, guest = pair
    step(guest)
    pump
    select(guest)
    refute guest[:player].movable?
    refute guest[:map].setup_starting_event
    guest[:cancel] = true
    pump
    assert_equal [77, 14], position(guest)
    select(guest)
    refute SG.active?
    refute R.completed?('92:origin_keeper')
    guest[:cancel] = false
    step(guest)
    host[:player].y = 12
    step(host, :move_diagonal, [4, 2])
    pump
    assert_equal [76, 14], position(guest)
    assert_equal [76, 13], position(host)
    @peers.each { |p| select(p); assert_empty G.instance_variable_get(:@local) }
  end

  def test_cancel_losing_to_host_grant_still_obeys_the_committed_pass
    host, guest = pair
    step(guest)
    flush
    select(guest)
    G.cancel(SG.instance_variable_get(:@pending)[:request])
    step(host) # Host grants before receiving the queued cancel.
    pump
    assert_equal [76, 14], position(host)
    assert_equal [76, 14], position(guest)
  end

  def test_predicate_bypass_does_not_consume_future_gathering
    host, guest = pair
    host[:variables][56] = 2
    step(guest)
    pump
    assert_equal [76, 14], position(guest)
    select(guest)
    refute R.completed?('92:origin_keeper')
    step(guest, :move_straight, [6])
    host[:variables][56] = 0
    step(guest)
    pump
    assert_equal [77, 14], position(guest)
    select(guest)
    assert SG.active?
  end

  def test_predicate_is_frozen_while_the_group_gathers
    host, guest = pair
    step(guest)
    pump
    host[:variables][56] = 1
    step(host)
    pump
    assert_equal [76, 14], position(host)
    assert_equal [76, 14], position(guest)
    @peers.each { |p| select(p); assert R.completed?('92:origin_keeper') }
  end

  def test_guest_gathering_survives_host_arriving_from_another_map
    host, guest = pair(2)
    select(host)
    host[:map].setup(91)
    step(guest)
    pump
    assert_equal [77, 14], position(guest)
    select(host)
    host[:map].setup(92)
    step(host)
    pump
    assert_equal [76, 14], position(host)
    assert_equal [76, 14], position(guest)
  end

  def test_revisit_after_encounter_bypasses_without_waiting_for_other_player
    host, guest = pair
    host[:switches][37], host[:variables][56] = true, 2
    select(guest)
    R.mark_completed('92:origin_keeper')
    guest[:map].setup(91)
    guest[:map].setup(92)
    refute R.completed?('92:origin_keeper')
    step(guest)
    pump
    assert_equal [76, 14], position(guest)
    assert_equal [77, 14], position(host)
    refute SG.active?
  end

  def test_overlapping_bypassed_tile_and_region_do_not_recheck_each_other_forever
    host, guest = pair
    GP.build_index(92 => {:tile => {:tiles => [[76, 14]], :predicate => proc { false }},
      :region => {:region => 1, :predicate => proc { false }}})
    step(guest)
    pump(false, 10)
    assert_equal [76, 14], position(guest)
    refute SG.active?
    assert_empty G.instance_variable_get(:@local)
  end

  def test_tiles_share_one_gate_and_work_on_a_looping_map
    host, guest = pair
    GP.build_index(92 => {:edge => {:tiles => [[0, 14], [0, 15]]}})
    host[:player].x = guest[:player].x = 99
    guest[:player].y = 15
    step(guest, :move_straight, [6])
    pump
    assert_equal [99, 15], position(guest)
    step(host, :move_straight, [6])
    pump
    assert_equal [0, 14], position(host)
    assert_equal [0, 15], position(guest)
    step(guest, :move_straight, [4])
    step(guest, :move_straight, [6])
    assert_equal [0, 15], position(guest)
  end

  def test_walks_within_a_region_and_ordinary_offline_or_blocked_steps_do_not_gather
    host, guest = pair
    guest[:player].x = 76
    step(guest, :move_straight, [2])
    assert_equal [76, 15], position(guest)
    refute SG.active?
    guest[:player].x, guest[:player].y = 77, 14
    guest[:player].blocked = true
    step(guest)
    refute SG.active?
    guest[:player].blocked, guest[:network] = false, false
    step(guest)
    assert_equal [76, 14], position(guest)
    refute SG.active?
  end

  def test_map_change_disconnect_and_external_relocation_discard_the_pending_step
    [:map, :disconnect, :position, :load].each do |action|
      setup
      host, guest = pair
      step(guest)
      pump
      select(guest)
      request = SG.instance_variable_get(:@pending)[:request]
      window = request[:window]
      case action
      when :map then guest[:map].setup(91)
      when :disconnect then guest[:network] = false
      when :position then guest[:player].x = 80
      when :load then DataManager.load_game(1)
      end
      frame(guest)
      refute SG.active?
      assert_equal action == :position ? [80, 14] : [77, 14], position(guest)
      assert window.disposed?
      assert_empty G.instance_variable_get(:@local)
    end
  end

  def test_departure_releases_the_remaining_waiter_and_menu_stays_closed_on_cancel_frame
    host, guest = pair
    step(host)
    frame(host)
    host[:cancel] = true
    frame(host)
    select(host)
    menu = Scene_Map.new
    menu.instance_variable_set(:@menu_calling, true)
    menu.update_call_menu
    refute menu.instance_variable_get(:@menu_calling)
    host[:cancel] = false
    step(host)
    select(host)
    @peers.delete(guest)
    BSMP::Session.instance_variable_set(:@peers, {})
    G.peer_left(2)
    frame(host)
    assert_equal [76, 14], position(host)
  end

  def test_codec_has_fixed_walk_bytes_and_rejects_bad_addresses_and_duplicates
    host, guest = pair
    bytes = ['02040103302d31011039323a6f726967696e5f6b6565706572010477616c6b0203009801001c0002'].pack('H*')
    assert_equal bytes, G.encode('0-1', '92:origin_keeper', 'walk', [76, 14, 1])
    packet = BasicNetworkPacket.new(P::GATE_SESSION, 2, bytes)
    assert_equal ['0-1', '92:origin_keeper', 'walk', [76, 14, 1]], G.decode(packet)
    (0...bytes.bytesize).each { |n| assert_nil G.decode(BasicNetworkPacket.new(P::GATE_SESSION, 2, bytes[0, n])) }
    [[-1, 14, 1], [76, 14, 64], [76, 14], [76, '14', 1]].each do |payload|
      assert_nil G.decode(BasicNetworkPacket.new(P::GATE_SESSION, 2, G.encode('0-1', '92:origin_keeper', 'walk', payload)))
    end
    select(host)
    bad = G.encode('0-1', '92:origin_keeper', 'walk', [76, 14, 2])
    G.receive_request(BasicNetworkPacket.new(P::GATE_SESSION, 2, bad))
    assert_empty G.instance_variable_get(:@rounds)
    event_address = G.encode('0-1', '92:origin_keeper', 'enter', [1, 0, -1, -1])
    G.receive_request(BasicNetworkPacket.new(P::GATE_SESSION, 2, event_address))
    assert_empty G.instance_variable_get(:@rounds)
    G.receive_request(BasicNetworkPacket.new(P::GATE_SESSION, 999, bytes))
    assert_empty G.instance_variable_get(:@rounds)
    2.times { G.receive_request(packet) }
    assert_equal [2], G.instance_variable_get(:@rounds)['92:origin_keeper'][:requests].keys
  end
end
