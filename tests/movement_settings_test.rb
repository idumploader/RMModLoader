require_relative 'support/modmenu_rgss'

class Scene_Map < Scene_Base; end
module ModLoader
  class << self
    attr_accessor :movement_mode, :action_mode, :custom_controls
    def controls_change_enabled; !!custom_controls; end
    def action_keys(mode); self.action_mode = mode; end
    def movement_keys(mode); self.movement_mode = mode; end
  end
end
module Input
  def self.update; ModLoader.movement_mode; end
end
ORIGINAL_MOVEMENT_TEST_INPUT = Input.method(:update)
load File.expand_path('../mod_loader/framework/input/movement.rb', __dir__)

class MovementSettingsTest < Minitest::Test
  M = ModLoader::MovementSettings
  def setup
    ModLoader::ModMenu.section.clear
    ModLoader.custom_controls = true
  end

  def item(id)
    ModLoader::ModMenu.items_for('General').find { |i| i.identifier == id }
  end

  def test_defaults_follow_controls_change
    M.apply
    assert_equal [2, 2], [ModLoader.movement_mode, ModLoader.action_mode]
    ModLoader.custom_controls = false
    M.apply
    assert_equal [1, 1], [ModLoader.movement_mode, ModLoader.action_mode]
  end

  def test_choices_are_independent_and_never_cycle_to_disabled
    movement, actions = item(:movement_mode), item(:action_keys)
    assert_equal [1, 2, 3], movement.send(:values)
    assert_equal [1, 2, 3], actions.send(:values)
    [1, 2, 3].each do |m|
      [1, 2, 3].each do |a|
        movement.value = m
        actions.value = a
        assert_equal [m, a], [ModLoader.movement_mode, ModLoader.action_mode]
        ModLoader.movement_mode = ModLoader.action_mode = -1
        M.apply
        assert_equal [m, a], [ModLoader.movement_mode, ModLoader.action_mode]
      end
    end
  end

  def test_old_toggle_migration_and_invalid_saved_values
    values = ModLoader::ModMenu.section
    [[true, false, 1], [false, true, 2], [true, true, 3], [false, false, 2]].each do |arrows, wasd, mode|
      values['movement.arrows'], values['movement.wasd'] = arrows, wasd
      assert_equal mode, M.movement_mode
    end
    values['movement.mode'] = 3
    assert_equal 3, M.movement_mode
    values['movement.mode'] = values['movement.actions'] = 0
    assert_equal 2, M.movement_mode
    assert_equal 2, M.action_mode
  end

  def test_input_is_untouched
    assert_equal ORIGINAL_MOVEMENT_TEST_INPUT, Input.method(:update)
  end

  def test_old_dll_disables_action_setting
    ModLoader.singleton_class.alias_method :saved_action_keys, :action_keys
    ModLoader.singleton_class.remove_method :action_keys
    refute item(:action_keys).selectable?
    assert item(:movement_mode).selectable?
    M.apply
  ensure
    ModLoader.singleton_class.alias_method :action_keys, :saved_action_keys
    ModLoader.singleton_class.remove_method :saved_action_keys
  end
end
