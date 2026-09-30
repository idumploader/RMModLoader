require 'minitest/autorun'
require_relative 'support/bsmp_window_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class StoryAdmissionUITest < Minitest::Test
  C = BSMP::StoryAdmission

  def setup
    C.reset
    @notice = { :target => [92, 86, 0], :peer => 76561199177953523,
      :common_event => 0, :autorun => true }
    $game_map = Struct.new(:interpreter).new(Struct.new(:running?).new(false))
    $game_player = Game_Player.new
    $game_system = Struct.new(:save_disabled).new(true)
    @scene = Scene_Map.new
    # Only replace earlier hooks; exercise the admission UI's real lifecycle.
    def @scene.bsmp_admission_ui_update; end
    def @scene.bsmp_admission_ui_terminate; end
    def @scene.call_menu; @called = true; end
    def @scene.bsmp_admission_call_menu; @stock_called = true; end
  end

  def teardown
    @scene.terminate
    C.reset
  end

  def test_absent_notice_does_not_read_game_objects_during_scene_startup
    $game_map = $game_player = nil
    BSMP::Runtime.stub(:network_running?, true) { assert_nil C.notice }
  end

  def test_notice_uses_warning_accent_and_fits_small_and_large_screens
    [320, 544, 1280].each do |width|
      Graphics.stub(:width, width) do
        window = BSMP::StoryAdmissionWindow.new(@notice)
        assert_same BSMP::WindowTheme.windowskin, window.windowskin
        refute window.active
        assert_operator window.x, :>=, 0
        assert_operator window.y + window.height, :<=, Graphics.height
        assert_operator window.x + window.width, :<=, width
        rect, color = window.contents.fills.first
        assert_equal 3, rect.width
        assert_equal BSMP::WindowTheme::WARNING, color
        assert_equal 6, window.contents.draws.size
        window.contents.draws.each do |x, y, w, h, text|
          assert_operator x + w, :<=, window.contents_width
          assert_operator y + h, :<=, window.contents_height
        end
        assert_includes window.contents.draws[1][4], 'Map092 / EV086 / page 1'
        assert_includes window.contents.draws[3][4], @notice[:peer].to_s
        window.dispose
        assert window.contents.disposed?
        refute BSMP::WindowTheme.windowskin.disposed?
      end
    end
  end

  def test_scene_reuses_notice_hides_it_under_modmenu_and_disposes_on_dismissal
    notice = @notice
    C.stub(:notice, proc { notice }) do
      @scene.update
      window = @scene.instance_variable_get(:@bsmp_admission_window)
      assert window.visible
      ModLoader::ModMenu.stub(:active?, true) do
        10.times { @scene.update }
        assert_same window, @scene.instance_variable_get(:@bsmp_admission_window)
        refute window.visible
      end
      @scene.update
      assert window.visible
      notice = nil
      @scene.update
      assert window.disposed?
      assert_nil @scene.instance_variable_get(:@bsmp_admission_window)
    end
  end

  def test_terminate_disposes_window_and_common_event_touch_notice_has_correct_hints
    @notice[:common_event], @notice[:autorun] = 155, false
    C.stub(:notice, @notice) { @scene.update }
    window = @scene.instance_variable_get(:@bsmp_admission_window)
    assert_equal BSMP.t('bsmp.story_rejected_ce') % 155, window.contents.draws[2][4]
    assert_equal BSMP.t('bsmp.story_rejected_touch'), window.contents.draws[4][4]
    @scene.terminate
    assert window.disposed?
    assert_nil @scene.instance_variable_get(:@bsmp_admission_window)
  end

  def test_menu_and_save_are_available_only_after_rejected_interpreter_stops
    window = Window_MenuCommand.new
    C.stub(:blocked?, true) do
      Input.stub(:trigger?, true) do
        $game_map.interpreter[:running?] = true
        @scene.update_call_menu
        refute @scene.instance_variable_get(:@called)
        refute window.save_enabled
        $game_map.interpreter[:running?] = false
        @scene.update_call_menu
        assert @scene.instance_variable_get(:@called)
        assert window.save_enabled
        assert $game_system.save_disabled # No persistent game flags changed.
        refute @scene.instance_variable_get(:@stock_called)
      end
    end
    C.stub(:blocked?, false) do
      @scene.update_call_menu
      assert @scene.instance_variable_get(:@stock_called)
      refute window.save_enabled
    end
    window.dispose
  end
end
