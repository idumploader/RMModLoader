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
class GateStoryEvent < Game_Event
  attr_reader :id, :starting
  def initialize(id, pages, &selector)
    @id, @event, @selector = id, StoryEventData.new(pages), selector || proc { 0 }
    refresh
  end
  def refresh; @page = @event.pages[@selector.call]; end
  def trigger_in?(triggers); @page && triggers.include?(@page.trigger); end
  def list; @page.list; end
end
class StoryGateServer
  def server_user_id; 1; end
  def send_control(peer, type, data)
    packet = BasicNetworkPacket.new(type, 1, data)
    packet.instance_variable_set(:@recipient, peer)
    $story_peer[:packets] << packet
  end
end

class StoryGatesTest < StoryWorldTest
  GP = BSMP::GateProfiles
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_gates.json', __dir__)))

  def setup
    super
    GP.build_index
    @offsets = Hash.new(0)
    FIXTURE.each { |key, rows| $data_common_events[key[2..-1].to_i] = StoryCommon.new(commands(rows)) if key.start_with?('ce') }
  end

  def teardown; GP.build_index; end

  def select(p)
    super
    BSMP::Runtime.server = StoryGateServer.new
  end

  def install(p, map, id, list, page = 0, trigger = 0)
    select(p)
    pages = Array.new(page) { StoryPage.new(0, []) } + [StoryPage.new(trigger, list)]
    event = GateStoryEvent.new(id, pages) { page }
    p[:map].map_id, p[:map].events = map, {id => event}
    p[:list], p[:event] = list, id
    event
  end

  def enter(p)
    select(p)
    p[:map].interpreter.setup(p[:list], p[:event])
    tick(p)
  end

  def advance(p, choice = 0)
    tick(p)
    ballot = p[:message].bsmp_story_vote
    return unless ballot
    V.submit(ballot, choice) unless ballot.votes.key?(p[:id])
    complete_vote_display(p) unless ballot.result.nil?
  end

  def drain(choice = 0)
    1600.times do
      flush
      @peers.each { |p| advance(p, choice) }
      flush
      return unless @peers.any? { |p| p[:map].interpreter.running? }
    end
    flunk "gate did not finish: #{@peers.map { |p| [p[:id], p[:messages].last, p[:map].interpreter.instance_variable_get(:@index)] }.inspect}"
  end

  def test_different_touch_entries_launch_one_battle_and_follow_same_map_autorun
    [1, 2].each do |author_id|
      [0, 1].each do |choice|
        setup
        host, guest = peer(1, true, 0), peer(2, false, 0)
        [host, guest].zip([99, 123]).each do |p, id|
          event = install(p, 80, id, commands(FIXTURE["80/#{id}/0"]), 0, 1)
          pages = (0..2).map { |n| StoryPage.new(n == 2 ? 0 : 3, commands(FIXTURE["80/102/#{n}"])) }
          sequel = GateStoryEvent.new(102, pages) do
            $game_variables[77] >= 10 ? 2 : ($game_switches[73] ? 0 : ($game_variables[77] >= 1 ? 1 : 2))
          end
          sibling_id = id == 99 ? 123 : 99
          sibling = GateStoryEvent.new(sibling_id, [StoryPage.new(1, commands(FIXTURE["80/#{sibling_id}/0"]))])
          p[:maps] = {80 => {id => event, sibling_id => sibling, 102 => sequel}}
          p[:map].events = p[:maps][80]
        end
        author, other = @peers.partition { |p| p[:id] == author_id }.map(&:first)
        enter(author)
        flush
        assert_empty author[:messages]
        enter(other)
        drain(choice)
        assert_equal(choice == 0 ? 1 : 0, @peers.map { |p| p[:battles] }.inject(:+))
        assert_equal host[:messages], guest[:messages]
        assert_equal host[:transfers], guest[:transfers]
        assert_operator host[:transfers].size, :>, 0
        @peers.each do |p|
          select(p)
          assert_equal 10, p[:variables][77]
          assert_empty S.instance_variable_get(:@runs)
        end
        refute @peers.flat_map { |p| p[:packets] }.any? { |packet| packet.type == P::AUTORUN_START }
      end
    end
  end

  def choose_local(p, index)
    select(p)
    assert p[:message].choice?
    p[:message].choice_proc.call(index)
    p[:message].clear
    tick(p)
  end

  def test_map92_distortion_finishes_for_both_reading_speeds_and_authors
    fixture = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_map092.json', __dir__)))
    [1, 2].product([1, 2], [:blacklist, :whitelist]).each do |author_id, fast_id, mode|
      setup
      BSMP.settings.world_sync_mode = mode
      host, guest = peer(1, true), peer(2, false)
      @peers.each do |p|
        install(p, 92, 86, commands(fixture['92/86/0']), 0, 1)
        pages = [StoryPage.new(1, p[:list]), StoryPage.new(0, commands(fixture['92/86/1']))]
        p[:map].events[86] = GateStoryEvent.new(86, pages) { $game_switches[56] ? 1 : 0 }
      end
      author, viewer = @peers.partition { |p| p[:id] == author_id }.map(&:first)
      enter(author)
      flush
      enter(viewer)
      fast, slow = @peers.partition { |p| p[:id] == fast_id }.map(&:first)
      1600.times do |frame|
        flush
        tick(fast)
        tick(slow) if frame % 5 == 0
        flush
        break unless @peers.any? { |p| p[:map].interpreter.running? }
      end
      assert_equal host[:messages], guest[:messages]
      @peers.each do |p|
        select(p)
        assert p[:switches][56], "peer #{p[:id]} must reach Rose's death"
        assert_equal 6, p[:variables][66]
        refute p[:map].interpreter.running?, "peer #{p[:id]} must leave the scene"
        assert_empty S.instance_variable_get(:@runs)
        assert_nil Q.waiting
      end
    end
  end

  def test_map92_different_comments_reject_touch_before_any_scene_command
    fixture = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_map092.json', __dir__)))
    original = fixture['92/86/0']
    # These three name-window comments distinguish the two reported map files.
    [79, 84, 91].each { |index| assert_equal 108, original[index][0] }
    older = original.each_with_index.reject { |row, index| [79, 84, 91].include?(index) }.map(&:first)
    host, guest = peer(1, true), peer(2, false)
    install(host, 92, 86, commands(original), 0, 1)
    install(guest, 92, 86, commands(older), 0, 1)
    enter(host)
    flush
    enter(guest)
    drain
    @peers.each do |p|
      select(p)
      assert_empty p[:messages]
      assert_empty p[:routes]
      assert_equal 0, p[:variables][66]
      refute p[:switches][56]
      refute p[:map].interpreter.running?
      assert_nil p[:map].interpreter.instance_variable_get(:@list)
      refute BSMP::StoryAdmission.blocked?
      assert p[:player].movable?
      refute R.completed?('92:rose_distortion')
      assert_equal [92, 86, 0], BSMP::StoryAdmission.notice[:target]
      event = p[:map].events[86]
      event.start
      refute event.starting
      previous_x = p[:player].x
      p[:player].define_singleton_method(:x) { 23 }
      assert_nil BSMP::StoryAdmission.notice
      p[:player].define_singleton_method(:x) { previous_x }
      assert_nil BSMP::StoryAdmission.notice, 'returning to the same tile must allow retry'
      event.start
      assert event.starting
    end
  end

  def test_covenant_costs_only_initiator_and_insufficient_payer_rejects_for_everyone
    [1, 2].each do |author_id|
      [true, false].each do |enough|
        setup
        host, guest = peer(1, true), peer(2, false)
        @peers.each do |p|
          install(p, 108, 1, commands(FIXTURE['108/1/3']), 3)
          p[:switches][501] = true
          p[:party].gold = p[:id] == author_id ? (enough ? 7000 : 100) : (enough ? 10 : 20000)
          p[:answers] = [0, 0]
        end
        author, other = @peers.partition { |p| p[:id] == author_id }.map(&:first)
        [author, other].each do |p|
          enter(p)
          # The opening warning gate also needs the host's predicate reply
          # before a guest can reach the ordinary covenant menu.
          60.times { flush; tick(p) unless p[:message].choice? }
          # ChoiceEX hides Dorothy's earlier menu; covenant retains its original
          # page address menu=1, branch=1 despite the visible display position.
          index = p[:message].choices.index { |text| text.include?('Ковенант') }
          refute_nil index
          choose_local(p, index)
          flush
        end
        drain
        assert_equal(enough ? 2000 : 100, author[:party].gold)
        assert_equal(enough ? 10 : 20000, other[:party].gold)
        assert_equal(enough ? 1 : 0, host[:variables][102])
        assert_equal host[:variables][102], guest[:variables][102]
        if enough
          assert_equal 1, host[:messages].count { |m| m.include?('Ковенант укрепился') }
          assert_equal 1, guest[:messages].count { |m| m.include?('Ковенант укрепился') }
        else
          assert host[:messages].any? { |m| m.include?('Недостаточно душ') }
          assert guest[:messages].any? { |m| m.include?('Недостаточно душ') }
        end
      end
    end
  end

  def escape_peer(id, event_id, retry_boss = false)
    p = peer(id, id == 1, 0)
    install(p, 322, event_id, commands(FIXTURE["322/#{event_id}/0"]), 0, 1)
    ([8, 9, 121] - [event_id]).each do |sibling_id|
      p[:map].events[sibling_id] = GateStoryEvent.new(sibling_id,
        [StoryPage.new(1, commands(FIXTURE["322/#{sibling_id}/0"]))])
    end
    pages = (0..2).map { |n| StoryPage.new(n == 2 ? 0 : 3, commands(FIXTURE["323/12/#{n}"])) }
    sequel = GateStoryEvent.new(12, pages) { $game_switches[339] ? 2 : ($game_switches[340] ? 1 : 0) }
    p[:switches][340] = retry_boss
    p[:maps] = {322 => p[:map].events, 323 => {12 => sequel}}
    p
  end

  def test_map322_escape_follows_boss_autorun_then_bypasses_gate_after_victory
    [:blacklist, :whitelist].each do |mode|
      [false, true].each do |retry_boss|
        setup
        BSMP.settings.world_sync_mode = mode
        host, guest = escape_peer(1, 8, retry_boss), escape_peer(2, retry_boss ? 121 : 9, retry_boss)
        enter(guest)
        flush
        assert_empty guest[:transfers]
        enter(host)
        drain
        assert_equal 1, host[:battles] + guest[:battles]
        assert_equal host[:messages], guest[:messages]
        @peers.each do |p|
          select(p)
          assert p[:switches][339]
          assert_equal 323, p[:map].map_id
          p[:map].setup(322)
        end
        # Only one player uses the exit now: no second gathering or boss.
        enter(guest)
        100.times { flush; tick(guest) }
        refute guest[:map].interpreter.running?
        assert_equal 323, guest[:map].map_id
        assert_equal 1, host[:battles] + guest[:battles]
      end
    end
  end

  def local_request(p, key = '80:klein_intro', event = 99)
    select(p)
    G.request(GP.find(key), :map => key.to_i, :event => event, :page => 0)
  end

  def test_predicate_is_host_only_and_frozen_until_gathering_is_cancelled
    calls = []
    enabled = true
    GP.build_index(80 => {:test => {:events => [99, 123], :predicate => proc { |context|
      calls << [$story_peer[:id], context]; enabled
    }}})
    host, guest = peer(1, true), peer(2, false)
    first = local_request(guest, '80:test')
    flush
    enabled = false
    last = local_request(host, '80:test', 123)
    flush
    assert_equal [:start, :start], [first[:status], last[:status]]
    assert_equal 2, last[:run][:author]
    assert_equal [1], calls.map(&:first)
    assert_equal 99, calls.first[1][:event]
    select(guest); G.finish(first[:run])
    select(host); G.finish(last[:run])
    retry_request = local_request(guest, '80:test')
    flush; flush
    assert_equal :bypass, retry_request[:status]
    assert_equal 2, calls.size
  end

  def test_cancel_start_race_uses_one_committed_grant_and_replays_do_not_restart
    host, guest = peer(1, true), peer(2, false)
    pending = local_request(guest)
    flush
    select(guest); G.cancel(pending)
    accepted = local_request(host)
    flush; flush
    assert_equal :start, pending[:status]
    assert_equal accepted[:run][:token], pending[:run][:token]
    assert_equal [1, 2], pending[:run][:participants].sort
    before = host[:packets].size
    select(host)
    G.receive_request(guest[:packets].first)
    assert_equal before + 1, host[:packets].size
    assert_equal accepted[:run][:token], G.decode(host[:packets].last)[0]
    forged = BasicNetworkPacket.new(P::GATE_SESSION, 999, host[:packets].last.data)
    select(guest)
    G.receive_reply(forged)
    assert_equal :start, pending[:status]
  end

  def test_cancel_before_completion_removes_only_that_player_and_can_retry
    host, guest = peer(1, true), peer(2, false)
    pending = local_request(guest)
    flush
    select(guest); G.cancel(pending)
    flush; flush
    assert_equal :cancelled, pending[:status]
    host_request = local_request(host)
    assert_equal :waiting, host_request[:status]
    retry_request = local_request(guest)
    flush; flush
    assert_equal [:start, :start], [host_request[:status], retry_request[:status]]
    assert_equal 1, retry_request[:run][:author]
  end

  def test_host_can_arrive_late_and_departure_recounts_other_members
    host, guest, third = peer(1, true), peer(2, false), peer(3, false)
    pending = local_request(guest)
    flush
    select(host)
    host[:map].setup(80)
    host_request = local_request(host)
    assert_equal :waiting, host_request[:status]
    @peers.delete(third)
    select(host); G.peer_left(3)
    flush; flush
    assert_equal [:start, :start], [pending[:status], host_request[:status]]
    assert_equal [1, 2], pending[:run][:participants].sort
  end

  def test_map_replacement_cancels_grant_for_everyone_even_if_start_won_race
    host, guest = peer(1, true), peer(2, false)
    pending = local_request(guest)
    flush
    started = local_request(host)
    # Host already granted; guest has not received the grant and abandons its Fiber.
    select(guest); guest[:map].setup(66)
    flush; flush
    assert_equal :cancelled, pending[:status]
    assert started[:run][:cancelled]
  end

  def test_plain_gate_retains_independent_payoff_and_offline_skips_gathering
    GP.build_index(80 => {:plain => {:events => [99], :story => false}})
    host, guest = peer(1, true), peer(2, false)
    @peers.each { |p| install(p, 80, 99, commands([[122, 0, [102, 102, 1, 0, 1]], [0, 0, []]])) }
    enter(host); enter(guest); drain
    assert_empty @peers.flat_map { |p| p[:packets] }.select { |packet| packet.type == P::STORY_SEQUENCE }
    select(host)
    host[:network] = false
    before = host[:packets].size
    enter(host); finish(host)
    assert_equal before, host[:packets].size
  end

  def test_codec_fixed_bytes_and_rejection_of_truncated_or_invalid_grants
    # Typed envelope: ["0-1", "80:klein_intro", "cancel", []].
    bytes = [2, 4, 1, 3].pack('C*') + '0-1' + [1, 14].pack('C*') + '80:klein_intro' +
      [1, 6].pack('C*') + 'cancel' + [2, 0].pack('C*')
    assert_equal bytes, G.encode('0-1', '80:klein_intro', 'cancel', [])
    assert_equal ['0-1', '80:klein_intro', 'cancel', []], G.decode(BasicNetworkPacket.new(P::GATE_SESSION, 1, bytes))
    (0...bytes.bytesize).each do |length|
      assert_nil G.decode(BasicNetworkPacket.new(P::GATE_SESSION, 1, bytes[0, length]))
    end
    [[0, 99, 0, [[1, '0-1']]], [1, 99, -1, [[1, '0-1']]],
     [1, 99, 0, [[1, '0-1'], [1, '0-2']]], [2, 99, 0, [[1, '0-1']]]].each do |payload|
      assert_nil G.decode(BasicNetworkPacket.new(P::GATE_SESSION, 1, G.encode('0-2', '80:klein_intro', 'start', payload)))
    end
  end

  def test_choice_cancel_reopens_original_menu_without_running_prefix_or_payoff_twice
    GP.build_index(80 => {:choice => {:events => [99], :choice => {:menu => 0, :branch => 1}}})
    host, guest = peer(1, true), peer(2, false)
    list = commands([[101, 0, []], [401, 0, ['prefix']], [102, 0, [['Leave', 'Enter'], 0]],
      [402, 0, [0, 'Leave']], [0, 1, []], [402, 0, [1, 'Enter']],
      [122, 1, [102, 102, 1, 0, 1]], [404, 0, []], [0, 0, []]])
    install(host, 80, 99, list)
    enter(host)
    choose_local(host, 1)
    tick(host)
    select(host)
    request = G.instance_variable_get(:@local).values.first
    refute_nil request
    G.cancel(request)
    4.times { tick(host) }
    assert_equal ['prefix'], host[:messages]
    assert_equal 0, host[:variables][102]
    assert_equal ['Leave', 'Enter'], host[:message].choices
    choose_local(host, 0)
    finish(host)
    assert_equal 0, host[:variables][102]
  end

  def test_choice_mismatch_stops_parent_without_running_branch_or_following_commands
    GP.build_index(80 => {:choice => {:events => [99], :choice => {:menu => 0, :branch => 0}}})
    host, guest = peer(1, true), peer(2, false)
    rows = [[101, 0, []], [401, 0, ['prefix']], [102, 0, [['Enter'], 0]],
      [402, 0, [0, 'Enter']], [122, 1, [102, 102, 1, 0, 1]], [404, 0, []],
      [101, 0, []], [401, 0, ['after']], [0, 0, []]]
    @peers.each do |p|
      list = commands(rows)
      list.insert(4, StoryCommand.new(108, 1, ['extra comment'])) if p == guest
      install(p, 80, 99, list)
      enter(p)
      choose_local(p, 0)
    end
    drain
    @peers.each do |p|
      select(p)
      assert_equal ['prefix'], p[:messages]
      assert_equal 0, p[:variables][102]
      refute p[:map].interpreter.running?
      assert_nil p[:map].interpreter.instance_variable_get(:@list)
      assert BSMP::StoryAdmission.notice
      refute BSMP::StoryAdmission.blocked?
    end
  end

  def test_missing_canonical_page_cancels_other_participants_instead_of_leaving_them_waiting
    host, guest = peer(1, true), peer(2, false)
    install(host, 80, 99, commands([[230, 0, [1]], [0, 0, []]]), 0, 1)
    install(guest, 80, 123, commands([[230, 0, [1]], [0, 0, []]]), 0, 1)
    enter(host); enter(guest); drain
    @peers.each { |p| select(p); assert_empty S.instance_variable_get(:@runs) }
  end

  def test_exit_from_gated_branch_stops_parent_but_common_event_exit_does_not
    [false, true].each do |nested|
      setup
      GP.build_index(80 => {:exit => {:events => [99], :choice => {:menu => 0, :branch => 0}}})
      host, guest = peer(1, true), peer(2, false)
      $data_common_events[999] = StoryCommon.new(commands([[115, 0, []], [0, 0, []]]))
      rows = [[102, 0, [['Enter'], 0]], [402, 0, [0, 'Enter']],
        nested ? [117, 1, [999]] : [115, 1, []], [0, 1, []], [404, 0, []],
        [101, 0, []], [401, 0, ['after']], [0, 0, []]]
      @peers.each do |p|
        install(p, 80, 99, commands(rows)); enter(p); choose_local(p, 0)
      end
      drain
      @peers.each { |p| assert_equal(nested ? ['after'] : [], p[:messages]) }
    end
  end

  def test_aborted_grant_before_waiter_resumes_does_not_leave_an_attached_run
    host, guest = peer(1, true), peer(2, false)
    pending = local_request(guest)
    flush
    started = local_request(host)
    flush
    select(guest); G.abort(pending[:run])
    flush; flush
    select(host)
    assert_equal :cancelled, G.await(started)[:status]
    assert_empty S.instance_variable_get(:@runs)
    assert_empty G.instance_variable_get(:@local)
    select(guest)
    assert_equal :cancelled, G.await(pending)[:status]
    assert_empty S.instance_variable_get(:@runs)
  end

  def test_abort_while_finishing_touch_step_never_falls_back_to_local_body
    host, guest = peer(1, true), peer(2, false)
    @peers.each do |p|
      install(p, 80, 99, commands([[301, 0, [0, 502, false, false]], [0, 0, []]]), 0, 1)
      p[:map].interpreter.define_singleton_method(:bsmp_finish_profile_step) { Fiber.yield }
    end
    enter(host); enter(guest); flush; flush
    tick(host); tick(guest)
    select(guest)
    G.abort(G.instance_variable_get(:@local).values.first[:run])
    drain
    assert_equal 0, host[:battles] + guest[:battles]
    @peers.each do |p|
      select(p)
      assert_empty S.instance_variable_get(:@runs)
      assert_empty G.instance_variable_get(:@local)
      refute R.completed?('80:klein_intro')
    end
  end
end
