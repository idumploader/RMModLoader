# A passive notice: no message Fiber and no input capture. Menus remain usable.
module BSMP
  class StoryAdmissionWindow < Window
    def font_size; WindowTheme::SMALL_FONT_SIZE; end

    def initialize(notice)
      rows = [BSMP.t('bsmp.story_rejected_title'),
        BSMP.t('bsmp.story_rejected_event') % [notice[:target][0], notice[:target][1], notice[:target][2] + 1],
        notice[:common_event] > 0 ? BSMP.t('bsmp.story_rejected_ce') % notice[:common_event] : BSMP.t('bsmp.story_rejected_page'),
        BSMP.t('bsmp.story_rejected_peer') % peer_label(notice[:peer])]
      rows << BSMP.t(notice[:autorun] ? 'bsmp.story_rejected_menu' : 'bsmp.story_rejected_touch')
      rows << BSMP.t('bsmp.story_rejected_modmenu')
      super([580, Graphics.width - WindowTheme::SCREEN_MARGIN * 2].min, fitting_height(rows.size))
      self.x = (Graphics.width - width) / 2
      self.y = WindowTheme::SCREEN_MARGIN
      contents.fill_rect(0, 0, 3, contents_height, WindowTheme::WARNING)
      rows.each_with_index do |text, index|
        change_color(index == 0 ? WindowTheme::WARNING : normal_color)
        draw_text(10, line_height * index, contents_width - 10, line_height, text)
      end
    end

    def peer_label(id)
      if id == Session.local_id
        actor = $game_party.battle_members[0]
        name = actor && actor.name
      else
        player = Runtime.players[id]
        name = player && player.nickname
      end
      name.to_s.empty? ? id.to_s : "#{id} (#{name})"
    end
  end
end

class Scene_Map
  alias bsmp_admission_ui_update update
  def update
    bsmp_admission_ui_update
    notice = BSMP::StoryAdmission.notice
    if notice != @bsmp_admission_notice
      bsmp_dispose_admission_notice
      @bsmp_admission_notice = notice
      @bsmp_admission_window = BSMP::StoryAdmissionWindow.new(notice) if notice
    end
    @bsmp_admission_window.visible = !ModLoader::ModMenu.active? if @bsmp_admission_window
  end

  def bsmp_dispose_admission_notice
    if @bsmp_admission_window && !@bsmp_admission_window.disposed?
      @bsmp_admission_window.dispose
    end
    @bsmp_admission_window = @bsmp_admission_notice = nil
  end

  alias bsmp_admission_ui_terminate terminate
  def terminate
    bsmp_dispose_admission_notice
    bsmp_admission_ui_terminate
  end

  # Earlier pages may have disabled the stock menu. Override only this runtime
  # error state, without altering the game's menu/save flags in the saved world.
  alias bsmp_admission_call_menu update_call_menu
  def update_call_menu
    return bsmp_admission_call_menu unless BSMP::StoryAdmission.blocked?
    return if $game_map.interpreter.running?
    @menu_calling ||= Input.trigger?(:B)
    call_menu if @menu_calling && !$game_player.moving?
  end
end

class Window_MenuCommand
  alias bsmp_admission_save_enabled save_enabled
  def save_enabled
    (BSMP::StoryAdmission.blocked? && !$game_map.interpreter.running?) || bsmp_admission_save_enabled
  end
end
