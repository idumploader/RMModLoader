# Menu and persistence only. Keyboard routing is implemented in the native hook.
$imported ||= {}
unless $imported['ModLoader-MovementSettings']
  $imported['ModLoader-MovementSettings'] = true

  module ModLoader
    module MovementSettings
      MODES = [1, 2, 3]
      def self.available?; ModLoader.respond_to?(:movement_keys); end
      def self.actions_available?; ModLoader.respond_to?(:action_keys); end
      def self.default_mode; ModLoader.controls_change_enabled ? 2 : 1; end

      def self.movement_mode
        values = ModMenu.section
        saved = values['movement.mode']
        return saved if MODES.include?(saved)
        # Preserve the previous toggles, but recover from both being disabled.
        return default_mode unless values.key?('movement.arrows') || values.key?('movement.wasd')
        arrows = values.key?('movement.arrows') ? values['movement.arrows'] == true : default_mode == 1
        wasd = values.key?('movement.wasd') ? values['movement.wasd'] == true : default_mode == 2
        mode = (arrows ? 1 : 0) | (wasd ? 2 : 0)
        mode == 0 ? default_mode : mode
      end

      def self.action_mode
        saved = ModMenu.section['movement.actions']
        MODES.include?(saved) ? saved : default_mode
      end

      def self.apply
        ModLoader.movement_keys(movement_mode) if available?
        ModLoader.action_keys(action_mode) if actions_available?
      end
    end

    ModMenu.category(ModMenu::DEFAULT_CATEGORY, :id => :movement_settings) do |menu|
      menu.header('Controls')
      menu.choice('Movement', :id => :movement_mode, :key => 'movement.mode',
        :values => MovementSettings::MODES, :labels => ['Arrows', 'WASD', 'Arrows + WASD'],
        :get => proc { MovementSettings.movement_mode },
        :enabled => proc { MovementSettings.available? },
        :on_change => proc { |_value| MovementSettings.apply },
        :description => 'Keys for movement and selection in dialogues and menus. Applies immediately and is saved.')
      menu.choice('Action buttons', :id => :action_keys, :key => 'movement.actions',
        :values => MovementSettings::MODES, :labels => ['Z / X', 'Space / Q', 'Both pairs'],
        :get => proc { MovementSettings.action_mode },
        :enabled => proc { MovementSettings.actions_available? },
        :on_change => proc { |_value| MovementSettings.apply },
        :description => 'Confirm / cancel keys. Enter and Esc remain available. Applies immediately and is saved.')
    end
  end

  ModLoader::MovementSettings.apply
  if defined?(ModLoader::Lifecycle)
    ModLoader::Lifecycle.register(:before_run, :movement_settings, 10) do
      ModLoader::MovementSettings.apply
    end
  end
end
