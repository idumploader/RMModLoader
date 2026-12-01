# Non-gameplay UI regression: no scene.start/update, purchases, item grants,
# equipment changes, covenant assignments, switches, variables or save writes.
module BSMenuScaleTest
  def self.assert(value, message)
    raise message unless value
  end
  def self.run
    actor = $game_party.menu_actor
    result = []
    plans = {
      Scene_Skill => [:create_help_window, :create_command_window, :create_status_window, :create_item_window],
      Scene_Equip => [:create_help_window, :create_status_window, :create_command_window, :create_slot_window, :create_item_window],
      Scene_Shop => [:create_help_window, :create_gold_window, :create_command_window, :create_dummy_window,
                    :create_number_window, :create_status_window, :create_buy_window, :create_category_window, :create_sell_window],
      Scene_EditPartner => [:create_actor_window, :create_partner_window, :create_sptlist_window, :create_spirit_window, :bscovenant_layout]
    }
    plans.each do |klass, methods|
      scene = klass.allocate
      viewport = Viewport.new
      scene.instance_variable_set(:@viewport, viewport)
      scene.instance_variable_set(:@actor, actor)
      scene.instance_variable_set(:@goods, [[0,1,0,0]])
      scene.instance_variable_set(:@purchase_only, false)
      begin
        methods.each { |name| scene.send(name) }
        windows = scene.instance_variables.map { |name| scene.instance_variable_get(name) }.select { |w| w.is_a?(Window) }
        windows.each do |w|
          w.visible = false
          assert(w.width > 0 && w.height > 0, "#{klass}/#{w.class}: empty")
          assert(w.x >= 0 && w.y >= 0 && w.x + w.width <= Graphics.width && w.y + w.height <= Graphics.height,
            "#{klass}/#{w.class}: bounds #{[w.x,w.y,w.width,w.height].inspect}")
        end
        if klass == Scene_Shop
          gold = scene.instance_variable_get(:@gold_window)
          commands = scene.instance_variable_get(:@command_window)
          buy = scene.instance_variable_get(:@buy_window)
          assert(gold.y + gold.height <= buy.y, 'Shop clips currency')
          assert(commands.height == gold.height, 'Shop top rows differ')
          number = scene.instance_variable_get(:@number_window)
          number.set($data_items[1], 999, 9999999)
          number.update_cursor
          assert(number.cursor_rect.x + number.cursor_rect.width <= number.contents.width, 'Quantity cursor clipped')
        end
        result << [klass.to_s, :pass]
      ensure
        scene.instance_variables.each do |name|
          w = scene.instance_variable_get(name)
          w.dispose if w.is_a?(Window) && !w.disposed?
        end
        viewport.dispose
      end
    end
    status = Window_Status.new(actor)
    begin
      status.visible = false
      3.times { |page| status.instance_variable_set(:@page,page); status.refresh }
      assert(status.width <= Graphics.width && status.height <= Graphics.height, 'Status bounds')
      assert(status.contents.font.size == [BSMenuScaleFix.p(Font.default_size),96].min, 'Status font scale')
      result << [:status_pages, :pass]
    ensure
      status.dispose
    end
    layer = Window_Regular.new
    begin
      layer.visible = false
      assert(layer.x + layer.width <= Graphics.width, 'Dungeon layer right edge')
      assert(layer.contents.font.size >= Font.default_size, 'Dungeon layer font')
      result << [:dungeon_layer, :pass]
    ensure
      layer.dispose
    end
    map = Window_MapName.new
    begin
      map.visible = false
      assert(map.line_height == (24 * BSResolutionFix.category_scale).round, 'Map name scale')
      result << [:map_name, :pass]
    ensure
      map.dispose
    end
    # Only the drawing routine: Getinfo.initialize/refresh grants inventory.
    notice = Window_Getinfo.allocate
    scale = BSResolutionFix.category_scale
    notice.instance_variable_set(:@bsresolution_canvas_scale, scale)
    begin
      Window_Base.instance_method(:initialize).bind(notice).call(0,0,(672*scale).round,(70*scale).round)
      notice.visible = false
      item = $data_items.compact.max_by { |entry| entry.name.length }
      before = $game_party.item_number(item)
      notice.bsresolution_canvas_refresh { notice.bsresolution_redraw_item_notice(item.id,0,'Item received!',999) }
      columns = notice.instance_variable_get(:@bslate_getinfo_columns) || notice.instance_variable_get(:@bsresolution_getinfo_columns)
      assert(columns.each_cons(2).all? { |a,b| a <= b }, 'Item notice overlaps columns')
      assert($game_party.item_number(item) == before, 'Notice test changed inventory')
      result << [:item_notice_draw, :pass]
    ensure
      Window_Base.instance_method(:dispose).bind(notice).call unless notice.disposed?
    end
    [Graphics.width, Graphics.height, result]
  end
end
BSMenuScaleTest.run
