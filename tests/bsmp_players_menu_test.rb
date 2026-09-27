require_relative 'support/modmenu_rgss'

module BSMP
  class << self
    attr_accessor :host, :running
    def host?; @host; end
    def t(key); key; end
    def current_location_name; 'Here'; end
  end
end
def bsmp_network_running?; BSMP.running; end

load File.expand_path('../mod_loader/scripts/1267 - BSMP PlayersMenu.rb', __dir__)

class BSMPPlayersMenuTest < Minitest::Test
  M = ModLoader::ModMenu
  K = ModLoader::Keyboard
  def setup
    ModLoader.held = ModLoader.triggered = []
    M.on_close
    M.instance_variable_set(:@release_guard, false)
    M.instance_variable_set(:@items, {})
    M.instance_variable_set(:@categories, [])
    $executor_input_is_disabled = false
    BSMP.running = true
    BSMP.host = true
    $game_party = OpenStruct.new(:in_battle => false, :battle_members => [OpenStruct.new(:name => 'Self')])
    $game_player = OpenStruct.new(:x => 1, :y => 2)
    def $game_player.reserve_transfer(*args); @transfer = args; end
    def $game_player.transfer; @transfer; end
    $game_map = OpenStruct.new(:map_id => 1)
    $bsmp_client = nil
    $bsmp_server = OpenStruct.new(:server_user_id => 1)
    def $bsmp_server.kick_player(id); (@kicks ||= []) << id; end
    def $bsmp_server.kicks; @kicks || []; end
    @peer = OpenStruct.new(:nickname => 'Peer', :location_name => 'Forest', :map_id => 2, :x => 4, :y => 5)
    $bsmp_players = OpenStruct.new(:bsmp_players => { 2 => @peer })
    M.window('Players', :category => 'Co-op') { PlayersMenu_ListWindow.new }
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
  def open_roster
    open_root
    tick(K::RETURN)
    root.child_window
  end
  def test_child_focus_enter_carryover_and_escape_return
    menu = open_root
    menu.top_row = 3
    tick(K::RETURN)
    roster = menu.child_window
    assert roster
    assert_equal 0, roster.updates
    refute menu.active
    assert M.active?
    refute Input.trigger?(:C)
    2.times { tick(K::RETURN) }
    assert_nil roster.child_window
    tick
    tick(K::RETURN)
    action = roster.child_window
    assert_instance_of PlayersMenu_ActionWindow, action
    assert_operator action.z, :>, roster.z
    tick(K::RETURN)
    assert_nil $game_player.transfer
    tick
    tick(K::ESC)
    assert action.disposed?
    assert roster.active
    assert M.active?
    tick(K::ESC)
    refute roster.closing
    tick
    tick(K::ESC)
    assert roster.disposed?
    assert_same menu, root
    assert_equal 3, menu.top_row
    assert_equal 'Co-op', menu.category
    assert_equal 0, menu.index
    assert M.active?
  end
  def test_f10_closes_whole_stack_and_commits_once
    roster = open_roster
    tick
    tick(K::RETURN)
    action, menu = roster.child_window, root
    commits = M.section.commits || 0
    tick(K::F10)
    [menu, roster, action].each { |w| assert w.disposed?; assert_equal 1, w.disposals }
    assert_nil root
    refute M.active?
    refute Input.trigger?(:C)
    tick
    assert Input.trigger?(:C)
    assert_equal commits + 1, M.section.commits
  end
  def test_scene_termination_disposes_children_and_restores_executor_state
    $executor_input_is_disabled = true
    roster = open_roster
    tick
    tick(K::RETURN)
    action = roster.child_window
    @scene.terminate
    assert roster.disposed?
    assert action.disposed?
    assert_equal 1, roster.disposals
    refute M.active?
    assert_equal true, $executor_input_is_disabled
  end
  def test_roster_refresh_preserves_selected_player_and_detects_departure
    roster = open_roster
    @peer.nickname = 'Renamed'
    @peer.location_name = 'Village'
    15.times { tick }
    assert_equal 'Renamed', roster.current_ext[:name]
    assert_equal 'Village', roster.current_ext[:location]
    assert_equal 2, roster.current_ext[:id]
    tick(K::RETURN)
    action = roster.child_window
    $bsmp_players.bsmp_players.clear
    tick
    assert action.disposed?
    15.times { tick }
    assert_equal :close, roster.current_symbol
    assert_empty $bsmp_server.kicks
  end
  def test_teleport_resolves_latest_coordinates_and_closes_root
    roster = open_roster
    tick
    tick(K::RETURN)
    @peer.map_id, @peer.x, @peer.y = 9, 30, 40
    tick
    tick(K::RETURN)
    assert_equal [9, 30, 40, 0], $game_player.transfer
    assert roster.disposed?
    assert_nil root
    refute M.active?
  end
  def test_action_checks_departure_battle_and_host_at_execution
    roster = open_roster
    tick
    tick(K::RETURN)
    action = roster.child_window
    $game_party.in_battle = true
    action.process_ok
    assert_nil $game_player.transfer
    $game_party.in_battle = false
    action.select_symbol(:kick)
    BSMP.host = false
    action.process_ok
    assert_empty $bsmp_server.kicks
    BSMP.host = true
    $bsmp_players.bsmp_players.clear
    refute BSMP::PlayersMenu.teleport_to(2)
    refute BSMP::PlayersMenu.kick(2)
    refute BSMP::PlayersMenu.teleport_to(1)
  end
  def test_kick_returns_to_roster_and_battle_disables_teleport
    roster = open_roster
    tick
    tick(K::RETURN)
    action = roster.child_window
    $game_party.in_battle = true
    tick
    refute action.teleport_ok?
    action.select_symbol(:kick)
    tick(K::RETURN)
    assert_equal [2], $bsmp_server.kicks
    assert action.disposed?
    assert_same roster, root.child_window
    assert roster.active
    assert M.active?
  end
  def test_navigation_stays_in_child_and_windows_update_once
    roster = open_roster
    tick
    parent_index = root.index
    root_updates, child_updates = root.updates, roster.updates
    tick(K::DOWN)
    assert_equal :close, roster.current_symbol
    assert_equal parent_index, root.index
    assert_equal root_updates + 1, root.updates
    assert_equal child_updates + 1, roster.updates
    tick
    tick(K::UP)
    tick(K::SPACE)
    assert_instance_of PlayersMenu_ActionWindow, roster.child_window
    tick(K::SPACE)
    assert_nil $game_player.transfer
  end
  def test_disconnect_returns_to_modmenu_without_unfreezing_input
    roster = open_roster
    BSMP.running = false
    tick
    assert roster.disposed?
    assert root.active
    assert M.active?
    refute Input.press?(:C)
  end
end
