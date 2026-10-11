# Snapshot diagnostics for the parallel renderer; fast_render must be off.
# Captures a viewport or the Screen; explicit APIs can also run the worker.
# Call after Graphics.update has prepared native sprite geometry.
#
#   probe = ModLoader::RenderSnapshotProbe
#   probe.capture(viewport)
#   probe.draw(destination_bitmap) # can run after originals have been disposed
#   puts probe.status             # JSON: sizes, timings, last native error
#   probe.clear

$imported ||= {}
unless $imported["IDL-RenderSnapshotProbe"]
$imported["IDL-RenderSnapshotProbe"] = "1.0"

module ModLoader
  module RenderSnapshotProbe
    class << self
      def available?
        ModLoader.respond_to?(:render_snapshot_probe_capture)
      end

      def capture(viewport)
        require_available
        # Discard first: validation failure must not leave an older snapshot
        # available under the mistaken assumption that this capture succeeded.
        clear
        validate(viewport, ::Viewport)
        check(ModLoader.render_snapshot_probe_capture(viewport))
      end

      # Capture the complete native Screen tree in its existing draw order.
      def capture_frame
        require_available
        clear
        check(ModLoader.render_snapshot_probe_capture(nil))
      end

      def submit_frame(template, repeats = 1)
        require_available
        validate(template, ::Bitmap)
        raise ArgumentError, "Expected Integer repeats in 1..10000" unless repeats.is_a?(Integer) && repeats >= 1 && repeats <= 10000
        check(ModLoader.render_snapshot_probe_submit(nil, template, repeats))
      end

      def reference_frame(bitmap)
        require_available
        validate(bitmap, ::Bitmap)
        check(ModLoader.render_snapshot_probe_reference(nil, bitmap))
      end

      def draw(bitmap)
        require_available
        validate(bitmap, ::Bitmap)
        check(ModLoader.render_snapshot_probe_draw(bitmap))
      end

      # Copies the template pixels; no Ruby object is retained by the worker.
      # Repeats are for stress testing, with the template restored each time.
      def start(template, repeats = 1)
        require_available
        validate(template, ::Bitmap)
        raise ArgumentError, "Expected Integer repeats in 1..10000" unless repeats.is_a?(Integer) && repeats >= 1 && repeats <= 10000
        check(ModLoader.render_snapshot_probe_start(template, repeats))
      end

      # Wait, then copy the finished pixels into an equally sized Bitmap.
      def collect(bitmap)
        require_available
        validate(bitmap, ::Bitmap)
        check(ModLoader.render_snapshot_probe_collect(bitmap))
      end

      # Capture and enqueue without clearing earlier frames. At most two results
      # can be outstanding; collect returns them in submission order.
      def submit(viewport, template, repeats = 1)
        require_available
        validate(viewport, ::Viewport)
        validate(template, ::Bitmap)
        raise ArgumentError, "Expected Integer repeats in 1..10000" unless repeats.is_a?(Integer) && repeats >= 1 && repeats <= 10000
        check(ModLoader.render_snapshot_probe_submit(viewport, template, repeats))
      end

      # Reference uses the same native walker on the live subtree, for pixel
      # comparison. Neither operation clears the destination: supply a fresh or
      # cleared Bitmap when comparing transparent sprites.
      def reference(viewport, bitmap)
        require_available
        validate(viewport, ::Viewport)
        validate(bitmap, ::Bitmap)
        check(ModLoader.render_snapshot_probe_reference(viewport, bitmap))
      end

      def clear
        require_available
        check(ModLoader.render_snapshot_probe_clear)
      end

      def status
        require_available
        ModLoader.render_snapshot_probe_status
      end

      # Source pixels allowed in one snapshot. Default: 128 MiB; saved via Display.
      def pixel_limit_mib
        require_available
        ModLoader.render_snapshot_probe_pixel_limit_mib
      end

      def pixel_limit_mib=(value)
        require_available
        raise ArgumentError, "Expected Integer limit in 32..256 MiB" unless
          value.is_a?(Integer) && value >= 32 && value <= 256
        if defined?(ModLoader::Display) && ModLoader::Display.respond_to?(:save_pixel_limit)
          check(ModLoader::Display.save_pixel_limit(value))
        else
          check(ModLoader.render_snapshot_probe_set_pixel_limit_mib(value))
        end
      end

      # Explicit experiment modes: baseline, cached sources, cached + pooled targets.
      # Switching requires an empty queue and resets the cache/counters.
      def optimization(mode)
        require_available
        raise ArgumentError, "Expected Integer mode in 0..2" unless mode.is_a?(Integer) && mode >= 0 && mode <= 2
        check(ModLoader.render_snapshot_probe_optimization(mode))
      end

      # Call after extensions that write pixel memory outside standard Bitmap APIs.
      def invalidate(bitmap)
        require_available
        validate(bitmap, ::Bitmap)
        check(ModLoader.render_snapshot_probe_invalidate(bitmap))
      end

      private

      def require_available
        raise "Parallel rendering is unavailable; check fast_render and the x86 DLL" unless available?
      end

      def validate(object, klass)
        raise ArgumentError, "Expected an exact #{klass} instance" unless object.instance_of?(klass)
        raise ArgumentError, "#{klass} is disposed" if object.disposed?
      end

      def check(result)
        raise "Render snapshot probe failed: #{status}" unless result
        true
      end
    end
  end
end

# A scene transition must not display a queued image of the previous scene.
# Waiting is restricted to these explicit transition boundaries.
if defined?(::Graphics) && ModLoader.respond_to?(:render_snapshot_probe_frame_barrier)
  class << ::Graphics
    alias_method :snapshot_original_freeze, :freeze
    alias_method :snapshot_original_transition, :transition
    def freeze(*args)
      ModLoader.render_snapshot_probe_frame_barrier
      snapshot_original_freeze(*args)
    end
    def transition(*args)
      ModLoader.render_snapshot_probe_frame_barrier
      snapshot_original_transition(*args)
    end
  end
end

end
