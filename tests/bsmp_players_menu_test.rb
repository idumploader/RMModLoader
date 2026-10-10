module BSMP
  module Runtime
    class << self
      attr_accessor :client, :server, :players, :my_ping, :ping_timer
    end
  end
end

require_relative 'support/modmenu_rgss'

module BSMP
  class << self
    attr_accessor :host, :running
    def host?; @host; end
    def t(key); key; end
    def current_location_name; 'Here'; end
  end
end
module BSMP::Runtime; def self.network_running?; BSMP.running; end; end
module BSMP::Session
  class << self; attr_accessor :local_id; end
end
module BSMP::Trade
  class << self
    attr_accessor :available, :invited, :partner, :requested, :cancelled
    def can_trade_with?(id); !!@available; end
    def incoming?; !!@invited; end
    def request(id); @requested = id; end
    def cancel; @cancelled = true; end
  end
end
# Use the real transport class in guest cases: OpenStruct would silently return
# nil for a nonexistent user_id method and hide the roster crash.
load File.expand_path('../mod_loader/bsmp/network/net.rb', __dir__)

# Exercise the real BSMP translation helper with an in-memory language store.
module ModLoader::I18n
  class << self
    attr_accessor :language
    def define(key, value); (@defaults ||= {})[key] ||= value; end
    def t(key, default = nil)
      define(key, default) if default
      self[key]
    end
    def [](key)
      ru = { 'bsmp.name_self' => 'Вы', 'bsmp.menu_you' => '(вы)',
             'bsmp.menu_close' => 'Закрыть', 'bsmp.menu_cancel' => 'Отмена' }
      (@language == :ru && ru[key]) || (@defaults || {})[key] || key
    end
  end
end
load File.expand_path('../mod_loader/bsmp/i18n.rb', __dir__)

load File.expand_path('../mod_loader/bsmp/players/players_menu.rb', __dir__)

