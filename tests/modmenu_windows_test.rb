require_relative 'support/modmenu_rgss'

class ModMenuWindowsTest < Minitest::Test
  M = ModLoader::ModMenu
  K = ModLoader::Keyboard
  def setup
    ModLoader.held = ModLoader.triggered = []
    M.on_close
    M.instance_variable_set(:@release_guard, false)
    M.instance_variable_set(:@items, {})
    M.instance_variable_set(:@categories, [])
    ModLoader::InputCapture.reset
    M.window('Root child', :category => 'Co-op') { TestChildWindow.new }
    @scene = Scene_Base.new
    SceneManager.scene = @scene
  end
  def teardown
    @scene.terminate
    M.on_close
  end
  def tick(*keys)
    ModLoader.held = ModLoader.triggered = keys
    Graphics.frame_count += 1
    @scene.update
  end
  def root; @scene.instance_variable_get(:@modmenu_window); end
  def open_root
    tick(K::F10)
    tick
    root
  end
  def test_root_close_key_is_captured_until_released
    open_root
    tick(K::ESC)
    assert_nil root
    refute M.active?
    refute Input.trigger?(:B)
    tick(K::ESC)
    refute Input.press?(:B)
    tick
    assert Input.press?(:B)
  end
  def test_child_cannot_own_itself_or_its_ancestor
    menu = open_root
    assert_raises(ArgumentError) { menu.open_child(menu) }
    child = TestChildWindow.new
    menu.open_child(child)
    assert_raises(ArgumentError) { child.open_child(menu) }
    assert_same child, menu.child_window
    assert_nil child.child_window
  end
  def test_generic_window_factory_and_existing_actions
    M.window('Child', :category => 'Co-op') { TestChildWindow.new }
    called = 0
    M.action('Action', :category => 'Co-op', :close_after => true) { called += 1 }
    menu = open_root
    menu.select(1)
    tick(K::RETURN)
    child = menu.child_window
    assert_instance_of TestChildWindow, child
    tick
    tick(K::RETURN)
    assert_equal 1, child.confirmations
    tick
    tick(K::ESC)
    assert child.disposed?
    menu.select(2)
    tick
    tick(K::RETURN)
    assert_equal 1, called
    assert_nil root
  end
  def open_definition(item)
    menu = open_root
    item.on_ok(menu)
    tick
    menu.child_window
  end
  def select_item(window, id)
    window.select(window.definition.items.index { |item| item.identifier == id })
  end
  def test_declarative_items_nested_windows_and_persistent_values
    builds = 0
    item = M.submenu('Settings') do |m|
      builds += 1
      m.header('Display')
      m.toggle('Names', :key => 'test.names', :default => true)
      m.slider('Size', :min => 8, :max => 32, :step => 2, :default => 16)
      m.choice('Mode', :values => [:a, :b], :default => :a)
      m.submenu('Advanced') { |child| child.action('Done', :close_after => true) {} }
    end
    assert_equal 1, builds
    sub = open_definition(item)
    assert_equal ['Co-op', 'General'], M.categories
    assert_equal 2, sub.index # title and header are skipped
    tick(K::RETURN)
    assert_equal false, M['test.names']
    select_item(sub, 'Size')
    tick(K::RIGHT)
    assert_equal 18, sub.current_ext.value
    select_item(sub, 'Mode')
    tick(K::RIGHT)
    assert_equal :b, sub.current_ext.value
    select_item(sub, 'Advanced')
    tick(K::RETURN)
    child = sub.child_window
    assert_instance_of ModMenu_SubmenuWindow, child
    tick
    tick(K::RETURN)
    assert child.disposed?
    assert sub.active
    tick
    tick(K::ESC)
    assert sub.disposed?
    item.on_ok(root)
    sub = root.child_window
    select_item(sub, 'Size')
    assert_equal 18, sub.current_ext.value
    assert_equal 1, builds
  end
  def test_dynamic_rebuild_retains_selection_and_child_and_closes_invalid_subject
    rows = [[1, 'First'], [2, 'Second']]
    valid = true
    builds = 0
    item = M.submenu('Dynamic', :refresh => proc { rows.map(&:dup) }, :valid => proc { valid }) do |m|
      builds += 1
      rows.each { |id, name| m.submenu(name, :id => id) { |child| child.action('Wait') {} } }
    end
    assert_equal 0, builds
    sub = open_definition(item)
    select_item(sub, 2)
    tick(K::RETURN)
    child = sub.child_window
    rows.unshift([3, 'New'])
    rows.last[1] = 'Renamed'
    tick
    assert_equal 2, sub.current_ext.identifier
    assert_equal 'Renamed', sub.current_ext.label
    assert_same child, sub.child_window
    assert_equal 2, builds
    3.times { tick }
    assert_equal 2, builds
    valid = false
    tick
    assert sub.disposed?
    assert child.disposed?
    assert root.active
  end
  def test_action_failure_enabled_predicate_and_close_all
    allowed = false
    success = false
    calls = 0
    item = M.submenu('Actions') do |m|
      m.action('Run', :enabled => proc { allowed }, :close_after => :all) { calls += 1; success }
    end
    sub = open_definition(item)
    select_item(sub, 'Run')
    sub.process_ok
    assert_equal 0, calls
    allowed = true
    sub.process_ok
    assert_equal 1, calls
    refute root.closing
    success = true
    sub.process_ok
    tick
    assert_nil root
    assert sub.disposed?
  end
  def test_language_change_rebuilds_dynamic_content_without_resetting_selection
    language = :en
    original = M.method(:language)
    M.define_singleton_method(:language) { language }
    builds = 0
    item = M.submenu('Language', :refresh => proc { 0 }) do |m|
      builds += 1
      m.action(language.to_s, :id => :stable, :translate => false) {}
    end
    sub = open_definition(item)
    language = :ru
    tick
    assert_equal 2, builds
    assert_equal :stable, sub.current_ext.identifier
    assert_equal 'ru', sub.current_ext.label_text
  ensure
    M.define_singleton_method(:language, original)
  end

  def test_category_replaces_only_its_own_items
    M.category('Shared', :id => :first) { |m| m.header('Old'); m.action('A') {} }
    M.category('Shared', :id => :second) { |m| m.action('B') {} }
    M.action('Legacy', :category => 'Shared') {}
    M.category('Shared', :id => :first) { |m| m.submenu('New') { |child| child.header('Inner') } }
    assert_equal ['B', 'Legacy', 'New'], M.items_for('Shared').map(&:label)
    assert_equal 1, M.categories.count('Shared')
  end

end
