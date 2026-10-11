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

      def renderer_available?
        ModLoader.respond_to?(:render_snapshot_probe_frame_mode) &&
          ModLoader.respond_to?(:render_snapshot_probe_frame_status) &&
          ModLoader.respond_to?(:render_snapshot_probe_optimization) &&
          !ModLoader.fast_render_enabled
      rescue StandardError
        false
      end

      def renderer_mode
        return 0 unless renderer_available?
        ModLoader.render_snapshot_probe_frame_status[/"mode"\s*:\s*(\d+)/, 1].to_i
      end

      def parallel_rendering?; [2,3].include?(renderer_mode); end
      def wait_for_frame?; parallel_rendering? ? renderer_mode == 2 : settings[:wait_for_frame] == true; end

      def renderer_description
        if renderer_available?
          status = ModLoader.render_snapshot_probe_frame_status
          error = status[/"error"\s*:\s*"([^"\\]*)"/, 1]
          if error && !error.empty?
            label = renderer_mode == 0 ? "Renderer stopped: " : "Original renderer temporarily active: "
            return ModMenu.tr(label) + error
          end
        end
        ModMenu.tr("Applies immediately and is saved for the next launch or F12 reset. Off restores the original renderer. May add visual delay. Requires fast_render to be off at startup.")
      end

      def change_renderer(mode, notify = true)
        return false unless renderer_available?
        # Drain before changing cache policy or replacing an active queue.
        ok = ModLoader.render_snapshot_probe_frame_mode(0)
        ok &&= ModLoader.render_snapshot_probe_optimization(2) if mode != 0
        ok &&= ModLoader.render_snapshot_probe_frame_mode(mode) if mode != 0
        msgbox(ModMenu.tr("Could not change the renderer. Check the ModLoader log.")) if !ok && notify
        !!ok
      end

      def parallel_rendering=(enabled)
        ok=change_renderer(enabled ? (wait_for_frame? ? 2 : 3) : 0)
        if ok
          settings[:parallel_rendering]=!!enabled
          settings.commit
        end
        ok
      end

      def restore_renderer
        return true unless settings[:parallel_rendering] == true
        target=settings[:wait_for_frame] == true ? 2 : 3
        return true if renderer_mode == target
        change_renderer(target, false)
      end

      def wait_for_frame=(enabled)
        return false if parallel_rendering? && !change_renderer(enabled ? 2 : 3)
        settings[:wait_for_frame] = !!enabled
        settings.commit
        true
      end

      def pixel_limit_available?
        renderer_available? &&
          ModLoader.respond_to?(:render_snapshot_probe_pixel_limit_mib) &&
          ModLoader.respond_to?(:render_snapshot_probe_set_pixel_limit_mib)
      end

      def pixel_limit_mib
        pixel_limit_available? ? ModLoader.render_snapshot_probe_pixel_limit_mib : 128
      end

      def save_pixel_limit(value, notify = false)
        return false unless pixel_limit_available? && value.is_a?(Integer) &&
          value >= 32 && value <= 256
        ok=ModLoader.render_snapshot_probe_set_pixel_limit_mib(value)
        if ok
          settings[:pixel_limit_mib]=value
          settings.commit
        elsif notify
          msgbox(ModMenu.tr("Could not change the snapshot limit. Check the ModLoader log."))
        end
        !!ok
      end

      def pixel_limit_mib=(value); save_pixel_limit(value, true); end

      def restore_pixel_limit
        value=settings[:pixel_limit_mib]
        return true if value.nil?
        return false unless pixel_limit_available? && value.is_a?(Integer) &&
          value >= 32 && value <= 256
        !!ModLoader.render_snapshot_probe_set_pixel_limit_mib(value)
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
    menu.header("Rendering")
    menu.toggle("Parallel rendering",
      :description => proc { Display.renderer_description },
      :enabled => proc { Display.renderer_available? },
      :get => proc { Display.parallel_rendering? }, :set => proc { |v| Display.parallel_rendering = v })
    menu.toggle("Wait for new frame",
      :description => "Off keeps the game updating and repeats the last image when rendering is late. On waits for each new image and can slow game updates. Applies immediately.",
      :enabled => proc { Display.renderer_available? && Display.parallel_rendering? },
      :get => proc { Display.wait_for_frame? }, :set => proc { |v| Display.wait_for_frame = v })
    menu.slider("Snapshot limit",
      :description => "Maximum source pixels copied into one frame snapshot. 128 MiB by default. Higher values may help during scene transitions but use more memory. Applies now and is saved for the next launch.",
      :enabled => proc { Display.pixel_limit_available? },
      :min => 32, :max => 256, :step => 16,
      :format => proc { |v| "#{v} MiB" },
      :get => proc { Display.pixel_limit_mib }, :set => proc { |v| Display.pixel_limit_mib = v })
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
  Display.restore_pixel_limit
  Display.restore_renderer
end
end
end
