require 'minitest/autorun'
require 'ostruct'
require_relative 'support/bsmp_window_rgss'

load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPWindowsTest < Minitest::Test
  def setup
    @windows = []
    Font.default_size = 24
    BSMP.settings.reset
    BSMP::Chat.reset
    BSMP::Runtime.server = BSMP::Runtime.client = nil
    BSMP::Runtime.players = OpenStruct.new(:bsmp_players => {})
    $game_party = OpenStruct.new(:battle_members => [])
    $game_map = OpenStruct.new(:display_name => 'Forest', :map_id => 1)
  end

  def keep(window); @windows << window; window; end

  def teardown
    @windows.each { |window| window.dispose unless window.disposed? }
    Font.default_size = 24
  end

  def test_shared_skin_uses_native_window_surface_and_survives_one_window_disposal
    game = keep(Window_Base.new)
    first = keep(BSMP::Window.new)
    second = keep(BSMP::CaptionWindow.new('Waiting'))
    source, skin = game.windowskin, first.windowskin
    assert_same skin, second.windowskin
    refute_same source, skin
    assert_equal BSMP::WindowTheme::BACKGROUND, skin.get_pixel(0, 0)
    assert_equal BSMP::WindowTheme::BORDER, skin.get_pixel(64, 0)
    assert_equal 0, skin.get_pixel(10, 80).alpha # no tiled game backdrop
    assert_equal source.get_pixel(80, 20), skin.get_pixel(80, 20) # native arrows
    assert_equal source.get_pixel(80, 80), skin.get_pixel(80, 80) # cursor
    assert_equal source.get_pixel(64, 96), skin.get_pixel(64, 96) # palette
    assert_equal Color.new(80, 120, 64, 255), source.get_pixel(0, 0)
    assert_equal 255, first.opacity
    assert_empty first.contents.fills # backdrop is not painted into text contents

    first.change_window_skin
    first.update
    assert_same skin, first.windowskin
    assert_equal [0, 0, 0, 0], first.tone.values
    assert_equal 1, first.updates
    refute_equal first.tone.values, game.tone.values
    first.dispose
    assert first.contents.disposed?
    refute skin.disposed?
    refute second.contents.disposed?
    refute source.disposed?
  end

  def test_shared_skin_recovers_after_repeated_rgss_resets
    panel = keep(BSMP::Chat_Window.new(true))
    caption = keep(BSMP::CaptionWindow.new('Waiting'))
    3.times do
      skin = panel.windowskin
      source = Cache.system('Window')
      # F12 disposes native graphics while the Ruby theme module survives.
      panel.dispose
      caption.dispose
      skin.dispose
      source.dispose

      panel = keep(BSMP::Chat_Window.new(true))
      caption = keep(BSMP::CaptionWindow.new('Waiting'))
      restored = panel.windowskin
      refute restored.disposed?
      refute_same skin, restored
      assert_same restored, caption.windowskin
      assert_equal BSMP::WindowTheme::BACKGROUND, restored.get_pixel(0, 0)
      assert_equal BSMP::WindowTheme::BORDER, restored.get_pixel(64, 0)
      assert_equal Color.new(80, 120, 64, 255), restored.get_pixel(64, 96)
      assert_equal BSMP::WindowTheme::BACK_OPACITY[:panel], panel.back_opacity
      assert_equal BSMP::WindowTheme::BACK_OPACITY[:overlay], caption.back_opacity
      refute Cache.system('Window').disposed?
    end
  end

  def test_all_bsmp_panels_share_theme_and_resize_without_replacing_the_font
    windows = [BSMP::Status_Window.new, BSMP::Roster_Window.new,
      BSMP::Sync_Window.new, BSMP::Progress_Window.new,
      BSMP::Connection_Window.new([['Peer', :lost]]), BSMP::Chat_Window.new(true),
      BSMP::Chat_Window.new(false), BSMP::StoryVoteStatus.new,
      BSMP::EventLocks::WaitWindow.new]
    windows.each do |window|
      keep(window)
      assert_same BSMP::WindowTheme.windowskin, window.windowskin
      assert_equal 'GameFont', window.contents.font.name
      assert_equal window.font_size, window.contents.font.size
      old = window.contents
      window.resize_to(window.width, window.height)
      assert_same old, window.contents
      window.resize_to(window.width + 10, window.height)
      assert old.disposed?
      assert_equal window.font_size, window.contents.font.size
      assert_same BSMP::WindowTheme.windowskin, window.windowskin
    end
    expanded, collapsed = windows[5], windows[6]
    assert_operator expanded.back_opacity, :>, collapsed.back_opacity
    assert_equal collapsed.back_opacity, windows[7].back_opacity
  end

  def test_caption_fits_large_game_font_and_clears_shortened_text_without_reallocating
    Font.default_size = 32
    window = keep(BSMP::CaptionWindow.new('Waiting for the scene leader'))
    assert_equal 40, window.line_height
    assert_equal 52, window.height
    bitmap = window.contents
    window.refresh_caption(window.caption)
    assert_same bitmap, window.contents
    assert_equal 1, bitmap.clears
    window.refresh_caption('Short')
    assert bitmap.disposed?
    assert_equal 1, window.contents.draws.size
    assert_equal 'Short', window.contents.draws.first[-2]
    window.refresh_caption('x' * 100)
    assert_equal Graphics.width, window.width
    owner = keep(Window_Base.new(490, 0, 54, 100))
    window.place_near(owner)
    assert_equal 0, window.x
    assert_equal 100, window.y
    assert_equal owner.z + 1, window.z
  end

  def test_progress_bounds_and_unchanged_updates_do_not_redraw_or_allocate
    window = keep(BSMP::Progress_Window.new)
    window.text = 'Waiting 0/2'
    window.progress = -0.5
    window.update
    assert_equal 0.0, window.progress
    assert_equal 1, window.contents.fills.size # empty track, no negative fill width
    contents = window.contents
    clears = contents.clears
    10.times { window.text = 'Waiting 0/2'; window.progress = 0; window.update }
    assert_same contents, window.contents
    assert_equal clears, contents.clears
    window.progress = 0.5
    window.update
    assert_equal contents.width / 2, contents.fills.last.first.width
    window.progress = 2
    window.update
    assert_equal 1.0, window.progress
    assert_equal contents.width, contents.fills.last.first.width
    contents.fills.each do |rect, _|
      assert_operator rect.x + rect.width, :<=, contents.width
      assert_operator rect.y + rect.height, :<=, contents.height
    end
    window.text = nil
    window.update
    assert contents.disposed?
    assert_equal window.fitting_height(1), window.height
  end

  def test_waiting_dots_keep_caption_geometry_and_cancel_hint_fixed
    ["Waiting...  Cancel: Esc", "Waiting\u2026  Cancel: Esc"].each do |text|
      frame = 0
      Graphics.stub(:frame_count, proc { frame }) do
        window = keep(BSMP::CaptionWindow.new(text, true))
        window.recenter
        bitmap = window.contents
        geometry = [window.x, window.y, window.width, window.height]
        positions = bitmap.draws.map { |draw| draw[0, 4] }
        [1, 2, 3, 1].each_with_index do |dots, step|
          frame = step * 20
          window.update
          assert_same bitmap, window.contents
          assert_equal geometry, [window.x, window.y, window.width, window.height]
          assert_equal positions, bitmap.draws.map { |draw| draw[0, 4] }
          assert_equal ['Waiting', '.' * dots, '  Cancel: Esc'], bitmap.draws.map { |draw| draw[4] }
          clears = bitmap.clears
          5.times { window.update }
          assert_equal clears, bitmap.clears, 'extra network pumps must not animate within one frame'
        end
      end
    end
  end

  def test_progress_waiting_animation_leaves_gauge_and_bitmap_unchanged
    frame = 0
    Graphics.stub(:frame_count, proc { frame }) do
      window = keep(BSMP::Progress_Window.new)
      window.text = 'Waiting 1/2'
      window.waiting = true
      window.progress = 0.5
      window.update
      bitmap = window.contents
      gauge = bitmap.fills.dup
      frame = 20
      window.update
      assert_same bitmap, window.contents
      assert_equal gauge, bitmap.fills
      assert_equal ['Waiting 1/2', '..'], bitmap.draws.map { |draw| draw[4] }
      window.waiting = false
      window.update
      assert_equal ['Waiting 1/2'], bitmap.draws.map { |draw| draw[4] }
      clears = bitmap.clears
      frame = 40
      window.update
      assert_equal clears, bitmap.clears
    end
  end

  def test_join_overlay_spans_handshake_and_world_sync_then_disposes_on_ready_or_failure
    state = :connecting
    BSMP.settings.show_status_plate = false
    # No transport is connected yet, and no snapshot has been requested.
    BSMP::Session.stub(:role, :guest) do
      BSMP::Session.stub(:state, proc { state }) do
        BSMP::Session.stub(:syncing?, false) do
          BSMP::UI.update_sync_overlay
          window = keep(BSMP::UI.instance_variable_get(:@sync_window))
          assert_equal BSMP.t('bsmp.connect_caption'), window.caption
          assert_operator window.z, :>, 2000 # ModMenu lobby list
          state = :synchronizing
          BSMP::UI.update_sync_overlay
          assert_same window, BSMP::UI.instance_variable_get(:@sync_window)
          assert_equal BSMP.t('bsmp.sync_caption'), window.caption
          assert_equal (Graphics.width - window.width) / 2, window.x
          assert_equal BSMP::WindowTheme::SCREEN_MARGIN, window.y
          state = :ready
          BSMP::UI.update_sync_overlay
          assert window.disposed?
          assert window.contents.disposed?
          assert_nil BSMP::UI.instance_variable_get(:@sync_window)
          state = :connecting
          BSMP::UI.update_sync_overlay
          retry_window = keep(BSMP::UI.instance_variable_get(:@sync_window))
          refute_same window, retry_window
          state = :disconnected
          BSMP::UI.update_sync_overlay
          assert retry_window.disposed?
          assert_nil BSMP::UI.instance_variable_get(:@sync_window)
        end
      end
    end
  ensure
    BSMP::UI.instance_variable_set(:@sync_window, nil)
  end

  def test_popups_stack_and_reflow_when_captions_resize_or_windows_are_disposed
    margin, gap = BSMP::WindowTheme::SCREEN_MARGIN, BSMP::WindowTheme::GAP
    sync = keep(BSMP::Sync_Window.new)
    progress = keep(BSMP::Progress_Window.new.place_popup)
    access = keep(BSMP::EventLocks::WaitWindow.new)
    assert_equal margin, sync.y
    assert_equal sync.y + sync.height + gap, progress.y
    assert_equal progress.y + progress.height + gap, access.y

    progress.text = 'Waiting 1/2'
    progress.waiting = true
    progress.update
    assert_equal progress.y + progress.height + gap, access.y
    sync.refresh_caption('A longer connection caption', true)
    [sync, progress, access].each do |window|
      assert_equal (Graphics.width - window.width) / 2, window.x
    end
    # Registering an existing window must neither duplicate it nor reorder it.
    sync.place_popup
    assert_equal margin, sync.y
    assert_equal sync.y + sync.height + gap, progress.y

    sync.dispose
    assert_equal margin, progress.y
    assert_equal progress.y + progress.height + gap, access.y
    refute progress.disposed?
    refute access.disposed?
  end

  def test_hidden_and_closed_popups_release_space_without_losing_their_order
    first = keep(BSMP::CaptionWindow.new('First').place_popup)
    second = keep(BSMP::CaptionWindow.new('Second').place_popup)
    margin, gap = BSMP::WindowTheme::SCREEN_MARGIN, BSMP::WindowTheme::GAP
    bitmap, clears = second.contents, second.contents.clears

    first.visible = false
    assert_equal margin, second.y
    first.openness = 0
    first.visible = true
    assert_equal margin, second.y
    first.openness = 128
    assert_equal margin, first.y
    assert_equal first.y + first.height + gap, second.y
    first.openness = 0
    assert_equal margin, second.y
    first.dispose
    assert_same bitmap, second.contents
    assert_equal clears, bitmap.clears
    refute second.disposed?
  end

  def test_popup_layout_prunes_native_disposal_and_leaves_other_windows_in_place
    popup = keep(BSMP::Sync_Window.new)
    panel = keep(BSMP::Roster_Window.new)
    timer = keep(BSMP::Progress_Window.new)
    owner = keep(Window_Base.new(300, 250, 200, 80))
    counter = keep(BSMP::CaptionWindow.new('Votes'))
    counter.place_near(owner)
    unmanaged = [panel, timer, counter]
    positions = unmanaged.map { |window| [window.x, window.y, window.z] }
    # Simulate F12 bypassing the Ruby dispose hook.
    Window_Base.instance_method(:dispose).bind(popup).call
    next_popup = keep(BSMP::CaptionWindow.new('New session').place_popup)
    assert_equal BSMP::WindowTheme::SCREEN_MARGIN, next_popup.y
    assert_equal positions, unmanaged.map { |window| [window.x, window.y, window.z] }
    assert_equal [next_popup], BSMP::PopupLayout.instance_variable_get(:@windows)
  end

  def test_popup_layout_recenters_on_screen_resize_without_redrawing_contents
    window = keep(BSMP::CaptionWindow.new('Waiting').place_popup)
    bitmap, clears = window.contents, window.contents.clears
    [320, 544, 1280].each do |width|
      Graphics.stub(:width, width) do
        window.update
        assert_equal (width - window.width) / 2, window.x
        assert_equal BSMP::WindowTheme::SCREEN_MARGIN, window.y
        assert_same bitmap, window.contents
        assert_equal clears, bitmap.clears
      end
    end
  end

  def test_chat_keeps_plain_text_and_disposes_contents_when_changing_mode
    BSMP::Chat.append('Peer', '\\C[2]' + 'x' * 180)
    input = BSMP::Chat.input
    input.replace('я😀' * 100)
    expanded = true
    BSMP::Chat.stub(:visible?, true) do
      BSMP::Chat.stub(:active?, proc { expanded }) do
        BSMP::UI.update_chat
        panel = keep(BSMP::UI.instance_variable_get(:@chat_window))
        skin = panel.windowskin
        assert panel.contents.draws.any? { |draw| draw[-1].include?('\\C[2]') }
        assert_equal 3, panel.contents.fills.size # two separators and the caret
        header, history, footer = panel.header_rect, panel.history_rect, panel.footer_rect
        assert_operator history.y, :>, header.y + header.height
        assert_operator history.y + history.height, :<, footer.y
        panel.contents.draws.each do |x, y, width, height, _|
          assert_operator x + width, :<=, panel.contents.width
          assert_operator y + height, :<=, panel.contents.height
        end
        contents = panel.contents
        clears = contents.clears
        BSMP::UI.update_chat
        assert_equal clears, contents.clears
        input.seek(0)
        BSMP::UI.update_chat
        assert_equal clears + 1, contents.clears, 'caret-only changes must redraw'
        assert panel.contents.draws.any? { |draw| draw[-1].start_with?('я😀') }
        caret = contents.fills.last.first
        assert_operator caret.x + caret.width, :<=, contents.width
        assert_operator caret.y + caret.height, :<=, contents.height
        expanded = false
        BSMP::UI.update_chat
        compact = keep(BSMP::UI.instance_variable_get(:@chat_window))
        assert panel.disposed?
        assert contents.disposed?
        assert_same skin, compact.windowskin
        refute skin.disposed?
        assert_operator compact.height, :<, panel.height
        assert_empty compact.contents.fills
        assert_same input, BSMP::Chat.input
        assert_equal 'я😀' * 100, input.text
        assert_equal 0, input.cursor
        expanded = true
        BSMP::UI.update_chat
        reopened = keep(BSMP::UI.instance_variable_get(:@chat_window))
        assert compact.disposed?
        assert_equal caret, reopened.contents.fills.last.first
        assert_same input, BSMP::Chat.input
      end
    end
  ensure
    BSMP::UI.clear_chat
  end
end
