# Trade-specific adapters. The game owns item names/icons/rarity and list
# scrolling; ModMenu owns raw input capture, modal children and their lifetime.
module BSMP
  module TradeWindowAppearance
    include WindowAppearance

    def font_size; WindowTheme::SMALL_FONT_SIZE; end
    def line_height; 26; end

    def reset_font_settings(color = normal_color)
      super(color)
      contents.font.size = font_size
    end
  end

  module TradeItemDrawing
    def draw_trade_item(item, rect, count_text, enabled = true)
      reset_font_settings
      count_width = text_size(count_text).width + WindowTheme::GAP
      # BS2's draw_item_name width is the text area AFTER its icon and 2px inset.
      name_width = [rect.width - 26 - count_width, 0].max
      draw_item_name(item, rect.x, rect.y, enabled, name_width)
      # The game's rarity renderer leaves its colour active after the name.
      change_color(normal_color, enabled)
      draw_text(rect, count_text, 2)
    end
  end

  class TradeDescriptionWindow < ModMenu_DescriptionWindow
    include TradeWindowAppearance
  end

  class TradeItemList < Window_ItemList
    include TradeWindowAppearance
    include TradeItemDrawing

    def spacing; 12; end

    def include?(item)
      super && Inventory.tradeable?(item)
    end

    # Usability is unrelated to exchange: weapons and unusable items are valid.
    def enable?(item)
      Inventory.tradeable?(item) && $game_party.item_number(item) > 0
    end

    def draw_item(index)
      item = @data[index]
      draw_trade_item(item, item_rect_for_text(index), "×#{$game_party.item_number(item)}", enable?(item)) if item
    end

    def refresh
      super
      if item_max == 0
        draw_text(0, 0, contents_width, line_height, BSMP.t('bsmp.trade_empty_category'), 1)
      end
    end

    # Input is driven by the owning picker, while :trade mutes RGSS Input.
    def process_cursor_move; end
    def process_handling; end
  end

  # The tab bar is a ModMenu child and owns the native item list beneath it.
  # Only this controller reads keys, including while the list has focus.
  class TradeItemPicker < ModMenu_CommandWindow
    include TradeWindowAppearance
    attr_reader :item_window

    def initialize(&on_item)
      @on_item = on_item
      super(24, 12)
    end

    def window_width; Graphics.width - 48; end
    def visible_line_number; 1; end
    def col_max; 3; end
    def spacing; 12; end
    def alignment; 1; end

    def make_command_list
      add_command(Vocab.item, :item)
      add_command(Vocab.weapon, :weapon)
      add_command(Vocab.armor, :armor)
    end

    def attach_to(parent)
      super
      list_y = y + height + WindowTheme::GAP
      @item_window = TradeItemList.new(x, list_y, width, menu_bottom - list_y)
      @item_window.z = z + 1
      @item_window.category = current_symbol
      @item_backdrop = ModMenu_Backdrop.new(@item_window)
    end

    def update
      super
      return if disposed? || closing
      @item_window.category = current_symbol
      @item_window.active = !!(@choosing_items && active)
      @item_window.update
      @item_backdrop.update
    end

    def description_text
      item = @choosing_items && @item_window.item
      item ? TradeUI.description(item) : BSMP.t('bsmp.trade_picker_help')
    end

    def process_cursor_move
      return unless input_ready?
      if vk_pressed?(K::Q)
        switch_category(-1)
      elsif vk_pressed?(K::E)
        switch_category(1)
      elsif @choosing_items
        move_item_cursor
      end
    end

    def switch_category(direction)
      previous = index
      move_index(direction)
      @item_window.category = current_symbol
      if @choosing_items
        @choosing_items = @item_window.item_max > 0
        @item_window.select(@choosing_items ? 0 : -1)
        @item_window.active = @choosing_items
      end
      Sound.play_cursor if index != previous
    end

    def move_item_cursor
      return unless @item_window.cursor_movable?
      previous = @item_window.index
      [[ :down, K::DOWN, K::S ], [ :up, K::UP, K::W ],
       [ :left, K::LEFT, K::A ], [ :right, K::RIGHT, K::D ]].each do |direction, arrow, letter|
        @item_window.send("cursor_#{direction}", vk_pressed?(arrow, letter)) if vk_down?(arrow, letter)
      end
      @item_window.cursor_pageup if vk_pressed?(K::PRIOR)
      @item_window.cursor_pagedown if vk_pressed?(K::NEXT)
      Sound.play_cursor if @item_window.index != previous
    end

    def process_ok
      if @choosing_items
        return Sound.play_buzzer unless @item_window.current_item_enabled?
        return Sound.play_buzzer unless @on_item.call(@item_window.item)
        return Sound.play_ok if disposed?
      else
        return Sound.play_buzzer if @item_window.item_max == 0
        @choosing_items = true
        @item_window.select(0)
        @item_window.activate
        arm_input
      end
      Sound.play_ok
    end

    def request_close
      if @choosing_items
        @choosing_items = false
        @item_window.unselect
        @item_window.deactivate
        arm_input
      else
        super
      end
    end

    def dispose
      return if disposed?
      @item_backdrop.dispose if @item_backdrop
      @item_window.dispose if @item_window && !@item_window.disposed?
      super
    end
  end
end
