# Shared BSMP presentation. RGSS still owns window rendering, contents, opening,
# clipping and disposal; feature windows only draw their own data.
module BSMP
  module WindowTheme
    PADDING = 6
    GAP = 6
    SCREEN_MARGIN = 12
    SMALL_FONT_SIZE = 18
    BACK_OPACITY = { :panel => 232, :overlay => 192 }
    BACKGROUND = Color.new(12, 23, 40, 255)
    BORDER = Color.new(48, 65, 86, 255)
    BORDER_LIGHT = Color.new(102, 128, 157, 255)
    TEXT = Color.new(235, 240, 246, 255)
    MUTED = Color.new(166, 183, 204, 255)
    CHAT_CARET = Color.new(190, 200, 215, 255)
    ACCENT = Color.new(144, 190, 234, 255)
    SUCCESS = Color.new(120, 220, 140, 255)
    WARNING = Color.new(255, 205, 112, 255)
    ERROR = Color.new(245, 112, 104, 255)
    GAUGE_BACK = Color.new(43, 59, 78, 255)
    VOTE_HIGHLIGHT = Color.new(48, 180, 96, 144)

    # One shared bitmap, owned by the theme. Windows borrow it, just like
    # Cache.system; disposing one must not break the others. F12 disposes native
    # graphics while this module survives, so rebuild an invalidated skin lazily.
    # Keep the game's palette/cursor/arrows, replacing only backdrop and frame.
    def self.windowskin
      @windowskin = build_windowskin if !@windowskin || @windowskin.disposed?
      @windowskin
    end

    def self.build_windowskin
      source = Cache.system('Window')
      skin = source.clone
      skin.clear_rect(0, 0, 64, 128)
      skin.fill_rect(0, 0, 64, 64, BACKGROUND)
      skin.fill_rect(64, 0, 64, 64, BORDER)
      skin.fill_rect(65, 1, 62, 62, BORDER_LIGHT)
      skin.clear_rect(66, 2, 60, 60)
      skin.blt(80, 16, source, Rect.new(80, 16, 32, 32))
      skin
    end
  end

  # Presentation can also be applied to native selectable windows, preserving
  # their own inheritance, item handling and scrolling.
  module WindowAppearance
    def initialize(*args)
      super
      change_window_skin
      self.back_opacity = WindowTheme::BACK_OPACITY.fetch(window_style)
    end

    def window_style; :panel; end
    def standard_padding; WindowTheme::PADDING; end
    def font_size; Font.default_size; end
    def normal_color; WindowTheme::TEXT; end

    # BS2's font is larger than RGSS's fixed 24px row. Measure rows consistently,
    # including before contents exists and after a window has been resized.
    def line_height; [super, font_size + 8].max; end

    def create_contents
      super
      contents.font.size = font_size
      change_color(normal_color)
    end

    def update_tone
      tone.set(0, 0, 0, 0)
    end

    # BS2 calls this on every Window_Base when its game skin changes (script 254).
    # Keep that hook local to BSMP so its panels retain their own appearance.
    def change_window_skin
      self.windowskin = WindowTheme.windowskin
    end
  end

  # Placement only: each feature still owns its windows and their lifetime.
  # Keep insertion order so changing a caption does not reorder active waits.
  module PopupLayout
    Z = 1000

    def self.register(window)
      @windows ||= []
      @windows << window unless @windows.include?(window)
      refresh
    end

    def self.remove(window)
      refresh if @windows && @windows.delete(window)
    end

    def self.update
      refresh if @screen_width != Graphics.width || @screen_height != Graphics.height
    end

    def self.refresh
      @screen_width, @screen_height = Graphics.width, Graphics.height
      return unless @windows
      # RGSS can dispose native windows directly during F12.
      @windows.delete_if { |window| window.disposed? }
      y = WindowTheme::SCREEN_MARGIN
      @windows.each do |window|
        next unless window.visible && window.openness > 0
        window.x = (@screen_width - window.width) / 2
        window.y = y
        y += window.height + WindowTheme::GAP
      end
    end
  end

  class Window < Window_Base
    include WindowAppearance
    Z = 188

    def initialize(width = window_width, height = window_height)
      super(Graphics.width - width - WindowTheme::SCREEN_MARGIN, 0, width, height)
      self.z = Z
    end

    def window_width; Graphics.width / 2; end
    def window_height; fitting_height(1); end

    def resize_to(width, height)
      return if self.width == width && self.height == height
      self.width, self.height = width, height
      create_contents
      PopupLayout.refresh if @popup
    end

    # Opt in only for passive notices/waits, not panels or contextual counters.
    def place_popup
      @popup = true
      self.z = [z, PopupLayout::Z].max
      PopupLayout.register(self)
      self
    end

    def visible=(value)
      changed = @popup && visible != value
      super
      PopupLayout.refresh if changed
    end

    def openness=(value)
      was_closed = @popup && openness == 0
      super
      PopupLayout.refresh if @popup && was_closed != (openness == 0)
    end

    def update
      super
      PopupLayout.update if @popup
    end

    def dispose
      PopupLayout.remove(self) if @popup
      @popup = false
      super
    end

    def recenter
      self.x = (Graphics.width - width) / 2
      self.y = (Graphics.height - height) / 2
    end

    # Use rendered frames: several network pumps in one frame must not speed up
    # the animation. Reserve all three dots, including before a Cancel hint.
    def waiting_phase
      Graphics.frame_count / [Graphics.frame_rate / 3, 1].max % 3 + 1
    end

    def waiting_caption(text)
      text = text.sub("\u2026", '...')
      text.include?('...') ? text : text + '...'
    end

    def draw_waiting_text(x, y, width, height, text, phase, align = 0)
      before, after = waiting_caption(text).split('...', 2)
      parts = [before, '...', after.to_s]
      widths = parts.map { |part| text_size(part).width }
      total = widths.inject(0, :+)
      scale = [width.to_f / [total, 1].max, 1.0].min
      widths = widths.map { |part_width| (part_width * scale).floor }
      x += (width - widths.inject(0, :+)) / 2 if align == 1
      parts[1] = '.' * phase
      parts.each_with_index do |part, index|
        draw_text(x, y, widths[index], height, part, 0) unless part.empty?
        x += widths[index]
      end
    end

    def place_near(owner)
      self.x = [[owner.x + owner.width - width, 0].max, Graphics.width - width].min
      target_y = owner.y >= height ? owner.y - height : owner.y + owner.height
      self.y = [[target_y, 0].max, Graphics.height - height].min
      self.z = owner.z + 1
    end
  end

  # A measured one-line label, shared by story, synchronization and access waits.
  class CaptionWindow < Window
    attr_reader :caption

    def initialize(caption = '', waiting = false)
      super(64, fitting_height(1))
      refresh_caption(caption, waiting)
    end

    def window_style; :overlay; end

    def update
      super
      refresh_caption(@caption, true) if @waiting
    end

    def refresh_caption(caption, waiting = false)
      phase = waiting ? waiting_phase : nil
      return if caption == @caption && waiting == @waiting && phase == @waiting_phase
      @caption, @waiting, @waiting_phase = caption, waiting, phase
      measured = waiting ? waiting_caption(caption) : caption
      target_width = [text_size(measured).width + standard_padding * 2 + WindowTheme::GAP * 2, Graphics.width].min
      resize_to(target_width, fitting_height(1))
      contents.clear
      if waiting
        draw_waiting_text(0, 0, contents_width, line_height, caption, phase, 1)
      else
        draw_text(0, 0, contents_width, line_height, caption, 1)
      end
    end
  end
end
