# Trade uses ModMenu's input/navigation/child ownership. Scene_Map owns the root
# and passive notices; network handlers never open windows or change scenes.
module BSMP
  module TradeUI
    def self.name(peer)
      player = Runtime.players[peer]
      name = player && player.nickname.to_s
      name && !name.empty? ? name : peer.to_s
    end

    def self.description(item)
      text = item.description.to_s
      if item.is_a?(RPG::Weapon) || item.is_a?(RPG::Armor)
        stats = item.params.each_with_index.map do |value, index|
          value == 0 ? nil : "#{Vocab.param(index)} #{value > 0 ? '+' : ''}#{value}"
        end.compact
        text += "\n" + stats.join('   ') unless stats.empty?
      end
      text
    end

    def self.modal?
      Trade.view && !Trade.incoming? && !Trade.reservation_disconnected?
    end

    def self.notice_text
      if Trade.reservation_disconnected?
        BSMP.t('bsmp.trade_recovery')
      elsif Trade.incoming?
        BSMP.t('bsmp.trade_invitation') % name(Trade.partner)
      elsif Trade.notice
        BSMP.t("bsmp.trade_result_#{Trade.notice}")
      end
    end
  end

  class TradeHeader < Window
    def font_size; WindowTheme::SMALL_FONT_SIZE; end
    def initialize(width)
      super(width, fitting_height(2))
    end

    def refresh
      contents.clear
      view = Trade.view
      return unless view
      change_color(normal_color)
      draw_text(0, 0, contents_width, line_height,
        BSMP.t('bsmp.trade_title') % TradeUI.name(Trade.partner), 1)
      index = Trade.local_index || 0
      2.times do |side|
        peer_index = side == 0 ? index : 1 - index
        ready = !Trade.offer_pending? && (view[:ready] & (1 << peer_index)) != 0
        change_color(ready ? WindowTheme::SUCCESS : normal_color)
        key = side == 0 ? 'give' : 'receive'
        status = BSMP.t(ready ? 'bsmp.trade_confirmed' : 'bsmp.trade_not_confirmed')
        text = "#{BSMP.t('bsmp.trade_' + key)} — #{status}"
        draw_text(side * contents_width / 2, line_height, contents_width / 2, line_height, text, 1)
      end
      contents.fill_rect(contents_width / 2 - 1, line_height, 2, line_height, WindowTheme::BORDER_LIGHT)
    end
  end

  class TradeWindow < ModMenu_CommandWindow
    include TradeWindowAppearance
    include TradeItemDrawing

    def initialize
      super(12, 12)
      self.z = 2100
      @header = TradeHeader.new(width)
      @header.x, @header.y, @header.z = x, y, z
      self.y += @header.height + 6
      @description = TradeDescriptionWindow.new(x, y + height + 6, width)
      @description.z = z
      select_first_enabled
      refresh_view
    end

    def window_width; Graphics.width - 24; end
    def col_max; 2; end
    def spacing; 12; end
    def visible_line_number; Trade::MAX_ITEMS + 2; end
    def menu_bottom; @description ? @description.y - 6 : Graphics.height - 114; end

    def make_command_list
      view = Trade.view
      return unless view
      editable = view[:phase] == 'active'
      offers = [Trade.editable_offer, Trade.other_offer]
      Trade::MAX_ITEMS.times do |row|
        2.times do |side|
          entry = offers[side][row]
          item = entry && Inventory.item(entry[0], entry[1])
          label = item ? item.name : '—'
          add_command(label, side == 0 ? :edit : :inspect, !!item && editable, item)
        end
      end
      add_command(BSMP.t('bsmp.trade_add'), :add, editable && offers[0].size < Trade::MAX_ITEMS)
      add_command('', :empty, false)
      phase = view[:phase]
      key = phase == 'invited' ? 'waiting' : phase == 'preparing' ? 'finishing' : 'confirm'
      confirmed = Trade.local_index && (view[:ready] & (1 << Trade.local_index)) != 0
      add_command(BSMP.t('bsmp.trade_' + key), :confirm,
        editable && !Trade.offer_pending? && !confirmed && offers.any? { |items| !items.empty? })
      add_command(BSMP.t('bsmp.menu_cancel'), :cancel, !Trade.reservation)
    end

    def draw_item(index)
      item = @list[index][:ext]
      if item
        own = index % 2 == 0
        offer = own ? Trade.editable_offer : Trade.other_offer
        count = offer[index / 2][2]
        draw_trade_item(item, item_rect_for_text(index), own ? "<#{count}>" : "×#{count}")
      else
        reset_font_settings
        super
      end
    end

    def refresh
      super
      contents.fill_rect(contents_width / 2 - 1, 0, 2,
        Trade::MAX_ITEMS * line_height, WindowTheme::BORDER_LIGHT)
    end

    def refresh_view
      return unless Trade.view
      key = [Trade::Message.encode(Trade.view.merge(:op => 'state')),
        Trade::Message.offer_text(Trade.editable_offer), Trade.offer_pending?, ModLoader::ModMenu.language]
      return if key == @view_key
      @view_key = key
      close_child if child_window && Trade.view[:phase] != 'active'
      old_index = index
      refresh
      command_enabled?(old_index) ? select(old_index) : select_first_enabled
      @header.refresh
    end

    def update
      return unless Trade.view
      refresh_view
      super
      @header.update
      @description.z = focused_window.z + 2
      @description.set(focused_window.description_text)
      @description.update
    end

    def description_text
      return BSMP.t('bsmp.trade_help') unless current_ext
      key = current_symbol == :edit ? 'bsmp.trade_item_help' : 'bsmp.trade_partner_item_help'
      BSMP.t(key) + "\n" + TradeUI.description(current_ext)
    end

    def process_cursor_move
      return unless input_ready? && cursor_movable?
      previous = index
      move_index(2) if vk_down?(K::DOWN, K::S)
      move_index(-2) if vk_down?(K::UP, K::W)
      select_side(0) if vk_pressed?(K::Q)
      select_side(1) if vk_pressed?(K::E)
      Sound.play_cursor if index != previous
    end

    def select_side(side)
      return if index % 2 == side
      rows = (0...item_max).select { |i| i % 2 == side && command_enabled?(i) }
      target = rows.min_by { |i| (i / 2 - index / 2).abs }
      select(target) if target
    end

    def process_handling
      return unless input_ready?
      if current_symbol == :edit && current_item_enabled? && vk_down?(K::A, K::D)
        row = Trade.editable_offer[index / 2]
        count = row[2] + (vk_down?(K::D) ? 1 : -1)
        changed = count >= 1 && Trade.set_item(current_ext, count)
        changed ? Sound.play_cursor : Sound.play_buzzer
      else
        super
      end
    end

    def process_ok
      return Sound.play_buzzer unless current_item_enabled?
      case current_symbol
      when :add then open_inventory
      when :edit then Trade.set_item(current_ext, 0)
      when :confirm then Trade.confirm
      when :cancel then request_close
      end
      Sound.play_ok
    end

    def request_close
      Trade.cancel ? Sound.play_cancel : Sound.play_buzzer
    end

    def open_inventory
      open_child(TradeItemPicker.new do |item|
        row = Trade.editable_offer.find { |entry| entry[0, 2] == Inventory.identity(item) }
        changed = Trade.set_item(item, row ? row[2] + 1 : 1)
        if changed
          close_child
          refresh_view
          position = Trade.editable_offer.index { |entry| entry[0, 2] == Inventory.identity(item) }
          select(position * 2) if position
        end
        changed
      end)
    end

    def dispose
      @header.dispose if @header && !@header.disposed?
      @description.dispose if @description && !@description.disposed?
      super
    end
  end
