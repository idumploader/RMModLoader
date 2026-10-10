require 'minitest/autorun'
require 'json'
require_relative 'bsmp_rgss'
require_relative 'bsmp_story_engine'
require_relative 'bsmp_story_choices'

# Run actual event command lists with the extracted game's control/data methods.
# Rendering and battle are observations; transfer completion is driven by tick.
StoryCommand = Struct.new(:code, :indent, :parameters)
module RPG
  class EventCommand < StoryCommand
    def initialize; super(0, 0, []); end
  end
end
StoryPage = Struct.new(:trigger, :list)
StoryEventData = Struct.new(:pages)
StoryCommon = Struct.new(:list)
class Game_Switches
  def initialize; @data = []; end
  def [](id); @data[id] || false; end
  def []=(id, value); @data[id] = value; end
end
class Game_Variables
  def initialize; @data = []; end
  def [](id); @data[id] || 0; end
  def []=(id, value); @data[id] = value; end
end
class Game_SelfSwitches
  def initialize; @data = {}; end
  def [](id); @data[id] || false; end
  def []=(id, value); @data[id] = value; end
end
class Game_Map
  attr_reader :interpreter
  def initialize(list)
    @map_id, @interpreter = 93, Game_Interpreter.new
    @events = {48 => Game_Event.new(list)}
  end
  def setup(id); @map_id, @events = id, ($story_peer[:maps] || {}).fetch(id, {}); end
  def setup_starting_event; false; end
end
class Game_Event
  def initialize(list)
    @event = StoryEventData.new([StoryPage.new(0, []), StoryPage.new(3, list)])
  end
  def bsmp_world_owned_event?; true; end
  def bsmp_shared_cutscene_event?; false; end
end
class Game_Player
  attr_reader :destination
  def transfer?; !!@destination; end
  def reserve_transfer(*destination); @destination = destination; end
  def perform_transfer
    $story_peer[:transfers] << @destination
    $game_map.setup(@destination[0])
    @destination = nil
  end
  def x; 22; end
  def y; 23; end
end
class StoryParty
  attr_accessor :gold
  attr_reader :items
  def initialize(gold); @gold, @items = gold, Hash.new(0); end
  def in_battle; false; end
  def members; []; end
  def gain_gold(n); @gold += n; end
  def gain_item(id, n); @items[id] = [@items[id] + n, 0].max; end
end
class Game_Message
  def initialize; clear; end
  def clear
    @choices, @choice_enables, @choice_help = [], [], {}
    @choice_cancel_type = 0
  end
  def busy?; choice?; end
  def choice?; !@choices.empty?; end
  def visible; false; end
end
class Game_Interpreter
  def get_character(id); $game_player if id == -1; end
  def command_101
    while next_event_code == 401
      @index += 1
      $story_peer[:messages] << @list[@index].parameters[0]
    end
    if next_event_code == 102
      @index += 1
      setup_choices(@list[@index].parameters)
      wait_for_message
    end
    Fiber.yield
  end
  def command_301
    $story_peer[:battles] += 1
    Fiber.yield
    @branch[@indent] = $story_peer[:outcome]
  end
  def command_205; $story_peer[:routes] << @params; Fiber.yield; end
  def command_230; Fiber.yield; end
  def command_221; $story_peer[:fadeouts] += 1; Fiber.yield; end
  def command_223; Fiber.yield; end
  def command_9000; @params[0].call; end
  # Actor/rendering/script commands are intentionally not simulated.
end
module BSMP
  def self.settings; @story_settings ||= Struct.new(:world_sync_mode).new(:blacklist); end
  def self.debug_log; end
  def self.log(*); end
  def self.host?; $story_peer[:id] == 1; end
  module Runtime
    def self.network_running?; $story_peer[:network]; end
    def self.send_packet(packet)
      $story_peer[:packets] << BasicNetworkPacket.new(packet.type, $story_peer[:id], packet.data)
    end
  end
  module MapAuthority
    def self.map_owner_here?; $story_peer[:owner]; end
    def self.sender_owns_map?(*); true; end # Real route authority tested separately.
  end
end
%w[i18n config network/protocol session world/world_policy world/world_snapshot world/world_sync inventory/loot story/gate_profiles story/ready_gate story/story_interpreter story/story_votes story/story_sequence story/autorun_mirror story/gate_sessions story/spatial_gates story/story_gates world/event_access story/story_admission].each do |name|
  load File.expand_path("../../mod_loader/bsmp/#{name}.rb", __dir__)
end

