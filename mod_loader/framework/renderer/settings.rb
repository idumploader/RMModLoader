# Persistent renderer preferences are independent of the Display menu.
$imported ||= {}
unless $imported['IDL-RendererSettings']
  $imported['IDL-RendererSettings'] = '1.0'
  module ModLoader
    # Native control has no menu or NVRAM dependency.
    module RendererControl
      class << self
        def last_error
          ModLoader.respond_to?(:parallel_renderer_last_error) ? ModLoader.parallel_renderer_last_error : ''
        end

        def renderer_available?
          ModLoader.respond_to?(:parallel_renderer_frame_mode) &&
            ModLoader.respond_to?(:parallel_renderer_current_mode) &&
            ModLoader.respond_to?(:parallel_renderer_optimization) &&
            !ModLoader.fast_render_enabled
        rescue StandardError
          false
        end

        def renderer_mode
          return 0 unless renderer_available?
          ModLoader.parallel_renderer_current_mode
        end

        def change_renderer(mode)
          return false unless renderer_available?
          # Drain before changing cache policy or replacing an active queue.
          ok = ModLoader.parallel_renderer_frame_mode(0)
          ok &&= ModLoader.parallel_renderer_optimization(2) if mode != 0
          ok &&= ModLoader.parallel_renderer_frame_mode(mode) if mode != 0
          !!ok
        end

        def memory_limit_available?
          renderer_available? &&
            ModLoader.respond_to?(:parallel_renderer_memory_limit_mib) &&
            ModLoader.respond_to?(:parallel_renderer_set_memory_limit_mib)
        end

        def memory_limit_mib
          memory_limit_available? ? ModLoader.parallel_renderer_memory_limit_mib : 256
        end

        def set_memory_limit(value)
          return false unless memory_limit_available? && value.is_a?(Integer) &&
            value >= 32 && value <= 512
          !!ModLoader.parallel_renderer_set_memory_limit_mib(value)
        end
      end
    end

    module RendererSettings
      class << self
        def settings
          ModLoader.nvram.section(:display)
        end
        def last_error; RendererControl.last_error; end

        def renderer_available?; RendererControl.renderer_available?; end

        def renderer_mode; RendererControl.renderer_mode; end

        def parallel_rendering?; [2,3].include?(renderer_mode); end
        def wait_for_frame?; parallel_rendering? ? renderer_mode == 2 : settings[:wait_for_frame] == true; end

        def change_renderer(mode); RendererControl.change_renderer(mode); end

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
          change_renderer(target)
        end

        def wait_for_frame=(enabled)
          return false if parallel_rendering? && !change_renderer(enabled ? 2 : 3)
          settings[:wait_for_frame] = !!enabled
          settings.commit
          true
        end

        def renderer_notices?; @renderer_notices == true; end
        def renderer_notices=(enabled)
          @renderer_notices = !!enabled
          settings[:renderer_notices] = @renderer_notices
          settings.commit
          RendererNotice.clear if !@renderer_notices && defined?(RendererNotice)
        end

        def memory_limit_available?; RendererControl.memory_limit_available?; end

        def memory_limit_mib; RendererControl.memory_limit_mib; end

        def save_memory_limit(value)
          ok = RendererControl.set_memory_limit(value)
          if ok
            settings[:memory_limit_mib]=value
            settings.commit
          end
          !!ok
        end

        def memory_limit_mib=(value); save_memory_limit(value); end

        def restore_memory_limit
          value=settings[:memory_limit_mib]
          return true if value.nil?
          RendererControl.set_memory_limit(value)
        end
        alias pixel_limit_mib memory_limit_mib
        alias pixel_limit_mib= memory_limit_mib=
        alias save_pixel_limit save_memory_limit
        alias restore_pixel_limit restore_memory_limit
      end
    end
    if defined?(Lifecycle)
      Lifecycle.register(:before_run, :renderer_settings, 20) do
        RendererSettings.restore_memory_limit
        RendererSettings.restore_renderer
      end
    end
  end
end
