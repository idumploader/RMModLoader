require 'minitest/autorun'
require_relative 'support/bsmp_window_rgss'
class Window_ChoiceList
  attr_reader :index
  def start; @openness = 255; @index = -1; activate; refresh; end
  def command_enabled?(index); $game_message.choice_enables[index]; end
  def select(index); @index = index; end
  def refresh; @contents.clear; $game_message.choices.each_index { |i| draw_item(i) }; end
  def item_rect(index); Rect.new(0, index * 24, contents_width, 24); end
  def draw_item(index); end
  def call_ok_handler; $game_message.choice_proc.call(@index); close; end
  def call_cancel_handler; $game_message.choice_proc.call($game_message.choices.size); close; end
  def update; end
  def dispose; super; end
end

load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class StoryVoteUITest < Minitest::Test
  V = BSMP::StoryVotes
  def setup
    @network = true
    BSMP::StoryInterpreter.reset
    BSMP::StorySequence.reset
    V.reset
    @ballot = V::Ballot.new(1, 'run', 'choice', [1, 2],
      [['First', 0, true], ['Second', 1, true], ['Third', 2, true]], 2)
    $game_message = Game_Message.new
    $game_message.choices = @ballot.options.map(&:first)
    $game_message.choice_enables = [true, true, true, true]
    $game_message.bsmp_story_vote = @ballot
    @selected, @packets = [], []
    $game_message.choice_proc = proc { |index| @selected << index }
    @window = Window_ChoiceList.new(340, 180, 204, 100)
  end

  def as(peer)
    BSMP::Session.stub(:local_id, peer) do
      BSMP::Runtime.stub(:network_running?, proc { @network }) do
        BSMP::Runtime.stub(:send_packet, proc { |packet| @packets << packet }) { yield }
      end
    end
  end

  def teardown
    @window.dispose
  end

  def test_voting_keeps_menu_open_and_winner_is_highlighted_for_90_frames
    as(1) do
      @window.start
      @window.select(0)
      @window.call_ok_handler
      120.times { @window.update }
      assert @window.open?
      refute @window.active
      assert_empty @selected
      assert_includes @window.instance_variable_get(:@bsmp_vote_status).caption, '1/2'
      @ballot.cast(2, 1)
      assert @ballot.tie?
      @window.update
      assert @window.active
      refute @window.command_enabled?(2)
      @window.select(1)
      @window.call_ok_handler
      89.times { @window.update }
      assert @window.open?
      refute @window.active
      assert_empty @selected
      assert_equal 1, @window.index
      rect, color = @window.contents.fills.last
      assert_equal 24, rect.y
      assert_operator color.green, :>, color.red
      @window.update
      assert_equal [1], @selected
      refute @window.open?
      assert_nil @window.instance_variable_get(:@bsmp_vote_status)
      100.times { @window.update }
      assert_equal [1], @selected
    end
  end

  def test_peer_waits_during_tie_and_displays_result_after_window_opens
    as(2) do
      @ballot.cast(1, 0)
      @window.start
      @window.select(1)
      @window.call_ok_handler
      @window.update
      refute @window.active
      assert_empty @selected
      @ballot.resolve(0)
      @window.openness = 128
      100.times { @window.update }
      assert_empty @selected
      @window.openness = 255
      90.times { @window.update }
      assert_equal [0], @selected
    end
  end

  def test_escape_is_a_vote_and_result_timer_blocks_additional_input
    as(2) do
      @window.start
      @window.call_cancel_handler
      assert_equal 2, @ballot.votes[2]
      assert_empty @selected
      @ballot.cast(1, 2)
      @ballot.resolve(2)
      @window.update
      @window.select(0)
      @window.call_ok_handler # Even a direct duplicate handler cannot change the vote.
      @window.update
      refute @window.active
      assert_equal 2, @ballot.votes[2]
      assert_equal 2, @ballot.result
    end
  end

  def test_disconnect_closes_without_executing_a_branch_and_disposes_status
    as(2) do
      @window.start
      status = @window.instance_variable_get(:@bsmp_vote_status)
      @ballot.cancelled = true
      @window.update
      assert_empty @selected
      refute @window.open?
      assert status.disposed?
    end
  end

  def test_message_fiber_stays_busy_after_voting_and_through_result_highlight
    as(2) do
      message = Window_Message.new
      message.instance_variable_set(:@choice_window, @window)
      cleared = false
      fiber = Fiber.new { message.input_choice; cleared = true }
      fiber.resume
      @window.select(1)
      @window.call_ok_handler
      120.times { @window.update; fiber.resume }
      refute cleared
      @ballot.cast(1, 1)
      @ballot.resolve(1)
      89.times { @window.update; fiber.resume }
      refute cleared
      assert_empty @selected
      @window.update
      fiber.resume
      assert cleared
      assert_equal [1], @selected
    end
  end

  def test_choice_help_restarting_message_does_not_reset_timer_or_repeat_callback
    as(2) do
      @window.start
      @window.select(1)
      @window.call_ok_handler
      @ballot.cast(1, 1)
      @ballot.resolve(1)
      80.times { @window.update }
      @window.start # ChoiceEX recreated the message fiber to display row help.
      9.times { @window.update }
      assert_empty @selected
      @window.update
      assert_equal [1], @selected
      @window.start # Help finishes while the same resolved menu is closing.
      120.times { @window.update }
      assert_equal [1], @selected
      refute @window.open?
      refute @window.bsmp_vote_pending?
    end
  end

  def test_status_stays_inside_screen_and_dispose_releases_it
    as(1) do
      @window.y = 0
      @window.start
      status = @window.instance_variable_get(:@bsmp_vote_status)
      assert_equal status.text_size(status.caption + '...').width + 24, status.width
      assert_operator status.width, :<, 220
      assert_equal 44, status.height
      assert_same BSMP::WindowTheme.windowskin, status.windowskin
      assert_same Cache.system('Window'), @window.windowskin
      assert_operator status.x, :>=, 0
      assert_operator status.y, :>=, 0
      assert_operator status.x + status.width, :<=, Graphics.width
      assert_operator status.y + status.height, :<=, Graphics.height
      assert_equal @window.y + @window.height, status.y
      @window.dispose
      assert status.disposed?
    end
  end

  def test_result_caption_stops_waiting_animation
    as(1) do
      frame = 0
      Graphics.stub(:frame_count, proc { frame }) do
        @window.start
        status = @window.instance_variable_get(:@bsmp_vote_status)
        bitmap = status.contents
        frame = 20
        @window.update
        assert_same bitmap, status.contents
        assert_equal '..', bitmap.draws.last[4]
        @ballot.cast(1, 1)
        @ballot.cast(2, 1)
        @ballot.resolve(1)
        @window.update
        assert_equal BSMP.t('bsmp.vote_result'), status.caption
        bitmap = status.contents
        clears = bitmap.clears
        frame = 40
        @window.update
        assert_same bitmap, status.contents
        assert_equal clears, bitmap.clears
      end
    end
  end

  def test_status_resizes_with_caption_and_final_wait_window_is_disposed
    state = { :done => [1], :members => [1, 2] }
    scene = Scene_Map.new
    scene.stub(:bsmp_story_wait_update, nil) do
      BSMP::StorySequence.stub(:waiting, state) do
        scene.update
        status = scene.instance_variable_get(:@bsmp_story_wait)
        assert_includes status.caption, '1/2'
        assert_equal BSMP::WindowTheme::SCREEN_MARGIN, status.y
        assert_equal (Graphics.width - status.width) / 2, status.x
        status.refresh_caption('Short')
        assert_equal 74, status.width
        status.refresh_caption('x' * 100)
        assert_equal Graphics.width, status.width
        state[:released] = true
        scene.update
        assert status.disposed?
        assert_nil scene.instance_variable_get(:@bsmp_story_wait)
      end
    end
  end

  def test_ordinary_menu_keeps_its_immediate_callback
    $game_message.bsmp_story_vote = nil
    @window.start
    @window.select(1)
    @window.call_ok_handler
    assert_equal [1], @selected
    refute @window.open?
    assert_nil @window.instance_variable_get(:@bsmp_vote_status)
  end

  def test_author_wait_shows_until_decision_arrives_without_covering_dialogue
    as(2) do
      story = BSMP::StoryInterpreter
      run = { :map => 93, :token => 'wait', :mirror => true, :source => 1 }
      story.attach(run, 48, 1)
      waiter = Fiber.new { story.decision(run, 'root', 0, 'branch') }
      waiter.resume
      scene = Scene_Map.new
      message = Window_Message.new(0, 280, 544, 136)
      scene.instance_variable_set(:@message_window, message)
      scene.stub(:bsmp_story_wait_update, nil) do
        scene.update
        status = scene.instance_variable_get(:@bsmp_story_wait)
        assert_equal BSMP.t('bsmp.story_wait_author'), status.caption
        assert_equal BSMP::WindowTheme::SCREEN_MARGIN, status.y
        assert_equal (Graphics.width - status.width) / 2, status.x
        assert_operator status.y + status.height, :<=, message.y
        assert_operator status.z, :>, message.z

        run[:story][:steps]['root:0:branch:1'] = ['branch', true]
        assert_equal true, waiter.resume
        scene.update
        assert status.disposed?
        assert_nil scene.instance_variable_get(:@bsmp_story_wait)
      end
      message.dispose
    end
  end

  def test_author_wait_window_closes_on_departure_disconnect_reset_or_scene_exit
    [:departure, :disconnect, :reset, :scene_exit].each do |reason|
      as(2) do
        story = BSMP::StoryInterpreter
        run = { :map => 93, :token => reason.to_s, :mirror => true, :source => 1 }
        story.attach(run, 48, 1)
        waiter = Fiber.new { story.decision(run, 'root', 0, 'branch') }
        waiter.resume
        scene = Scene_Map.new
        scene.stub(:bsmp_story_wait_update, nil) do
          scene.update
          status = scene.instance_variable_get(:@bsmp_story_wait)
          refute_nil status
          case reason
          when :departure
            story.cancel_sender(1)
            scene.update
          when :disconnect
            @network = false
            scene.update
            @network = true
          when :reset
            story.reset
            scene.update
          when :scene_exit
            scene.stub(:bsmp_story_wait_terminate, nil) { scene.terminate }
          end
          assert status.disposed?
          assert_nil scene.instance_variable_get(:@bsmp_story_wait)
        end
        story.reset
      end
    end
  end
end
