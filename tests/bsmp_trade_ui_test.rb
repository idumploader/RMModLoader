require_relative 'support/bsmp_trade_ui_rgss'

module BSMP
  module Runtime
    class << self; attr_accessor :players, :ticks; end
    def self.update; @ticks = (@ticks || 0) + 1; end
  end
  module Trade
    class << self
      attr_accessor :view, :reservation, :notice, :incoming, :applied, :confirmed, :cancelled, :available, :pending
      def partner; 2; end
      def local_index; 0; end
      def own_offer; @view[:offers][0]; end
      def editable_offer; own_offer; end
      def offer_pending?; @pending; end
      def other_offer; @view[:offers][1]; end
      def incoming?; @incoming; end
      def reservation_disconnected?; false; end
      def available_here?; @available; end
      def set_item(item, count)
        return false if count > $game_party.item_number(item)
        @applied = [item, count]
        key = Inventory.identity(item)
        row = own_offer.find { |entry| entry[0, 2] == key }
        if count == 0
          own_offer.delete(row)
        elsif row
          row[2] = count
        else
          own_offer << [*key, count]
        end
        true
      end
      def confirm; @confirmed = true; end
      def cancel; return false if @reservation; @cancelled = true; end
    end
  end
end
module RPG
  Item = Struct.new(:id, :name, :description, :key_item?, :note, :icon_index)
  Weapon = Struct.new(:id, :name, :description, :params, :note, :icon_index)
  Armor = Struct.new(:id, :name, :description, :params, :note, :icon_index)
end
load File.expand_path('../mod_loader/bsmp/i18n.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/config.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/inventory/inventory.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/trade/trade_codec.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/trade/trade_item_window.rb', __dir__)
load File.expand_path('../mod_loader/bsmp/trade/trade_ui.rb', __dir__)

