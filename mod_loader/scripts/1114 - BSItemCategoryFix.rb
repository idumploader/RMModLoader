# Apply after the game's final Window_ItemCategory class has been loaded.
# Reuse the BS menu scale, including its slightly smaller category text.
# Including an existing module again is harmless on editions where 456 survives.
if defined?(BSResolutionFix) && BSResolutionFix.respond_to?(:category_scale) &&
    defined?(Window_ItemCategory) &&
    ModLoader.hrfix_enabled
  # Older 456 scripts defined these directly on a class subsequently replaced
  # by the game. Supply the mixin there, reuse it on updated installations.
  unless defined?(BSResolutionFix::CategoryMetrics)
    module BSResolutionFix::CategoryMetrics
      def line_height; (super * BSResolutionFix.category_scale).round; end
      def standard_padding; (super * BSResolutionFix.category_scale).round; end
      def reset_font_settings(*args)
        super(*args)
        contents.font.size = (contents.font.size * BSResolutionFix.category_scale).round
      end
      def create_contents
        super
        reset_font_settings
      end
    end
  end
  Window_ItemCategory.send(:include, BSResolutionFix::CategoryMetrics)
end
