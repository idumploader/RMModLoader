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
    $executor_input_is_disabled = false
    M.window('Root child', :category => 'Co-op') { TestChildWindow.new }
    @scene = Scene_Base.new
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
end
