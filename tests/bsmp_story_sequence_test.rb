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
