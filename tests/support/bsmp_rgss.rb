module BSMP
  module Runtime
    class << self
      attr_accessor :client, :server, :players, :my_ping, :ping_timer
    end
  end
end

# Explicit engine surface for loading the whole BSMP script set in host Ruby.
# Rendering and battle simulation are not exercised by this fixture.
require 'zlib'
module Input
  def self.trigger?(*); false; end
  def self.press?(*); false; end
  def self.repeat?(*); false; end
  def self.dir4; 0; end
  def self.dir8; 0; end
end
module SteamAPI
  def self.run_callbacks; end
  def self.send_basic_packet(*args); $wire_send = args; end
end
class SteamCCallResult
  def initialize(*); end
  def register(*); end
end
class SteamCCallback
  def initialize(*); end
end
BasicNetworkPacket = Struct.new(:type, :from_id, :data)
module ModLoader
  module I18n
    def self.define(key, value); (@strings ||= {})[key] = value; end
    def self.[](key); (@strings || {})[key] || key; end
  end
  class TestSection < Hash
    def commit; self; end
    def reload; self; end
  end
  class TestStore
    def section(key, defaults); TestSection[defaults]; end
  end
  def self.nvram; @nvram ||= TestStore.new; end
  def self.input_trigger?(*); false; end
  def self.input_press?(*); false; end
  # Menu registration surface; real navigation is covered by bsmp_players_menu_test.
  module ModMenu
    def self.active?; false; end
    class Builder
      def header(*); end
      def action(*); end
      def submenu(*); end
      def choice(*); end
      def toggle(*); end
      def slider(*); end
    end
    def self.category(*); yield Builder.new; end
  end
  def self.data_directory; File.expand_path('../../mod_loader', __dir__); end
  def self.list_files; ['Data/System.rvdata2', 'Data/Scripts.rvdata2']; end
  def self.read_file(path); "fixture:#{path}"; end
  module Keyboard
    TAB = 9
    F6 = 117
    F7 = 118
  end
end
module Graphics
  def self.frame_count; 0; end
end
Color = Struct.new(:red, :green, :blue, :alpha)
class Window_Base; end
class Window_ChoiceList < Window_Base
  def start; end
  def command_enabled?(*); true; end
  def call_ok_handler; end
  def call_cancel_handler; end
  def draw_item(*); end
  def update; end
  def dispose; end
end
class Window_Selectable < Window_Base; end
class Window_ItemList < Window_Selectable; end
class ModMenu_CommandWindow < Window_Selectable; end
class ModMenu_DescriptionWindow < Window_Base; end
class Window_MenuCommand < Window_Selectable
  def save_enabled; !$game_system.save_disabled; end
end
class Window_BattleEnemy < Window_Selectable; end
class Window_Message < Window_Base
  def update_fiber; end
  def input_pause; end
  def input_choice
    @choice_window.start
    Fiber.yield while @choice_window.active
  end
end
class Window_BattleLog < Window_Base
  def add_text(*); end
  def replace_text(*); end
  def clear; end
  def back_to(*); end
  def back_one; end
end
class Game_Character
  attr_writer :opacity, :transparent
  def opacity; @opacity || 255; end
  def transparent; @transparent || false; end
  def update; end
  def update_position; end
end
class Game_Player < Game_Character
  def movable?; true; end
  def encounter; false; end
  def moving?; false; end
  def refresh; end
  def move_straight(*); end
  def move_diagonal(*); end
  def update_nonmoving(*); end
  def reserve_transfer(*); end
end
class Game_Event < Game_Character
  attr_reader :id
  def start; @starting = true; end
  def update_self_movement; end
  def trigger_in?(*); end
  def erase; @erased = true; end
  def check_event_trigger_auto; end
  def setup_page_settings; end
  def setup_page(*); end
  def clear_starting_flag; @starting = false; end
end
class Game_Map
  attr_accessor :map_id, :events
  def setup(*); end
  def setup_starting_event; end
  def setup_starting_map_event; end
  def change_battleback(*); end
  def update_events; end
end
class Game_CommonEvent
  def refresh; end
end
class Game_Interpreter
  attr_reader :map_id, :event_id
  def operate_value(operation, operand_type, operand)
    value = operand_type == 0 ? operand : $game_variables[operand]
    operation == 0 ? value : -value
  end
  def setup(*); end
  def run; end
  def update; end
  def execute_command; end
  def clear; end
  def command_115; end
  def setup_choices(*); end
  def operate_variable(*); end
  [101, 111, 121, 122, 125, 126, 127, 128, 201, 301, 337, 402].each do |id|
    define_method("command_#{id}") { ($gains ||= []) << [id, @params, BSMP::Loot.applying_loot] }
  end
end
class Game_Battler; end
class Game_Actor < Game_Battler; end
class Game_Enemy < Game_Battler
  def param_base(*); end
end
class Game_Party
  def item_number(*); 0; end
  def gain_item(*); end
  def items; []; end
  def all_members; []; end
  def battle_members; []; end
  def add_spirit(id); ($spirits ||= []) << [id, BSMP::WorldSync.applying_fact]; end
end
class Game_Message
  attr_accessor :choice_proc, :choice_cancel_type, :choice_enables, :choice_help,
    :choices
  def clear; end
  def add(*); end
end
class Game_Temp
  def reserve_common_event(*); end
end
class Game_Screen
  def start_flash(*); end
  def start_shake(*); end
end
class Game_Switches
  def [](*); false; end
  def []=(*); end
end
class Game_Variables
  def [](*); 0; end
  def []=(*); end
end
class Game_SelfSwitches
  def [](*); false; end
  def []=(*); end
end
class Spriteset_Map
  def create_characters; end
  def update; end
  def dispose; end
end
class Sprite_Character
  def update; end
  def dispose; end
  def update_position; end
end
class Spriteset_Battle
  def update_actors; end
end
class Scene_Base
  def scene_changing?; SceneManager.scene != self; end
  def update_basic; end
  def update; end
  def check_gameover; end
  def start; end
  def modmenu_update_hotkey; end
  def terminate; end
end
class Scene_MenuBase < Scene_Base; end
class Scene_Map < Scene_Base
  def update_call_menu; end
  def post_transfer; end
end
class Scene_Battle < Scene_Base
  [:update_for_wait, :show_normal_animation, :apply_item_effects, :execute_action,
   :battle_start, :start_actor_command_selection, :next_command, :command_escape,
   :prior_command, :update_message_open].each { |name| define_method(name) { |*args| } }
end
class Scene_Gameover < Scene_Base; end
module SceneManager
  def self.run; end
  def self.goto(*); end
  def self.scene; nil; end
  def self.scene_is?(*); false; end
end
module DataManager
  def self.save_game(*); true; end
  def self.load_game(*); end
  def self.setup_new_game; end
end
module BattleManager
  class << self
    [:battle_end, :gain_gold, :gain_drop_items, :setup, :init_members,
     :process_victory, :process_defeat, :process_escape].each do |name|
      define_method(name) { |*args| }
    end
  end
end

# RGSS native modal dialog; recorded instead of opening a desktop window.
def msgbox(message); ($message_boxes ||= []) << message; end

load File.expand_path('../../mod_loader/scripts/8 - ModLoaderTextInput.rb', __dir__)
load File.expand_path('../../mod_loader/scripts/8 - ModLoaderClipboard.rb', __dir__)
load File.expand_path('../../mod_loader/scripts/8 - ModLoaderLineInput.rb', __dir__)

load File.expand_path('../../mod_loader/scripts/8 - ModLoaderInput.rb', __dir__)