end

class Scene_Map
  alias bsmp_trade_map_update update
  def update
    if @bsmp_trade_window
      # A local trade suspends map simulation, including parallel events; the
      # network still runs through Runtime, and other players keep playing.
      update_basic
      BSMP::Runtime.update
    else
      bsmp_trade_map_update
    end
    bsmp_update_trade_ui
  end

  def bsmp_update_trade_ui
    if BSMP::TradeUI.modal? && BSMP::Trade.available_here?
      if !@bsmp_trade_window && ModLoader::InputCapture.acquire(:trade)
        @bsmp_trade_window = BSMP::TradeWindow.new
      end
    else
      bsmp_dispose_trade_window
    end
    text = BSMP::TradeUI.notice_text
    if text != @bsmp_trade_notice_text
      if text
        @bsmp_trade_notice ||= BSMP::CaptionWindow.new.place_popup
        @bsmp_trade_notice.refresh_caption(text)
        @bsmp_trade_notice.z = 1900
      else
        @bsmp_trade_notice.dispose if @bsmp_trade_notice
        @bsmp_trade_notice = nil
      end
      @bsmp_trade_notice_text = text
    end
    @bsmp_trade_notice.visible = !ModLoader::ModMenu.active? if @bsmp_trade_notice
  end

  def bsmp_dispose_trade_window
    @bsmp_trade_window.dispose if @bsmp_trade_window && !@bsmp_trade_window.disposed?
    @bsmp_trade_window = nil
    ModLoader::InputCapture.release(:trade)
  end

  alias bsmp_trade_map_terminate terminate
  def terminate
    bsmp_dispose_trade_window
    @bsmp_trade_notice.dispose if @bsmp_trade_notice && !@bsmp_trade_notice.disposed?
    @bsmp_trade_notice = nil
    bsmp_trade_map_terminate
  end
end
