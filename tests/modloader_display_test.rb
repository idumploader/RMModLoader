require_relative 'support/modmenu_rgss'

module ModLoader
  class << self
    attr_accessor :display_calls, :display_accepted, :render_accepted, :render_active, :render_pending, :hrfix_on
    def configure_display(*args)
      (@display_calls ||= []) << args
      @display_accepted != false
    end
    def hrfix_enabled; @hrfix_on != false; end
    def hrfix_settings(pending)
      (pending ? (@render_pending ||= [1500, 840, false]) : (@render_active ||= [1500, 840, false])).dup
    end
    def save_hrfix_settings(*args)
      return false if @render_accepted == false
      @render_pending = args
      true
    end
  end
end
load File.expand_path('../mod_loader/scripts/13 - ModLoaderDisplay.rb', __dir__)

class ModLoaderDisplayTest < Minitest::Test
  def setup
    ModLoader.display_calls = []
    ModLoader.display_accepted = ModLoader.render_accepted = ModLoader.hrfix_on = true
    ModLoader.render_active = [1500, 840, false]
    ModLoader.render_pending = [1500, 840, false]
    ModLoader::Display.settings[:mode] = :windowed
    ModLoader::Display.settings[:scaling] = :aspect
  end

  def item(label)
    ModLoader::ModMenu.items_for('Display').find { |entry| entry.label == label }
  end

  def test_render_menu_only_saves_for_restart_including_custom_startup_size
    assert_includes item('Render resolution').instance_variable_get(:@opts)[:values], '1500x840'
    item('Render resolution').value = '1920x1080'
    item('Map size').value = :original
    assert_equal [1920, 1080, true], ModLoader.render_pending
    assert_equal [1500, 840, false], ModLoader.render_active
    assert_empty ModLoader.display_calls
    assert ModLoader::Display.restart_required?
    ModLoader.render_active = ModLoader.render_pending.dup # next process start
    refute ModLoader::Display.restart_required?
  end

  def test_default_map_behavior_and_disabled_hrfix
    assert_equal :render, ModLoader::Display.map_size
    ModLoader.hrfix_on = false
    refute item('Render resolution').selectable?
    refute item('Map size').selectable?
    refute ModLoader::Display.save_render('800x600', :original)
    assert_equal [1500, 840, false], ModLoader.render_pending
  end

  def test_optional_ruby_toggle_and_scaling_do_not_change_render_preferences
    item('Scaling').value = :stretch
    item('Window mode').value = :borderless
    assert_equal [1, 0, 0, 1], ModLoader.display_calls.last
    assert_equal [1500, 840, false], ModLoader.render_pending
    refute ModLoader::Hotkeys.instance_variable_get(:@actions).key?(:display)
    ModLoader::Display.toggle
    assert_equal [0, 0, 0, 1], ModLoader.display_calls.last
  end

  def test_invalid_or_missing_presentation_settings_use_defaults
    ModLoader::Display.settings[:mode] = :obsolete
    ModLoader::Display.settings.delete(:scaling)
    # The old window-resolution preference must not overwrite HRFix's config.
    ModLoader::Display.settings[:resolution] = '800x600'
    assert ModLoader::Display.apply
    assert_equal [0, 0, 0, 0], ModLoader.display_calls.last
    assert_equal '1500x840', ModLoader::Display.resolution
  end

  def test_failed_saves_and_invalid_values_preserve_pending_configuration
    refute ModLoader::Display.save_render('99999x99999', :render)
    refute ModLoader::Display.save_render('800x600', :unknown)
    ModLoader.render_accepted = false
    refute ModLoader::Display.save_render('800x600', :original)
    assert_equal [1500, 840, false], ModLoader.render_pending
    refute ModLoader::Display.restart_required?
    refute ModLoader::Display.apply(:exclusive, :stretch)
    ModLoader.display_accepted = false
    refute ModLoader::Display.apply(:borderless, :stretch)
    assert_equal :windowed, ModLoader::Display.mode
  end

  def test_reload_keeps_pending_native_preferences_and_presentation
    ModLoader::Display.save_render('1024x768', :original)
    ModLoader::Display.apply(:borderless, :stretch)
    ModLoader::Display.instance_variable_set(:@settings, nil)
    ModLoader::Display.apply
    assert_equal [1, 0, 0, 1], ModLoader.display_calls.last
    assert_equal '1024x768', ModLoader::Display.resolution
    assert_equal :original, ModLoader::Display.map_size
    assert ModLoader::Display.restart_required?
  end
end
