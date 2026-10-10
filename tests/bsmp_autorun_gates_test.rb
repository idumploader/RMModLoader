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

# Stock foreground scheduling around the real world-event and mirror hooks.
class Game_Map
  def setup_starting_map_event
    event = @events.values.find { |e| e.starting }
    event.clear_starting_flag if event
    @interpreter.setup(event.list, event.id) if event
    event
  end

  def bsmp_autorun_setup_starting
    @events.each_value { |event| event.refresh; event.check_event_trigger_auto }
    setup_starting_map_event
  end

  def update_interpreter
    loop do
      @interpreter.update
      return if @interpreter.running?
      @interpreter.clear if @interpreter.event_id > 0
      return unless setup_starting_event
    end
  end
end

class Game_Event
  def check_event_trigger_auto; start if @trigger == 3; end
end
load File.expand_path('../mod_loader/bsmp/world/world_events.rb', __dir__)

class SelectionEvent < Game_Event
  attr_reader :starting
  def initialize(id, pages, &selector)
    @id, @event, @selector = id, StoryEventData.new(pages), selector
    @bsmp_world_owned = true
    refresh
  end

  def refresh
    page = @event.pages[@selector.call]
    clear_starting_flag if page != @page
    @page, @trigger = page, page.trigger
  end

  def trigger_in?(triggers); triggers.include?(@trigger); end
  def list; @page.list; end
end

class Game_Interpreter
  attr_reader :event_id

  # Observe party membership and the game's ordinary weapon grant; rendering,
  # actor initialization/equipment and arbitrary Script commands stay stubbed.
  def command_129
    members = ($story_peer[:actors] ||= [1])
    @params[1] == 0 ? (members << @params[0] unless members.include?(@params[0])) : members.delete(@params[0])
  end

  def bsmp_orig_command_127
    amount = operate_value(@params[1], @params[2], @params[3])
    ($story_peer[:weapons] ||= Hash.new(0))[@params[0]] += amount
  end
end

