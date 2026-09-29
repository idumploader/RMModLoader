require_relative 'support/bsmp_story_world'

class StoryInterpreterTest < StoryWorldTest
  # These tests isolate per-run decisions; full continuation chains have their
  # own suite with actual Map169/Map108 pages and the completion barrier.
  def run
    BSMP::StorySequence.stub(:enabled?, false) { super }
  end

  def test_real_win_and_loss_with_host_or_guest_author_and_slow_viewer
    [0, 2].product([1, 2], [:blacklist, :whitelist]).each do |outcome, author_id, mode|
      setup
      BSMP.settings.world_sync_mode = mode
      author = peer(author_id, true, outcome)
      viewer = peer(author_id == 1 ? 2 : 1, false, outcome)
      start(author)
      finish(author)
      deliver(author, viewer)
      # The author's v67=20 and S1435=OFF have already arrived before the viewer
      # even starts EV48. Its original old bonfire is still Map66.
      assert_equal 20, viewer[:variables][67] if mode == :blacklist
      assert_equal 66, viewer[:variables][3]
      finish(viewer)
      assert_arrived(author)
      assert_arrived(viewer)
      assert_equal [1, 0], [author[:battles], viewer[:battles]]
      assert_empty viewer[:packets]
      refute author[:packets].any? { |p| [P::LOOT_GAIN, P::LOOT_CLAIM, P::MIRROR_CE, P::STORY_TRANSFER].include?(p.type) }
      if outcome == 2
        assert_equal [0, 0], [author[:party].gold, viewer[:party].gold]
        assert_equal 1, author[:variables][6]
        assert_equal 1, viewer[:variables][6]
      end
    end
  end

  def test_viewer_waits_for_author_without_starting_another_battle
    author, viewer = peer(2, true), peer(1, false)
    start(author)
    refute S.waiting_for_author?
    deliver(author, viewer)
    10.times { tick(viewer) }
    assert S.waiting_for_author?
    assert viewer[:map].interpreter.running?
    assert_equal 0, viewer[:battles]
    finish(author)
    # Duplicate the start and previously delivered steps as well.
    deliver(author, viewer)
    finish(viewer)
    refute S.waiting_for_author?
    assert_arrived(viewer)
    deliver(author, viewer)
    3.times { tick(viewer) }
    assert_equal 1, viewer[:party].items[159]
  end

  def test_view_is_fiber_local_and_incoming_facts_never_write_into_it
    p = peer(1, false)
    run = { :map => 93, :token => 'view', :mirror => true, :source => 2 }
    S.attach(run, 48, 1)
    body = proc do
        $game_variables[67] = 10
        assert_equal 10, $game_variables[67]
        BSMP::WorldSync.apply_fact { $game_variables[67] = 20 }
        assert_equal 10, $game_variables[67]
        Fiber.yield
        assert_equal 10, $game_variables[67]
    end
    interpreter = $game_map.interpreter
    interpreter.setup([StoryCommand.new(9000, 0, [body])], 48)
    interpreter.instance_variable_set(:@bsmp_autorun_context, run)
    interpreter.update
    assert_equal 20, $game_variables[67]
    $game_variables[68] = 9 # An unrelated interpreter still broadcasts.
    assert_equal [P::VARIABLE_CHANGED], p[:packets].map(&:type)
    interpreter.update
    assert_nil S.view
    assert_equal 20, $game_variables[67]
  end

  def test_shared_random_result_is_replayed_and_personal_range_is_preserved
    list = commands([[122, 0, [67, 67, 0, 2, 1, 1000000]],
      [122, 0, [1, 7, 1, 0, 1]], [0, 0, []]])
    author, viewer = peer(2, true, 0, list), peer(1, false, 0, list)
    start(author)
    finish(author)
    deliver(author, viewer)
    finish(viewer)
    assert_equal author[:variables][67], viewer[:variables][67]
    assert_equal 9, viewer[:variables][1]
    assert_equal 67, viewer[:variables][3]
    assert_equal 1, viewer[:variables][6]
    assert_empty viewer[:packets]
  end

  def test_four_viewers_do_not_multiply_death_counter_or_loot
    author = peer(2, true)
    viewers = [1, 3, 4].map { |id| peer(id, false) }
    start(author)
    finish(author)
    viewers.each do |viewer|
      deliver(author, viewer)
      finish(viewer)
      assert_arrived(viewer)
      assert_equal 1, viewer[:variables][6]
      assert_empty viewer[:packets]
    end
    assert_arrived(author)
    assert_equal 1, author[:variables][6]
  end

  def test_author_reads_own_stage_after_an_unrelated_incoming_write_during_death
    author, viewer = peer(2, true), peer(1, false)
    start(author)
    100.times do
      tick(author)
      break if author[:messages].any? { |s| s.include?('УМЕРЛИ') }
    end
    assert_equal 10, author[:variables][67]
    BSMP::WorldSync.apply_fact { $game_variables[67] = 5 }
    assert_equal 5, author[:variables][67] # The world continues receiving facts.
    finish(author)
    deliver(author, viewer)
    finish(viewer)
    assert_arrived(author)
    assert_arrived(viewer)
  end

  def test_no_network_keeps_the_stock_solo_execution
    solo = peer(1, true)
    solo[:network] = false
    start(solo)
    finish(solo)
    assert_arrived(solo)
    assert_empty solo[:packets]
  end

  def test_finished_run_can_drain_after_author_leaves
    author, viewer = peer(2, true), peer(1, false)
    start(author)
    finish(author)
    deliver(author, viewer)
    select(viewer)
    S.cancel_sender(2)
    A.cancel_sender(2)
    finish(viewer)
    assert_arrived(viewer)
  end

  def test_remaining_common_event_decisions_arrive_after_viewer_transfers
    author, viewer = peer(2, true), peer(1, false)
    start(author)
    finish(author)
    split = author[:packets].index { |packet| packet.type == P::STORY_STEP && S.decode(packet)[2] == 'transfer' }
    deliver(author, viewer, author[:packets][0..split])
    100.times { tick(viewer) }
    assert_equal 169, viewer[:map].map_id
    assert viewer[:map].interpreter.running?
    assert_equal 0, viewer[:party].items[159]
    deliver(author, viewer, author[:packets][split + 1..-1])
    finish(viewer)
    assert_arrived(viewer)
  end

  def test_repeated_start_after_return_to_origin_does_not_run_again
    author, viewer = peer(2, true), peer(1, false)
    start(author)
    finish(author)
    deliver(author, viewer)
    finish(viewer)
    select(viewer)
    $game_map.setup(93)
    $game_map.events[48] = Game_Event.new(viewer[:list])
    deliver(author, viewer)
    3.times { tick(viewer) }
    assert_equal 1, viewer[:party].items[159]
    refute viewer[:map].interpreter.running?
  end

  def test_disconnection_and_departure_cancel_waiting_run_and_clear_context
    [:disconnect, :depart].each do |reason|
      setup
      author, viewer = peer(2, true), peer(1, false)
      start(author)
      deliver(author, viewer)
      5.times { tick(viewer) }
      select(viewer)
      assert S.waiting_for_author?
      reason == :disconnect ? viewer[:network] = false : S.cancel_sender(2)
      refute S.waiting_for_author?
      tick(viewer)
      refute viewer[:map].interpreter.running?
      assert_nil viewer[:map].interpreter.instance_variable_get(:@bsmp_autorun_context)
      assert_nil S.view
      assert_empty viewer[:transfers]
    end
  end

  def test_next_autorun_does_not_inherit_story_or_loot_locality
    author, viewer = peer(2, true), peer(1, false)
    start(author)
    finish(author)
    deliver(author, viewer)
    finish(viewer)
    select(viewer)
    $game_map.interpreter.setup(commands([[122, 0, [3, 3, 0, 0, 108]], [0, 0, []]]), 5)
    finish(viewer)
    assert_equal 108, viewer[:variables][3]
    assert_nil $game_map.interpreter.instance_variable_get(:@bsmp_story_path)
    refute $game_map.interpreter.instance_variable_get(:@bsmp_local_ce)
  end

  def test_choices_share_branches_with_late_viewer_nested_events_and_transfer
    [1, 2].each do |author_id|
      setup
      list = commands([[101, 0, ['', 0, 0, 2]], [401, 0, ['Choose']],
        [102, 0, [['First', 'Second'], 0]],
        [402, 0, [0]], [122, 1, [4, 4, 0, 0, 7]],
        [402, 0, [1]], [122, 1, [4, 4, 0, 0, 8]], [404, 0, []],
        [201, 0, [0, 169, 22, 23, 2, 0]],
        [117, 0, [500]], [117, 0, [500]], [0, 0, []]])
      $data_common_events[500] = StoryCommon.new(commands([
        [102, 0, [['Local only if(v[1] == 9)', 'First', 'Second'], 5]],
        [402, 0, [0]], [122, 1, [4, 4, 0, 0, 10]],
        [402, 0, [1]], [122, 1, [4, 4, 0, 0, 20]],
        [402, 0, [2]], [122, 1, [4, 4, 0, 0, 30]],
        [403, 0, []], [122, 1, [4, 4, 0, 0, 40]], [404, 0, []], [0, 0, []]]))
      author = peer(author_id, true, 0, list)
      viewer = peer(author_id == 1 ? 2 : 1, false, 0, list)
      select(viewer)
      $game_variables[1] = 9 # The game's ChoiceEX would show a different row set.
      start(author)
      keys = []
      3.times do |round|
        a = wait_for_vote(author)
        keys << a.key
        assert V.submit(a, 0)
        deliver(author, viewer)
        b = wait_for_vote(viewer)
        refute_same a, b # Separate network state, never a shared test object.
        assert_equal a.options, b.options
        assert_equal [1, 2, 4], b.options.map { |row| row[1] } if round > 0
        assert_nil b.result
        assert V.submit(b, 1)
        deliver(viewer, author)
        assert a.tie?
        assert V.submit(a, 1) # Scene author breaks the tie.
        deliver(author, viewer)
        assert_equal 1, b.result
        complete_vote_display(author)
        if round == 2
          finish(author)
          deliver(author, viewer) # End arrives before the slow viewer's display ends.
        end
        complete_vote_display(viewer)
      end
      finish(viewer)
      assert_equal 3, keys.uniq.size
      assert_equal [30, 30], [author[:variables][4], viewer[:variables][4]]
      assert_equal [[[169, 22, 23, 2]]] * 2, [author[:transfers], viewer[:transfers]]
      assert_equal 3, viewer[:packets].count { |packet| packet.type == P::STORY_VOTE }
    end
  end
end
