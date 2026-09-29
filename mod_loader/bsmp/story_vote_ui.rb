# Presentation only. StoryVotes owns participants, votes and the final result;
# this window keeps the existing choice menu open and delays its callback.
module BSMP
  class StoryVoteStatus < Window_Base
    def standard_padding; 8; end

    def initialize
      super(0, 0, 64, fitting_height(1))
    end

    def refresh(ballot, owner)
      refresh_caption(StoryVotes.status(ballot))
      place_near(owner)
      self.openness = owner.openness
      self.visible = owner.visible
    end

    def place_near(owner)
      self.x = [[owner.x + owner.width - width, 0].max, Graphics.width - width].min
      target_y = owner.y >= height ? owner.y - height : owner.y + owner.height
      self.y = [[target_y, 0].max, Graphics.height - height].min
      self.z = owner.z + 1
    end

    def refresh_caption(caption)
      return if caption == @caption
      @caption = caption
      target_width = [text_size(caption).width + standard_padding * 2 + 12, Graphics.width].min
      if target_width != width
        self.width = target_width
        create_contents
      end
      contents.clear
      draw_text(0, 0, contents_width, line_height, caption, 1)
    end
  end
end

class Scene_Map
  alias bsmp_story_wait_update update
  def update
    bsmp_story_wait_update
    state = BSMP::StorySequence.waiting
    caption = if BSMP::StoryInterpreter.waiting_for_author?
      BSMP.t('bsmp.story_wait_author')
    elsif state && !state[:released] && !state[:cancelled]
      BSMP.t('bsmp.story_wait') % [state[:done].size, state[:members].size]
    end
    if caption
      @bsmp_story_wait ||= BSMP::StoryVoteStatus.new
      @bsmp_story_wait.refresh_caption(caption)
      @bsmp_story_wait.x = (Graphics.width - @bsmp_story_wait.width) / 2
      @bsmp_story_wait.y = Graphics.height - @bsmp_story_wait.height - 8
      if @message_window && @message_window.visible && @message_window.openness > 0
        @bsmp_story_wait.place_near(@message_window)
      end
    else
      bsmp_dispose_story_wait
    end
  end

  def bsmp_dispose_story_wait
    @bsmp_story_wait.dispose if @bsmp_story_wait && !@bsmp_story_wait.disposed?
    @bsmp_story_wait = nil
  end

  alias bsmp_story_wait_terminate terminate
  def terminate
    bsmp_dispose_story_wait
    bsmp_story_wait_terminate
  end
end

class Window_ChoiceList
  alias bsmp_vote_start start
  def start
    ballot = $game_message.bsmp_story_vote
    # ChoiceEX help can restart the message fiber and call start again while the
    # same menu is waiting or closing. Keep its timer and callback one-shot.
    return if ballot && (ballot == @bsmp_vote || ballot == @bsmp_vote_completed)
    @bsmp_vote, @bsmp_vote_completed = ballot, nil
    @bsmp_vote_callback = $game_message.choice_proc if @bsmp_vote
    @bsmp_vote_frames = nil
    @bsmp_vote_tie = false
    bsmp_vote_start
    if @bsmp_vote
      @bsmp_vote_status ||= BSMP::StoryVoteStatus.new
      @bsmp_vote_status.refresh(@bsmp_vote, self)
    end
  end

  alias bsmp_vote_command_enabled command_enabled?
  def command_enabled?(index)
    return false if @bsmp_vote && @bsmp_vote.tie? && !@bsmp_vote.leaders.include?(index)
    bsmp_vote_command_enabled(index)
  end

  alias bsmp_vote_call_ok call_ok_handler
  def call_ok_handler
    return bsmp_vote_call_ok unless @bsmp_vote
    bsmp_submit_vote(index)
  end

  alias bsmp_vote_call_cancel call_cancel_handler
  def call_cancel_handler
    return bsmp_vote_call_cancel unless @bsmp_vote
    bsmp_submit_vote(@bsmp_vote.cancel_index)
  end

  def bsmp_submit_vote(index)
    BSMP::StoryVotes.submit(@bsmp_vote, index)
    bsmp_update_vote_input
  end

  def bsmp_vote_pending?
    !!@bsmp_vote
  end

  alias bsmp_vote_draw_item draw_item
  def draw_item(index)
    if @bsmp_vote && @bsmp_vote.result == index
      contents.fill_rect(item_rect(index), Color.new(48, 180, 96, 144))
    end
    bsmp_vote_draw_item(index)
  end

  alias bsmp_vote_update update
  def update
    bsmp_update_vote_input if @bsmp_vote
    bsmp_vote_update
    return unless @bsmp_vote
    @bsmp_vote_status.refresh(@bsmp_vote, self)
    return unless @bsmp_vote_frames && open?
    @bsmp_vote_frames += 1
    frames = (BSMP::Config::STORY_VOTE_RESULT_SECONDS * Graphics.frame_rate).round
    if @bsmp_vote_frames >= frames
      result, callback = @bsmp_vote.result, @bsmp_vote_callback
      bsmp_close_vote
      callback.call(result)
    end
  end

  def bsmp_update_vote_input
    if @bsmp_vote.cancelled || !BSMP::Runtime.network_running? ||
        $game_message.bsmp_story_vote != @bsmp_vote
      bsmp_close_vote
    elsif !@bsmp_vote.result.nil?
      deactivate
      unless @bsmp_vote_frames
        @bsmp_vote_frames = 0
        select(@bsmp_vote.result)
        refresh
      end
    else
      enabled = @bsmp_vote.options.each_index.any? { |i| BSMP::StoryVotes.input_enabled?(@bsmp_vote, i) }
      enabled ? activate : deactivate
      if @bsmp_vote_tie != @bsmp_vote.tie?
        @bsmp_vote_tie = @bsmp_vote.tie?
        refresh
      end
    end
  end

  def bsmp_close_vote
    @bsmp_vote_completed = @bsmp_vote
    @bsmp_vote = nil
    @bsmp_vote_callback = nil
    deactivate
    close
    bsmp_dispose_vote_status
  end

  def bsmp_dispose_vote_status
    @bsmp_vote_status.dispose if @bsmp_vote_status && !@bsmp_vote_status.disposed?
    @bsmp_vote_status = nil
  end

  alias bsmp_vote_dispose dispose
  def dispose
    bsmp_dispose_vote_status
    bsmp_vote_dispose
  end
end

class Window_Message
  alias bsmp_vote_input_choice input_choice
  def input_choice
    bsmp_vote_input_choice
    # The engine normally treats a deactivated menu as a completed choice.
    # Voting disables input while waiting, but the message must remain busy.
    Fiber.yield while @choice_window.bsmp_vote_pending?
  end
end