class AutorunGatesTest < StoryWorldTest
  GP = BSMP::GateProfiles
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_map002.json', __dir__)))

  def setup
    super
    GP.build_index
    @offsets = Hash.new(0)
    FIXTURE.each do |key, rows|
      $data_common_events[key[2..-1].to_i] = StoryCommon.new(commands(rows)) if key.start_with?('ce')
    end
  end

  def teardown; GP.build_index; end

  def select(p)
    super
    BSMP::Runtime.server.define_singleton_method(:send_control) do |peer, type, data|
      packet = BasicNetworkPacket.new(type, 1, data)
      packet.instance_variable_set(:@recipient, peer)
      $story_peer[:packets] << packet
    end
  end

  def tick(p)
    select(p)
    p[:map].update_interpreter
    p[:player].perform_transfer if p[:player].transfer?
  end

  def install(p, root_rows = FIXTURE['2/1/2'])
    select(p)
    p[:map].map_id = 2
    p[:map].events = {}
    BSMP::WorldSync.apply_fact do
      p[:variables][17] = 10
      p[:self_switches][[2, 1, 'A']] = true
    end
    (1..11).each do |id|
      rows = FIXTURE.keys.select { |key| key.start_with?("2/#{id}/") }.sort.map { |key| FIXTURE[key] }
      pages = rows.each_with_index.map do |list, index|
        list = root_rows if id == 1 && index == 2
        StoryPage.new(id == 1 && index != 1 ? 3 : 0, commands(list))
      end
      selector = id == 1 ? proc { $game_variables[14] >= 1 ? 2 : 1 } : proc { pages.size - 1 }
      p[:map].events[id] = SelectionEvent.new(id, pages, &selector)
    end
  end

  def choose_character(p, id)
    select(p)
    refute p[:map].interpreter.running?
    p[:map].events[id].start
    100.times do
      tick(p)
      break if p[:message].choice?
    end
    assert p[:message].choice?
    p[:message].choice_proc.call(0)
    p[:message].clear
    100.times do
      tick(p)
      return if p[:map].interpreter.event_id == 1
    end
    flunk 'selection did not enter the autorun gate'
  end

  def request_for(p)
    select(p)
    G.instance_variable_get(:@local).values.first
  end

  def drain(answer = 1)
    1200.times do
      flush
      @peers.each do |p|
        tick(p)
        ballot = p[:message].bsmp_story_vote
        next unless ballot
        V.submit(ballot, answer) unless ballot.votes.key?(p[:id])
        complete_vote_display(p) unless ballot.result.nil?
      end
      flush
      return unless @peers.any? { |p| p[:map].interpreter.running? }
    end
    flunk 'autorun gate did not finish'
  end

  def test_map002_waits_for_each_personal_choice_and_grants_only_their_kit
    [1, 2].product([1, 2], [:whitelist, :blacklist]).each do |owner_id, first_id, mode|
      setup
      BSMP.settings.world_sync_mode = mode
      host, guest = peer(1, owner_id == 1), peer(2, owner_id == 2)
      @peers.each { |p| install(p) }
      first, last = @peers.partition { |p| p[:id] == first_id }.map(&:first)
      choose_character(first, 4) # Witcher: weapon 349 and five pairs of items.
      flush
      first_messages = first[:messages].dup
      pending = request_for(first)
      assert_equal :waiting, pending[:status]
      assert_equal [4], first[:actors]
      assert_equal 4, first[:variables][14]
      assert_equal 1, first[:weapons][349]
      [19, 21, 6, 68, 67].each { |id| assert_equal 2, first[:party].items[id] }
      assert_equal 0, last[:variables][14]
      assert_empty last[:party].items
      Input.stub(:trigger?, true) do
        5.times { tick(first); tick(last); flush }
      end
      assert first[:map].interpreter.running?
      assert_equal :waiting, pending[:status]
      assert_equal first_messages, first[:messages]
      assert_empty first[:transfers]
      refute last[:map].interpreter.running?
      assert_empty last[:messages]

      choose_character(last, 3) # Occultist: four dark resins, a different actor.
      last_messages = last[:messages].size
      drain
      assert_equal [3], last[:actors]
      assert_equal 3, last[:variables][14]
      assert_equal 4, last[:party].items[8]
      assert_equal 0, first[:party].items[8]
      assert_equal 0, last[:party].items[19]
      assert_equal first[:messages][first_messages.size..-1], last[:messages].drop(last_messages)
      assert_equal [[62, 10, 10, 8], [63, 9, 6, 8]], first[:transfers]
      assert_equal first[:transfers], last[:transfers]
      assert pending[:window].nil?
      @peers.each do |p|
        select(p)
        refute p[:map].interpreter.running?
        assert_empty S.instance_variable_get(:@runs)
        assert_empty G.instance_variable_get(:@local)
        forbidden = [P::AUTORUN_START, P::LOOT_GAIN, P::LOOT_CLAIM]
        assert_empty p[:packets].select { |packet| forbidden.include?(packet.type) }
      end
    end
  end

  def test_non_cancelable_gate_rejects_cancel_packets_but_allows_abandonment
    host, guest = peer(1, true), peer(2, false)
    @peers.each { |p| install(p) }
    choose_character(guest, 3)
    flush
    pending = request_for(guest)
    window = pending[:window]
    G.cancel(pending)
    assert_equal :waiting, pending[:status]
    select(host)
    G.receive_request(BasicNetworkPacket.new(P::GATE_SESSION, 2,
      G.encode(pending[:token], pending[:key], 'cancel', [])))
    flush
    assert_equal :waiting, pending[:status]
    select(host)
    assert_equal 1, G.instance_variable_get(:@rounds)[pending[:key]][:requests].size
    select(guest)
    guest[:map].setup(66)
    flush
    assert_equal :cancelled, pending[:status]
    assert window.disposed?
    select(host)
    assert_empty G.instance_variable_get(:@rounds)
  end

  def test_both_players_can_pick_the_same_class_and_skip_the_intro
    host, guest = peer(1, true), peer(2, false)
    @peers.each { |p| install(p) }
    choose_character(guest, 3)
    flush
    choose_character(host, 3)
    drain(0)
    @peers.each do |p|
      assert_equal [3], p[:actors]
      assert_equal 4, p[:party].items[8]
      assert_equal [[62, 10, 10, 8], [66, 6, 10, 2]], p[:transfers]
    end
    assert_equal host[:messages], guest[:messages]
  end

  def test_offline_selection_runs_the_original_autorun_without_network_waiting
    p = peer(1, true)
    install(p)
    p[:network] = false
    choose_character(p, 10)
    1200.times do
      tick(p)
      if p[:message].choice?
        p[:message].choice_proc.call(1)
        p[:message].clear
      end
      break unless p[:map].interpreter.running?
    end
    assert_equal [11], p[:actors]
    assert_equal 5, p[:party].items[99]
    assert_equal [[62, 10, 10, 8], [63, 9, 6, 8]], p[:transfers]
    refute p[:map].interpreter.running?
    assert_empty p[:packets]
    assert_empty G.instance_variable_get(:@local)
  end

  def test_disconnect_and_departure_do_not_leave_a_permanent_wait
    [false, true].each do |disconnect|
      setup
      host, guest = peer(1, true), peer(2, false)
      @peers.each { |p| install(p) }
      choose_character(host, 3)
      pending = request_for(host)
      window = pending[:window]
      if disconnect
        host[:network] = false
        G.reset
        BSMP::Session.flush_deferred
        tick(host)
        assert_equal :cancelled, pending[:status]
        assert_empty G.instance_variable_get(:@local)
      else
        @peers.delete(guest)
        select(host)
        G.peer_left(2)
        drain
        assert_equal :start, pending[:status]
        assert_equal 63, host[:map].map_id
      end
      assert window.disposed?
    end
  end

  def test_mismatching_gated_autorun_uses_the_blocking_admission_pause
    host, guest = peer(1, true), peer(2, false)
    install(host)
    install(guest, [[108, 0, ['different build']]] + FIXTURE['2/1/2'])
    @peers.each { |p| choose_character(p, 3) }
    drain
    @peers.each do |p|
      select(p)
      assert BSMP::StoryAdmission.blocked?
      assert_equal [2, 1, 2], BSMP::StoryAdmission.notice[:target]
      assert_nil p[:map].interpreter.instance_variable_get(:@list)
      assert_empty p[:transfers]
      count = p[:messages].size
      5.times { tick(p) }
      assert_equal count, p[:messages].size
      refute p[:map].setup_starting_event
    end
  end

  def test_active_sequence_follows_a_gated_page_without_local_readiness_or_new_gathering
    host, guest = peer(1, true), peer(2, false)
    @peers.each { |p| install(p) }
    select(host)
    BSMP::WorldSync.apply_fact { host[:variables][14] = 4 }
    rows = [[201, 0, [0, 2, 10, 10, 2, 2]], [0, 0, []]]
    @peers.each do |p|
      select(p)
      p[:maps] = {2 => p[:map].events}
      page = StoryPage.new(3, commands(rows))
      p[:map].map_id, p[:map].events = 92, {1 => SelectionEvent.new(1, [page]) { 0 }}
    end
    drain
    assert_equal 0, guest[:variables][14] # This is an existing shared sequence.
    assert_equal host[:messages], guest[:messages]
    assert_equal host[:transfers], guest[:transfers]
    assert_equal [2, 62, 63], host[:transfers].map(&:first)
    assert_empty @peers.flat_map { |p| p[:packets] }.select { |packet| packet.type == P::GATE_SESSION }
  end

  def test_personal_map_loot_inherits_into_common_events_and_does_not_leak_to_next_event
    p = peer(1, true)
    install(p)
    $data_common_events[999] = StoryCommon.new(commands([[126, 0, [99, 0, 0, 5]], [0, 0, []]]))
    interpreter = p[:map].interpreter
    interpreter.setup(commands([[117, 0, [999]], [0, 0, []]]), 10)
    finish(p)
    assert_equal 5, p[:party].items[99]
    assert_empty p[:packets]
    interpreter.setup(commands([[126, 0, [99, 0, 0, 1]], [0, 0, []]]), 12)
    finish(p)
    assert_equal 6, p[:party].items[99]
    assert_equal [P::LOOT_GAIN], p[:packets].map(&:type)
  end
end