class StoryWorldTest < Minitest::Test
  S = BSMP::StoryInterpreter
  A = BSMP::AutorunMirror
  V = BSMP::StoryVotes
  Q = BSMP::StorySequence
  G = BSMP::GateSessions
  R = BSMP::ReadyGate
  P = BSMP::Protocol
  DATA = JSON.parse(File.read(File.expand_path('../fixtures/bsmp_story_map093.json', __dir__)))

  def setup
    BSMP::WorldPolicy.applied_mode = nil
    BSMP.settings.world_sync_mode = :blacklist
    $data_common_events = []
    DATA.each { |id, rows| $data_common_events[id.to_i] = StoryCommon.new(commands(rows)) unless id == 'root' }
    $data_items = (0..200).to_a
    $game_actors = []
    @peers = []
  end

  def commands(rows); rows.map { |row| StoryCommand.new(*row) }; end

  def peer(id, owner, outcome = 2, list = commands(DATA['root']))
    p = { :id => id, :owner => owner, :outcome => outcome, :network => true,
      :variables => Game_Variables.new, :switches => Game_Switches.new,
      :self_switches => Game_SelfSwitches.new, :party => StoryParty.new(id * 1000),
      :player => Game_Player.new, :map => Game_Map.new(list), :list => list,
      :packets => [], :transfers => [], :messages => [], :routes => [],
      :battles => 0, :fadeouts => 0, :story => {}, :autorun => {},
      :message => Game_Message.new,
      :sequence_state => { :@states => {} },
      :spatial_state => {},
      :admission_state => { :@checks => {} },
      :gate_state => { :@local => {}, :@host_requests => {}, :@rounds => {}, :@serial => 0 },
      :ready_state => { :@host_sets => {}, :@progress => {}, :@completed => {} },
      :votes_state => { :@ballots => {}, :@runs => {}, :@departed => [] } }
    @peers << p
    select(p)
    S.reset
    A.reset
    V.reset
    Q.reset
    G.reset
    R.reset
    BSMP::StoryAdmission.reset
    BSMP::WorldSync.apply_fact do
      {1 => 8, 2 => 9, 3 => 66, 4 => 3, 5 => 2, 15 => 4, 67 => 5}.each { |k,v| $game_variables[k] = v }
      $game_switches[1435] = true
    end
    save(p)
    p
  end

  def save(p)
    [[:story, S], [:autorun, A], [:votes_state, V], [:sequence_state, Q], [:gate_state, G], [:ready_state, R], [:spatial_state, BSMP::SpatialGates], [:admission_state, BSMP::StoryAdmission]].each do |key, mod|
      p[key] = Hash[mod.instance_variables.map { |name| [name, mod.instance_variable_get(name)] }]
    end
  end

  def select(p)
    save($story_peer) if $story_peer && @peers.include?($story_peer)
    $story_peer = p
    $game_map, $game_player, $game_party = p.values_at(:map, :player, :party)
    $game_variables, $game_switches, $game_self_switches = p.values_at(:variables, :switches, :self_switches)
    $game_message = p[:message]
    $game_temp = Struct.new(:fade_type).new
    BSMP::Runtime.server = Struct.new(:server_user_id).new(1)
    BSMP::Session.instance_variable_set(:@role, p[:id] == 1 ? :host : :guest)
    BSMP::Runtime.client = Struct.new(:server_user_id).new(1) unless BSMP.host?
    BSMP::Session.instance_variable_set(:@local_id, p[:id])
    BSMP::Session.instance_variable_set(:@peers, Hash[@peers.reject { |other| other == p }.map { |other| [other[:id], true] }])
    players = Hash[@peers.reject { |other| other == p }.map { |other|
      [other[:id], Struct.new(:map_id).new(other[:map].map_id)] }]
    BSMP::Runtime.players = Struct.new(:bsmp_players).new(players)
    [[:story, S], [:autorun, A], [:votes_state, V], [:sequence_state, Q], [:gate_state, G], [:ready_state, R], [:spatial_state, BSMP::SpatialGates], [:admission_state, BSMP::StoryAdmission]].each do |key, mod|
      mod.instance_variables.each { |name| mod.remove_instance_variable(name) }
      p[key].each { |name, value| mod.instance_variable_set(name, value) }
    end
    # New peers start with fresh state, before calling reset.
    S.instance_variable_set(:@runs, {}) unless S.instance_variable_get(:@runs)
  end

  def start(author)
    select(author)
    $game_map.interpreter.setup(author[:list], 48)
    tick(author)
  end

  def tick(p)
    select(p)
    $game_map.setup_starting_event unless $game_map.interpreter.running?
    $game_map.interpreter.update
    $game_player.perform_transfer if $game_player.transfer?
  end

  def finish(p)
    1500.times do
      tick(p)
      return unless p[:map].interpreter.running?
    end
    flunk "peer #{p[:id]} did not finish"
  end

  def flush
    @offsets ||= Hash.new(0)
    @peers.each do |from|
      packets = from[:packets][@offsets[from[:id]]..-1]
      @offsets[from[:id]] = from[:packets].size
      packets.each do |packet|
        @peers.each do |to|
          next if to == from
          recipient = packet.instance_variable_get(:@recipient)
          next if recipient && recipient != to[:id]
          next if packet.type == P::GATE_SESSION && !recipient && to[:id] != 1
          select(to)
          if packet.type == P::GATE_SESSION
            recipient ? G.receive_reply(packet) : G.receive_request(packet)
          else
            BSMP::Events.on_packet(packet)
          end
        end
      end
    end
  end

  def deliver(from, to, packets = from[:packets])
    select(to)
    packets.each { |packet| BSMP::Events.on_packet(packet) }
  end

  def assert_arrived(p)
    assert_equal [[169, 22, 23, 8]], p[:transfers]
    assert_equal 169, p[:variables][3]
    assert_equal 1, p[:party].items[159]
    assert_equal 1, p[:fadeouts]
    assert_equal 1, p[:messages].count { |s| s.include?('Никакой реакции') }
    refute p[:map].interpreter.running?
  end

  def wait_for_vote(p)
    100.times do
      tick(p)
      return p[:message].bsmp_story_vote if p[:message].bsmp_story_vote
    end
    flunk "peer #{p[:id]} did not reach a choice"
  end

  # Window/message fiber and the full highlight delay are tested in the UI suite.
  def complete_vote_display(p)
    select(p)
    ballot = p[:message].bsmp_story_vote
    refute_nil ballot.result
    p[:message].choice_proc.call(ballot.result)
    p[:message].clear
  end

end
