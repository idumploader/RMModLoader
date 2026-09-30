require_relative 'support/bsmp_story_world'

class StoryContinuationEvent < Game_Event
  def initialize(map, id, lists)
    @map, @id = map, id
    @event = StoryEventData.new(lists.map { |list| StoryPage.new(3, list) })
    @event.pages << StoryPage.new(0, []) if map == 108
  end

  def refresh
    index = if @map == 169
      0
    elsif $game_switches[50]
      3
    elsif $game_switches[48] && $game_switches[49]
      2
    elsif $game_self_switches[[108, 1, 'A']]
      1
    else
      0
    end
    @page = @event.pages[index]
  end
end

class StoryAutoEvent < Game_Event
  def initialize(pages, &selector)
    @event = StoryEventData.new(pages)
    @selector = selector || proc { 0 }
  end

  def refresh
    @page = @erased ? nil : @event.pages[@selector.call]
  end
end

class StorySequenceTest < StoryWorldTest
  PAGES = JSON.parse(File.read(File.expand_path('fixtures/bsmp_story_continuations.json', __dir__)))

  def setup
    super
    @offsets = Hash.new(0)
  end

  def sequence_peer(id, owner)
    p = peer(id, owner)
    p[:maps] = {
      169 => {5 => StoryContinuationEvent.new(169, 5, [commands(PAGES['169/5/0'])])},
      108 => {1 => StoryContinuationEvent.new(108, 1, (0..2).map { |i| commands(PAGES["108/1/#{i}"]) })}
    }
    p[:answers], p[:ballots] = [0, 0, 1, 0], []
    p
  end

  def flush
    @peers.each do |from|
      @peers.each do |to|
        next if from == to
        key = [from[:id], to[:id]]
        messages = from[:packets][@offsets[key]..-1]
        @offsets[key] = from[:packets].size
        deliver(from, to, messages)
      end
    end
  end

  def advance(p)
    tick(p)
    ballot = p[:message].bsmp_story_vote
    return unless ballot
    unless p[:ballots].include?(ballot)
      p[:ballots] << ballot
      assert_equal [1, 2], ballot.members.sort
      assert V.submit(ballot, p[:answers].shift)
    end
    complete_vote_display(p) unless ballot.result.nil?
  end

  def finished_intro?(p, run)
    table = BSMP::WorldPolicy.shared_switch?(50) ? run[:story][:switches] : p[:switches]
    table[50]
  end

  def test_real_chain_keeps_group_when_either_peer_arrives_first_and_waits_at_end
    # The full intro must work without profiling every downstream page.
    profiles = BSMP::Config::STORY_INTERPRETER_PAGES.dup
    BSMP::Config::STORY_INTERPRETER_PAGES.replace([[93, 48, 1]])
    [1, 2].product([1, 2], [:blacklist, :whitelist]).each do |author_id, fast_id, mode|
      setup
      BSMP.settings.world_sync_mode = mode
      author = sequence_peer(author_id, true)
      viewer = sequence_peer(author_id == 1 ? 2 : 1, false)
      fast, slow = [author, viewer].sort_by { |p| p[:id] == fast_id ? 0 : 1 }
      start(author)
      flush
      waited = false
      2500.times do |frame|
        advance(fast)
        advance(slow) if frame % 5 == 0
        flush
        fast_run = fast[:map].interpreter.instance_variable_get(:@bsmp_autorun_context)
        slow_run = slow[:map].interpreter.instance_variable_get(:@bsmp_autorun_context)
        if fast_run && slow_run && finished_intro?(fast, fast_run) &&
            !finished_intro?(slow, slow_run) && !waited
          # The final text is dismissed, but the slower player is still reading.
          30.times { tick(fast); flush }
          assert fast[:map].interpreter.running?, 'movement must remain locked at the final barrier'
          waited = true
        end
        break if [author, viewer].all? { |p| !p[:map].interpreter.running? }
      end
      assert waited
      [author, viewer].each do |p|
        assert_equal [169, 170, 108], p[:transfers].map(&:first)
        assert_equal 108, p[:variables][3]
        assert_equal 1, p[:party].items[159]
        assert_equal 1, p[:party].items[1]
        assert_equal 4, p[:ballots].size
        assert p[:switches][48]
        assert p[:switches][49]
        assert p[:switches][50]
        refute p[:map].interpreter.running?
      end
      assert_equal 1, author[:packets].count { |p| p.type == P::AUTORUN_START }
      assert_equal 0, viewer[:packets].count { |p| p.type == P::AUTORUN_START }
      assert_equal 1, author[:battles]
      assert_equal 0, viewer[:battles]
    end
  ensure
    BSMP::Config::STORY_INTERPRETER_PAGES.replace(profiles)
  end

  def auto_page(trigger = 3, rows = [[230, 0, [1]], [0, 0, []]])
    StoryPage.new(trigger, commands(rows))
  end

  def test_arrival_uses_engine_event_order_and_ignores_inactive_empty_and_non_autoruns
    p = peer(1, true)
    erased = StoryAutoEvent.new([auto_page])
    erased.erase
    p[:maps] = {169 => {
      1 => StoryAutoEvent.new([auto_page(4)]),
      3 => StoryAutoEvent.new([auto_page(0)]),
      4 => erased,
      5 => StoryAutoEvent.new([auto_page(3, [[0, 0, []]])]),
      6 => StoryAutoEvent.new([auto_page]) { 1 },
      9 => StoryAutoEvent.new([auto_page]),
      2 => StoryAutoEvent.new([auto_page])
    }}
    $game_map.setup(169)
    refute S.profile?(169, 9, 0)
    assert_equal [169, 9, 0], Q.next_page([93, 48, 1], true)
  end

  def test_same_event_repeats_and_ends_without_capturing_another_event_until_transfer
    peer(1, true)
    page = 1
    $game_map.events = {
      9 => StoryAutoEvent.new([auto_page]),
      48 => StoryAutoEvent.new([auto_page, auto_page(3, [[230, 0, [2]], [0, 0, []]]), auto_page(0)]) { page }
    }
    assert_equal [93, 48, 1], Q.next_page([93, 48, 0], false)
    assert_equal [93, 48, 1], Q.next_page([93, 48, 1], false)
    page = 2
    assert_nil Q.next_page([93, 48, 1], false)
    assert_equal [93, 9, 0], Q.next_page([93, 48, 1], true)
  end

  def test_manual_override_and_explicit_end_take_precedence
    peer(1, true)
    $game_map.events = {9 => StoryAutoEvent.new([auto_page])}
    overrides = BSMP::Config::STORY_CONTINUATIONS
    previous = overrides.dup
    overrides[[93, 48, 1]] = [93, 9]
    assert_equal [93, 9, 0], Q.next_page([93, 48, 1], false)
    overrides[[93, 48, 1]] = nil
    assert_nil Q.next_page([93, 48, 1], true)
    overrides[[93, 48, 1]] = [169, 9]
    assert_raises(S::Cancelled) { Q.next_page([93, 48, 1], true) }
  ensure
    overrides.replace(previous)
  end

  def test_unprofiled_continuation_pins_author_page_despite_viewer_conditions
    root = commands([[201, 0, [0, 169, 22, 23, 2, 0]], [0, 0, []]])
    author, viewer = peer(1, true, 2, root), peer(2, false, 2, root)
    [author, viewer].each do |p|
      pages = [
        auto_page(3, [[126, 0, [7, 0, 0, 1]], [123, 0, ['A', 0]], [0, 0, []]]),
        auto_page(0, [[126, 0, [8, 0, 0, 1]], [0, 0, []]])
      ]
      p[:maps] = {169 => {9 => StoryAutoEvent.new(pages) {
        $game_self_switches[[169, 9, 'A']] ? 1 : 0
      }}}
    end
    select(viewer)
    BSMP::WorldSync.apply_fact { $game_self_switches[[169, 9, 'A']] = true }
    start(author)
    flush
    200.times do |frame|
      tick(author)
      tick(viewer) if frame % 5 == 0
      flush
      break if @peers.all? { |p| !p[:map].interpreter.running? }
    end
    [author, viewer].each do |p|
      assert_equal 1, p[:party].items[7]
      assert_equal 0, p[:party].items[8]
      refute p[:map].interpreter.running?
    end
    targets = author[:packets].select { |p| p.type == P::STORY_STEP }.
      map { |p| S.decode(p) }.select { |step| step[2] == 'continuation' }.map(&:last)
    assert_equal [[169, 9, 0], nil], targets
    assert_equal 1, author[:packets].count { |p| p.type == P::AUTORUN_START }
    assert_equal 0, viewer[:packets].count { |p| p.type == P::AUTORUN_START }
  end

  def test_same_map_transfer_and_returning_to_original_map_are_arrivals
    [[], [[201, 0, [0, 170, 1, 1, 2, 0]]]].each do |detour|
      setup
      root = commands(detour + [[201, 0, [0, 93, 1, 1, 2, 0]], [0, 0, []]])
      p = peer(1, true, 2, root)
      active = true
      pages = [auto_page(3, [[9000, 0, [proc { active = false }]], [0, 0, []]]), auto_page(0)]
      p[:maps] = {93 => {9 => StoryAutoEvent.new(pages) { active ? 0 : 1 }}}
      start(p)
      finish(p)
      refute active, 'a completed transfer must pick an arrival autorun even on the original map'
      assert_equal detour.size + 1, p[:transfers].size
    end
  end

  def test_continuation_validates_pinned_autorun_before_execution
    p = peer(1, true)
    p[:maps] = {169 => {9 => StoryAutoEvent.new([auto_page(0), auto_page(4)])}}
    $game_map.setup(169)
    [[169, 9, 0], [169, 9, 1], [169, 9, 2], [169, 10, 0], [170, 9, 0]].each do |target|
      assert_raises(S::Cancelled) { Q.run_page({}, target, 1) }
    end
  end

  def test_continuation_wire_accepts_unprofiled_autoruns_and_rejects_invalid_addresses
    bytes = ['0204010172010173010c636f6e74696e756174696f6e020300d20200120000'].pack('H*')
    assert_equal bytes, S.encode('r', 's', 'continuation', [169, 9, 0])
    assert_equal ['r', 's', 'continuation', [169, 9, 0]],
      S.decode(BasicNetworkPacket.new(P::STORY_STEP, 1, bytes))
    [[0, 9, 0], [169, 0, 0], [169, 9, -1], [169, 9], [169, '9', 0]].each do |target|
      packet = BasicNetworkPacket.new(P::STORY_STEP, 1, S.encode('r', 's', 'continuation', target))
      assert_nil S.decode(packet)
    end
  end

  def test_sequence_wire_bytes_reject_truncation_and_invalid_rosters
    bytes = ['020401017201000105726561647902010054'].pack('H*')
    assert_equal bytes, Q.encode('r', 'ready', [42])
    assert_equal ['r', '', 'ready', [42]], Q.decode(BasicNetworkPacket.new(P::STORY_SEQUENCE, 77, bytes))
    (0...bytes.bytesize).each { |n| assert_nil Q.decode(BasicNetworkPacket.new(P::STORY_SEQUENCE, 77, bytes[0, n])) }
    [[], [1, 1], [0], ['1']].each do |members|
      assert_nil Q.decode(BasicNetworkPacket.new(P::STORY_SEQUENCE, 1, Q.encode('r', 'open', members)))
    end
  end

  def test_departure_releases_final_barrier_but_author_departure_cancels
    author, viewer = sequence_peer(1, true), sequence_peer(2, false)
    start(author)
    flush
    select(author)
    state = Q.instance_variable_get(:@states).values.first
    state[:done] << 1
    BSMP::Session.emit(:peer_left, 2)
    assert state[:released]
    select(viewer)
    other = Q.instance_variable_get(:@states).values.first
    BSMP::Session.emit(:peer_left, 1)
    assert other[:cancelled]
    refute other[:released]
  end
end