class BSMPPlayersMenuTest < Minitest::Test
  M = ModLoader::ModMenu
  K = ModLoader::Keyboard
  CAT = "Co-op"
  def setup
    BSMP::Trade.available = BSMP::Trade.invited = BSMP::Trade.cancelled = false
    BSMP::Trade.requested = BSMP::Trade.partner = nil
    ModLoader::I18n.language = :en
    ModLoader.held = ModLoader.triggered = []
    M.on_close
    M.section.delete(:navigation)
    M.instance_variable_set(:@release_guard, false)
    M.instance_variable_set(:@items, {})
    M.instance_variable_set(:@categories, [])
    ModLoader::InputCapture.reset
    BSMP.running = true
    BSMP.host = true
    BSMP::Session.local_id = 1
    $game_party = OpenStruct.new(:in_battle => false, :battle_members => [OpenStruct.new(:name => 'Self')])
    $game_player = OpenStruct.new(:x => 1, :y => 2)
    def $game_player.reserve_transfer(*args); @transfer = args; end
    def $game_player.transfer; @transfer; end
    $game_map = OpenStruct.new(:map_id => 1)
    BSMP::Runtime.client = nil
    BSMP::Runtime.server = OpenStruct.new(:server_user_id => 1)
    def (BSMP::Runtime.server).kick_player(id); (@kicks ||= []) << id; end
    def (BSMP::Runtime.server).kicks; @kicks || []; end
    @peer = OpenStruct.new(:nickname => 'Peer', :location_name => 'Forest', :map_id => 2, :x => 4, :y => 5)
    BSMP::Runtime.players = OpenStruct.new(:bsmp_players => { 2 => @peer })
    source = File.read(File.expand_path('../mod_loader/bsmp/ui/mod_menu.rb', __dir__))
    registration = source.split('# The roster builder', 2).last.split('#--- Lobby', 2).first
    registration = registration[registration.index('menu.submenu')..-1]
    M.category(CAT, :id => :bsmp) { |menu| eval(registration, binding) }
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
  def select_item(window, id)
    window.select(window.definition.items.index { |item| item.identifier == id })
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
  def prepare_guest
    BSMP.host = false
    BSMP::Runtime.server.server_user_id = nil
    # Native callback registration is unnecessary for a menu-only test.
    BSMP::Runtime.client = BSMP::Client.allocate
    BSMP::Runtime.client.instance_variable_set(:@server_user_id, 99)
    BSMP::Runtime.players.bsmp_players = { 99 => @peer }
  end
  def test_guest_roster_uses_session_identity_and_only_offers_guest_actions
    prepare_guest
    BSMP::Session.local_id = 20
    roster = open_roster
    assert_equal [20, 99], BSMP::PlayersMenu.rows.map { |row| row[:id] }
    assert_equal 20, roster.definition.items[1].identifier
    refute roster.definition.items[1].selectable?
    assert_equal 99, roster.current_ext.identifier
    tick
    tick(K::RETURN)
    actions = roster.child_window.definition.items.map(&:identifier)
    assert_includes actions, :teleport
    assert_includes actions, :trade
    refute_includes actions, :kick
  end

  def test_trade_action_resolves_the_selected_peer_and_closes_the_menu
    BSMP::Trade.available = true
    roster = open_roster
    tick
    tick(K::RETURN)
    actions = roster.child_window
    select_item(actions, :trade)
    tick
    tick(K::RETURN)
    assert_equal 2, BSMP::Trade.requested
    tick
    refute M.active?
  end

  def test_invitation_adds_accept_and_decline_actions
    BSMP::Trade.available = BSMP::Trade.invited = true
    BSMP::Trade.partner = 2
    roster = open_roster
    tick
    tick(K::RETURN)
    actions = roster.child_window
    assert_equal 'Accept trade', actions.definition.items.find { |item| item.identifier == :trade }.label_text
    select_item(actions, :decline_trade)
    tick
    tick(K::RETURN)
    assert BSMP::Trade.cancelled
  end
  def test_guest_roster_refreshes_when_the_handshake_assigns_our_identity
    prepare_guest
    BSMP::Session.local_id = nil
    roster = open_roster
    assert_equal 0, roster.definition.items[1].identifier
    BSMP::Session.local_id = 20
    tick
    assert_equal 20, roster.definition.items[1].identifier
    assert_equal 99, roster.current_ext.identifier
  end
  def test_local_name_fallback_is_translated_but_actor_names_are_preserved
    assert_equal 'Self', BSMP::PlayersMenu.self_name
    ModLoader::I18n.language = :ru
    assert_equal 'Self', BSMP::PlayersMenu.self_name
    $game_party.battle_members.clear
    assert_equal 'Вы', BSMP::PlayersMenu.self_name
    $game_party = nil
    ModLoader::I18n.language = :en
    assert_equal 'You', BSMP::PlayersMenu.self_name
  end
  def test_open_windows_retranslate_without_roster_or_permission_changes
    roster = open_roster
    tick
    tick(K::RETURN)
    action = roster.child_window
    select_item(action, 'bsmp.menu_cancel')
    ModLoader::I18n.language = :ru
    15.times { tick }
    assert_equal 'Self  (вы)', roster.definition.items[1].label_text
    assert_equal 'Закрыть', roster.definition.items.last.label_text
    assert_equal 'Отмена', action.definition.items.last.label_text
    assert_equal 'bsmp.menu_cancel', action.current_ext.identifier
    assert_equal 2, roster.current_ext.identifier
    assert_equal 'Peer', roster.current_ext.label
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
    assert_instance_of ModMenu_SubmenuWindow, action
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
  def test_scene_termination_disposes_children_and_releases_capture
    roster = open_roster
    tick
    tick(K::RETURN)
    action = roster.child_window
    @scene.terminate
    assert roster.disposed?
    assert action.disposed?
    assert_equal 1, roster.disposals
    refute M.active?
    assert_nil ModLoader::InputCapture.owner
  end
  def test_roster_refresh_preserves_selected_player_and_detects_departure
    roster = open_roster
    @peer.nickname = 'Renamed'
    @peer.location_name = 'Village'
    15.times { tick }
    assert_equal 'Renamed', roster.current_ext.label
    assert_equal 'Village', roster.current_ext.instance_variable_get(:@opts)[:detail]
    assert_equal 2, roster.current_ext.identifier
    tick(K::RETURN)
    action = roster.child_window
    BSMP::Runtime.players.bsmp_players.clear
    tick
    assert action.disposed?
    15.times { tick }
    assert_equal 'bsmp.menu_close', roster.current_ext.identifier
    assert_empty BSMP::Runtime.server.kicks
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
    select_item(action, :kick)
    BSMP.host = false
    action.process_ok
    assert_empty BSMP::Runtime.server.kicks
    BSMP.host = true
    BSMP::Runtime.players.bsmp_players.clear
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
    refute BSMP::PlayersMenu.teleport_ok?(2)
    select_item(action, :kick)
    tick(K::RETURN)
    assert_equal [2], BSMP::Runtime.server.kicks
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
    assert_equal 'bsmp.menu_close', roster.current_ext.identifier
    assert_equal parent_index, root.index
    assert_equal root_updates + 1, root.updates
    assert_equal child_updates + 1, roster.updates
    tick
    tick(K::UP)
    tick(K::SPACE)
    assert_instance_of ModMenu_SubmenuWindow, roster.child_window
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
  def test_peer_builders_keep_distinct_ids_and_names_are_not_translation_keys
    BSMP::Runtime.players.bsmp_players[3] = OpenStruct.new(
      :nickname => 'Other peer', :location_name => 'Town', :map_id => 7, :x => 8, :y => 9)
    roster = open_roster
    assert_equal 2, roster.current_ext.identifier
    tick
    tick(K::RETURN)
    tick
    tick(K::RETURN)
    assert_equal [2, 4, 5, 0], $game_player.transfer
    defaults = ModLoader::I18n.instance_variable_get(:@defaults)
    refute defaults.key?('Peer')
    refute defaults.key?('Other peer')
  end

end
