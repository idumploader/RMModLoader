# Presentation applies immediately. HRFix resolution/map size are saved through
# the loader for the next process start; F12 does not reload native patches.
$imported ||= {}
unless $imported["IDL-ModLoaderDisplay"]
$imported["IDL-ModLoaderDisplay"] = "1.0"

# Older loader DLLs do not export the display API.
if ModLoader.respond_to?(:configure_display) && ModLoader.respond_to?(:hrfix_settings)
module ModLoader
  module Display
    RESOLUTIONS = ["640x480", "800x600", "960x720", "1024x768", "1280x720",
                   "1280x960", "1600x900", "1920x1080", "1920x1440", "2560x1440"]
    MODES = [:windowed, :borderless]
    SCALING = [:aspect, :stretch]
    MAP_SIZES = [:render, :original]

    class << self
      def settings
        @settings ||= ModLoader.nvram.section(:display,
          :mode => :windowed, :scaling => :aspect)
      end

      def mode
        MODES.include?(settings[:mode]) ? settings[:mode] : :windowed
      end

      def scaling
        SCALING.include?(settings[:scaling]) ? settings[:scaling] : :aspect
      end

      def apply(mode_value = mode, scaling_value = scaling)
        return false unless MODES.include?(mode_value) && SCALING.include?(scaling_value)
        return false unless ModLoader.configure_display(MODES.index(mode_value), 0, 0, SCALING.index(scaling_value))
        settings[:mode] = mode_value
        settings[:scaling] = scaling_value
        settings.commit
        true
      end

      def mode=(value); apply(value, scaling); end
      def scaling=(value); apply(mode, value); end
      def toggle; self.mode = mode == :windowed ? :borderless : :windowed; end

      def resolution; ModLoader.hrfix_settings(true)[0, 2].join("x"); end
      def resolutions; (RESOLUTIONS + [resolution]).uniq; end
      def map_size; ModLoader.hrfix_settings(true)[2] ? :original : :render; end
      def restart_required?; ModLoader.hrfix_settings(true) != ModLoader.hrfix_settings(false); end

      def save_render(resolution_value = resolution, map_value = map_size)
        return false unless ModLoader.hrfix_enabled && resolutions.include?(resolution_value) && MAP_SIZES.include?(map_value)
        size = resolution_value.split("x").map { |v| v.to_i }
        ModLoader.save_hrfix_settings(size[0], size[1], map_value == :original)
      end

      def resolution=(value); save_render(value, map_size); end
      def map_size=(value); save_render(resolution, value); end
      def report_save(result)
        msgbox(ModMenu.tr("Could not save display settings. Check the ModLoader log.")) unless result
      end
    end
  end

  ModMenu.category("Display", :id => :modloader_display) do |menu|
    menu.choice("Window mode",
      :description => "Borderless fills the monitor without changing its resolution. Scaling controls how the image fills the window.",
      :values => Display::MODES, :labels => ["Windowed", "Borderless fullscreen"],
      :get => proc { Display.mode }, :set => proc { |v| Display.mode = v })
    menu.choice("Scaling",
      :description => "Keep aspect ratio adds black bars where needed. Stretch fills the whole window but may distort the image. Applies to both window modes.",
      :values => Display::SCALING, :labels => ["Keep aspect ratio", "Stretch"],
      :get => proc { Display.scaling }, :set => proc { |v| Display.scaling = v })
    menu.header("Requires game restart")
    menu.choice("Render resolution",
      :description => "HRFix internal resolution. Requires HRFix and a full game restart (not F12). Higher values can improve text and high-resolution pictures, but cost performance.",
      :enabled => proc { ModLoader.hrfix_enabled }, :values => Display.resolutions,
      :get => proc { Display.resolution },
      :set => proc { |v| Display.report_save(Display.save_render(v, Display.map_size)) })
    menu.choice("Map size",
      :description => "Requires a full game restart. Match render resolution keeps normal HRFix behavior. Original 640x480 keeps the original map view and stretches the map layer to the screen; UI stays high-resolution.",
      :enabled => proc { ModLoader.hrfix_enabled },
      :values => Display::MAP_SIZES, :labels => ["Match render resolution", "Original 640x480"],
      :get => proc { Display.map_size },
      :set => proc { |v| Display.report_save(Display.save_render(Display.resolution, v)) })
  end

  Display.apply
end
end
end