class BSMPTradeUITest < Minitest::Test
  T = BSMP::Trade
  K = ModLoader::Keyboard
  def setup
    Graphics.define_singleton_method(:width) { 544 }
    Graphics.define_singleton_method(:height) { 416 }
    ModLoader.held = ModLoader.triggered = []
    ModLoader.repeated = nil
    ModLoader::InputCapture.reset
    ModLoader::ModMenu.on_close
    @item = RPG::Item.new(1, 'Potion', 'Restores health.', false, '', 23)
    @hp_flask = RPG::Item.new(2, 'HP flask', 'Refills on rest.', false, '', 25)
    @mp_flask = RPG::Item.new(3, 'MP flask', 'Refills on rest.', false, '', 26)
    @key = RPG::Item.new(4, 'Key', 'Story item.', true, '', 24)
    @weapon = RPG::Weapon.new(1, 'Sword', 'A sword.', [0, 0, 8, 0, 0, 0, 0, 0], '<品质 3>', 55)
    $data_system = OpenStruct.new(:terms => OpenStruct.new(
      :commands => { 4 => 'Предметы', 12 => 'Оружие', 13 => 'Броня' },
      :params => (0..7).map { |i| "Stat#{i}" }))
    $data_items, $data_weapons, $data_armors = [nil, @item, @hp_flask, @mp_flask, @key], [nil, @weapon], []
    $game_party = OpenStruct.new(:all_items => [@item, @hp_flask, @mp_flask, @key, @weapon])
    def $game_party.item_number(item); 9; end
    def $game_party.usable?(item); false; end
    T.view = { :op => 'state', :token => '1-100-1-1', :phase => 'active', :revision => 1,
      :peers => [1, 2], :offers => [[[0, 1, 3]], [[1, 1, 1]]], :ready => 0, :map => 8, :reason => 'none' }
    T.incoming = T.reservation = T.notice = T.applied = T.confirmed = T.cancelled = T.pending = nil
    T.available = true
    BSMP::Runtime.players = { 2 => OpenStruct.new(:nickname => 'Alice') }
    BSMP::Runtime.ticks = 0
    @scene = Scene_Map.new
    SceneManager.scene = @scene
  end

  def teardown
    @scene.terminate
    ModLoader::InputCapture.reset
  end

  def tick(*keys)
    ModLoader.held = ModLoader.triggered = keys
    Graphics.frame_count += 1
    @scene.update
  end

  def root; @scene.instance_variable_get(:@bsmp_trade_window); end
  def open_picker
    tick
    tick
    root.select_symbol(:add)
    tick(K::RETURN)
    root.child_window
  end

  def assert_native_item(window, item, count)
    name_args, name_color = window.colored_text.reverse.find { |args, _color| args.include?(item.name) }
    assert name_args, "missing name #{item.name}"
    rgb = item.note.empty? ? BSMP::WindowTheme::TEXT.to_a.first(3) : ItemLevelDrawer::ColorSet[2]
    assert_equal rgb, name_color.to_a.first(3)
    assert_includes window.icons.map(&:first), item.icon_index
    count_args, count_color = window.colored_text.reverse.find { |args, _color| args.include?(count) }
    assert_equal BSMP::WindowTheme::TEXT, count_color
    right_edge = count_args.first.x + count_args.first.width
    assert_operator name_args[0] + name_args[2], :<=, right_edge - window.text_size(count).width
  end

  def assert_themed(window)
    assert_same BSMP::WindowTheme.windowskin, window.windowskin
    window.change_window_skin
    window.update_tone
    assert_same BSMP::WindowTheme.windowskin, window.windowskin
    assert_equal [0, 0, 0, 0], window.tone.values
    assert_equal 18, window.contents.font.size
  end

  def test_native_icons_rarity_colors_and_neutral_counts_in_offers_and_picker
    picker = open_picker
    assert_native_item(root, @item, '<3>')
    assert_native_item(root, @weapon, '×1')
    assert_native_item(picker.item_window, @item, '×9')
    assert_equal ['Предметы', 'Оружие', 'Броня'], (0...picker.item_max).map { |i| picker.command_name(i) }
    tick
    tick(K::E)
    assert_equal [@weapon], picker.item_window.instance_variable_get(:@data)
    assert_native_item(picker.item_window, @weapon, '×9')
    tick
    tick(K::RETURN)
    assert picker.item_window.current_item_enabled?
    [root, root.instance_variable_get(:@header), root.instance_variable_get(:@description),
     picker, picker.item_window].each { |window| assert_themed(window) }
    tick
    tick(K::RETURN)
    assert_nil root.child_window
    assert_equal [@weapon, 1], T.applied
    assert_native_item(root, @weapon, '<1>')

    # The game's ordinary inventory keeps its own theme and usability rules.
    original = Window_ItemList.new(0, 0, 300, 200)
    original.category = :weapon
    original.select(0)
    refute original.current_item_enabled?
    assert_same Cache.system('Window'), original.windowskin
    original.dispose
  end

  def test_divider_is_between_offer_rectangles_and_aligned_with_header
    tick
    line, color = root.contents.fills.find { |rect, _color| rect.width == 2 }
    left, right = root.item_rect(0), root.item_rect(1)
    assert_equal BSMP::WindowTheme::BORDER_LIGHT, color
    assert_operator line.x, :>=, left.x + left.width
    assert_operator line.x + line.width, :<=, right.x
    assert_equal BSMP::Trade::MAX_ITEMS * root.line_height, line.height
    header = root.instance_variable_get(:@header)
    header_line = header.contents.fills.find { |rect, _color| rect.width == 2 }.first
    assert_equal line.x + root.x, header_line.x + header.x
  end

  def test_empty_category_and_escape_return_without_modifying_the_offer
    picker = open_picker
    tick
    tick(K::E)
    tick
    tick(K::E)
    assert_equal :armor, picker.current_symbol
    assert_equal 0, picker.item_window.item_max
    tick
    tick(K::RETURN)
    refute picker.item_window.active
    assert_nil picker.child_window
    tick
    tick(K::ESC)
    assert_nil root.child_window
    assert picker.item_window.disposed?
    assert_nil T.applied
    refute T.cancelled
  end

  def test_native_list_scrolls_under_capture_and_opening_keys_do_not_select_items
    items = 40.times.map { |i| RPG::Item.new(i + 5, "Item #{i}", '', false, '', 20) }
    $game_party.all_items += items
    picker = open_picker
    list = picker.item_window
    tick(K::RETURN)
    refute list.active
    tick
    tick(K::RETURN)
    assert list.active
    tick(K::RETURN)
    assert_nil picker.child_window
    tick
    tick(K::NEXT)
    assert_operator list.top_row, :>, 0
    assert_operator list.index, :>, 0
    tick
    tick(K::PRIOR)
    assert_equal 0, list.index
    tick
    tick(K::RIGHT)
    assert_equal 1, list.index
    tick
    tick(K::DOWN)
    assert_equal 3, list.index
    tick
    tick(K::ESC)
    refute list.active
    assert_equal(-1, list.index)
    assert_same picker, root.child_window
    assert_equal :trade, ModLoader::InputCapture.owner
    assert_operator list.y + list.height, :<=, root.menu_bottom
    assert_operator root.instance_variable_get(:@description).z, :>, list.z
  end

  def test_q_e_switch_categories_while_browsing_without_turning_pages
    picker = open_picker
    tick
    tick(K::RETURN)
    list = picker.item_window
    assert list.active
    tick
    tick(K::E)
    assert_equal :weapon, picker.current_symbol
    assert_same @weapon, list.item
    assert list.active
    assert_equal 0, list.top_row
    tick
    tick(K::Q)
    assert_equal :item, picker.current_symbol
    assert_same @item, list.item
    tick
    tick(K::Q) # wraps to empty armor category
    assert_equal :armor, picker.current_symbol
    refute list.active
    assert_equal(-1, list.index)
  end

  def test_held_down_advances_one_row_per_repeat_without_rebuilding_or_measuring_hidden_description
    items = 40.times.map do |i|
      description = "Описание #{i}. " + 'Подробное описание предмета с историей и свойствами. ' * 80
      RPG::Item.new(i + 5, "Item #{i}", description, false, '', 20)
    end
    $game_party.all_items += items
    picker = open_picker
    tick
    tick(K::RETURN)
    tick
    list = picker.item_window
    bitmap = list.contents
    description = root.instance_variable_get(:@description)
    measurements = 0
    measure = description.method(:text_size)
    description.define_singleton_method(:text_size) do |text|
      measurements += 1
      measure.call(text)
    end
    expected = 0
    45.times do |frame|
      repeat = frame == 0 || (frame >= 15 && frame % 3 == 0)
      ModLoader.held = [K::DOWN]
      ModLoader.triggered = frame == 0 ? [K::DOWN] : []
      ModLoader.repeated = repeat ? [K::DOWN] : []
      measurements = 0
      Graphics.frame_count += 1
      @scene.update
      expected += 2 if repeat
      assert_equal expected, list.index
      assert_same bitmap, list.contents
      assert_operator measurements, :<, 60
      assert_equal 0, measurements unless repeat
    end
    assert_operator list.top_row, :>, 0
  end

  def test_trade_ending_disposes_picker_and_backdrops_once
    picker = open_picker
    tick
    tick(K::RETURN)
    list = picker.item_window
    windows = [root, picker, list]
    backdrop = picker.instance_variable_get(:@item_backdrop)
    bitmap = backdrop.instance_variable_get(:@pixel)
    panel = backdrop.instance_variable_get(:@panel)
    T.view = nil
    tick
    assert_nil root
    windows.each do |window|
      assert window.disposed?
      assert window.contents.disposed?
      assert_equal 1, window.disposals
    end
    assert bitmap.disposed?
    assert panel.disposed?
    assert_nil ModLoader::InputCapture.owner
    refute BSMP::WindowTheme.windowskin.disposed?
  end

  def test_two_columns_and_description_fit_small_screen_and_show_both_offers
    tick
    assert root
    assert_equal :trade, ModLoader::InputCapture.owner
    assert_equal 2, root.col_max
    commands = root.instance_variable_get(:@list)
    assert_equal ['Potion', 'Sword'], commands.first(2).map { |row| row[:name] }
    header = root.instance_variable_get(:@header)
    footer = root.instance_variable_get(:@description)
    [header, root, footer].each do |window|
      assert_operator window.x, :>=, 0
      assert_operator window.y, :>=, 0
      assert_operator window.x + window.width, :<=, Graphics.width
      assert_operator window.y + window.height, :<=, Graphics.height
    end
    root.select(1)
    tick
    assert_includes footer.instance_variable_get(:@text), 'Stat2 +8'
    assert_operator header.y + header.height, :<, root.y
    assert_operator root.y + root.height, :<, footer.y
  end

  def test_map_pauses_while_network_runs_and_capture_is_released_on_completion
    tick
    ticks = @scene.world_ticks
    3.times { tick }
    assert_equal ticks, @scene.world_ticks
    assert_equal 3, BSMP::Runtime.ticks
    old = root
    T.view = nil
    T.notice = 'complete'
    tick
    assert_nil root
    assert old.disposed?
    assert_equal 1, old.disposals
    assert_nil ModLoader::InputCapture.owner
    tick
    assert_operator @scene.world_ticks, :>, ticks
  end

  def test_incoming_request_is_passive_and_does_not_capture_input
    T.incoming = true
    T.view[:phase] = 'invited'
    tick
    refute root
    assert_nil ModLoader::InputCapture.owner
    assert @scene.instance_variable_get(:@bsmp_trade_notice)
    tick
    assert_equal 2, @scene.world_ticks
  end

  def test_trade_notice_retains_its_popup_slot_and_hidden_notices_release_space
    T.incoming = true
    T.view[:phase] = 'invited'
    tick
    notice = @scene.instance_variable_get(:@bsmp_trade_notice)
    other = BSMP::CaptionWindow.new('Waiting for group').place_popup
    margin, gap = BSMP::WindowTheme::SCREEN_MARGIN, BSMP::WindowTheme::GAP
    assert_equal margin, notice.y
    assert_equal notice.y + notice.height + gap, other.y
    T.incoming = false
    T.view = nil
    T.notice = 'complete'
    tick
    assert_same notice, @scene.instance_variable_get(:@bsmp_trade_notice)
    assert_equal (Graphics.width - notice.width) / 2, notice.x
    assert_equal notice.y + notice.height + gap, other.y
    ModLoader::ModMenu.stub(:active?, true) do
      tick
      refute notice.visible
      assert_equal margin, other.y
    end
    tick
    assert notice.visible
    assert_equal notice.y + notice.height + gap, other.y
    T.notice = nil
    tick
    assert notice.disposed?
    assert_equal margin, other.y
  ensure
    other.dispose if other && !other.disposed?
  end

  def test_quantity_changes_inline_with_a_d_and_enter_removes_only_own_item
    tick
    tick
    root.select(0)
    tick(K::D)
    assert_equal [@item, 4], T.applied
    assert_equal 0, root.index
    tick(K::A)
    assert_equal [@item, 3], T.applied
    tick(K::RIGHT)
    assert_equal 0, root.index # horizontal arrows no longer switch offer sides
    tick(K::E)
    assert_equal 1, root.index
    tick(K::E)
    assert_equal 1, root.index
    T.applied = nil
    tick(K::D)
    tick(K::RETURN)
    assert_nil T.applied
    tick(K::Q)
    tick(K::RETURN)
    assert_equal [@item, 0], T.applied
    assert_nil root.child_window
    assert root.active
  end

  def test_quantity_stops_at_one_and_bag_limit_and_pending_edits_disable_confirmation
    tick
    tick
    20.times { tick(K::A) }
    assert_equal [@item, 1], T.applied
    20.times { tick(K::D) }
    assert_equal [@item, 9], T.applied
    T.pending = true
    tick
    root.select_symbol(:confirm)
    refute root.current_item_enabled?
    tick(K::RETURN)
    refute T.confirmed
  end

  def test_inventory_picker_filters_keys_and_flasks_and_selection_adds_one_then_returns_to_offer
    tick
    tick
    root.select_symbol(:add)
    tick(K::RETURN)
    categories = root.child_window
    tick
    tick(K::RETURN)
    items = categories.item_window
    assert_instance_of BSMP::TradeItemList, items
    assert_equal [@item], items.instance_variable_get(:@data)
    refute items.enable?(@hp_flask)
    refute items.enable?(@mp_flask)
    assert items.active
    tick
    tick(K::RETURN)
    assert_equal [@item, 4], T.applied
    assert_nil root.child_window
    assert categories.disposed?
    assert items.disposed?
    assert_equal 0, root.index
    T.applied = nil
    tick(K::RETURN)
    assert_nil T.applied # held selection key must not immediately remove it
  end

  def test_confirm_and_cancel_follow_trade_state_and_preparation_closes_picker
    tick
    tick
    root.select_symbol(:confirm)
    tick(K::RETURN)
    assert T.confirmed
    tick
    tick(K::ESC)
    assert T.cancelled
    tick
    root.select_symbol(:add)
    tick(K::RETURN)
    assert root.child_window
    T.reservation = Object.new
    T.view[:phase] = 'preparing'
    tick
    assert_nil root.child_window
    T.cancelled = false
    tick(K::ESC)
    refute T.cancelled
    assert root
  end
end
