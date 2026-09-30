require 'minitest/autorun'
require 'ostruct'
require_relative 'support/bsmp_rgss'

module Vocab
  ObtainItem = '%s received'
end

module RPG
  class BaseItem
    attr_reader :id
    def initialize(id); @id = id; end
    def name; 'Test item'; end
  end
  class Item < BaseItem
    attr_accessor :key
    def key_item?; !!@key; end
  end
  class Weapon < BaseItem; end
  class Armor < BaseItem; end
end

load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class LootParty < Game_Party
  def initialize; @stock = Hash.new(0); end
  def bsmp_trade_gain_item(item, amount, include_equip = false); @stock[item] += amount; end
  def bsmp_trade_item_number(item); @stock[item]; end
  def max_item_number(item); 99; end
  def items; @stock.keys.select { |item| item.is_a?(RPG::Item) }; end
  def in_battle; false; end
end

class BSMPLootTest < Minitest::Test
  L = BSMP::Loot
  P = BSMP::Protocol
  def setup
    BSMP.settings.reset
    L.reset_session
    @item, @key, @weapon = RPG::Item.new(1), RPG::Item.new(2), RPG::Weapon.new(1)
    @key.key = true
    $data_items, $data_weapons, $data_armors = [nil, @item, @key], [nil, @weapon], []
    $game_party = LootParty.new
    $game_map = OpenStruct.new(:map_id => 8)
    @packets, @direct = [], []
    @server = Object.new
    direct = @direct
    @server.define_singleton_method(:send_control) { |peer, type, data| direct << [peer, type, data] }
    @server.define_singleton_method(:clients) { [OpenStruct.new(:user_id => 2), OpenStruct.new(:user_id => 3)] }
    BSMP::Runtime.server = @server
    $gains = []
  end

  def single
    BSMP.settings.loot_mode = :single
    L.capture_mode
  end

  def network(host = true)
    BSMP.stub(:host?, host) do
      BSMP::Runtime.stub(:network_running?, true) do
        BSMP::Runtime.stub(:send_packet, proc { |packet| @packets << packet }) { yield }
      end
    end
  end

  def command(type, id, amount, options = {})
    interpreter = Game_Interpreter.new
    interpreter.instance_variable_set(:@event_id, options.fetch(:event, 5))
    interpreter.instance_variable_set(:@bsmp_local_ce, options[:local])
    interpreter.instance_variable_set(:@bsmp_personal_loot, options[:personal])
    interpreter.instance_variable_set(:@bsmp_autorun_context, options[:story])
    interpreter.bsmp_run_gain([:command_126, :command_127, :command_128, :command_125][type],
      type == 3 ? [0, 0, amount] : [id, 0, 0, amount, false])
  end

  def test_default_is_everyone_and_session_captures_the_host_choice
    assert_equal :everyone, L.mode
    single
    BSMP.settings.loot_mode = :everyone
    assert_equal :single, L.mode
    refute L.shared_gain?(0, 1)
    refute L.shared_gain?(1, 1)
    assert L.shared_gain?(0, 2)
    assert L.shared_gain?(3, 0)
    BSMP::Session.emit(:disconnected, :left)
    assert_equal :everyone, L.mode
  end

  def test_claim_codec_exact_bytes_and_invalid_data
    assert_equal '1;1;2;8;5', L::Message.encode([1, 1, 2, 8, 5])
    assert_equal [1, 1, 2, 8, 5], L::Message.decode('1;1;2;8;5', true)
    assert_equal [0, 2, 1], L::Message.decode('0;2;1')
    ['0;999;1', '0;1;0', '0;1;-1', '0;1;1;extra', '3;1;1', '4;1;1', '0;1;3x'].each do |data|
      assert_nil L::Message.decode(data)
    end
  end

  def test_single_copy_guest_chest_rewards_only_the_winning_guest
    single
    network do
      L.on_loot_claim(BasicNetworkPacket.new(P::LOOT_CLAIM, 2, '1;1;1;8;5'))
      L.on_loot_claim(BasicNetworkPacket.new(P::LOOT_CLAIM, 3, '1;1;1;8;5'))
    end
    assert_equal [[2, P::LOOT_GAIN, '1;1;1']], @direct
    assert_empty @packets
    assert_empty $gains
  end

  def test_default_chest_and_single_mode_keys_still_reach_everyone
    [:everyone, :single].each do |mode|
      L.reset_session
      BSMP.settings.loot_mode = mode
      L.capture_mode
      @packets.clear
      $gains.clear
      network { L.on_loot_claim(BasicNetworkPacket.new(P::LOOT_CLAIM, 2, '0;2;1;8;5')) }
      assert_equal ['0;2;1'], @packets.map(&:data)
      assert_equal [[126, [2, 0, 0, 1], true]], $gains
    end
  end

  def test_host_keeps_ordinary_pickup_without_broadcast_and_key_is_shared
    single
    network { command(0, 1, 2); command(0, 2, 1) }
    assert_equal 2, $gains.size
    assert_equal ['0;2;1'], @packets.map(&:data)
  end

  def test_guest_shared_gain_is_validated_before_relay_and_has_no_echo
    single
    network do
      L.receive_shared_gain(BasicNetworkPacket.new(P::LOOT_GAIN, 2, '0;1;1'))
      assert_empty $gains
      assert_empty @direct
      L.receive_shared_gain(BasicNetworkPacket.new(P::LOOT_GAIN, 2, '0;2;1'))
    end
    assert_equal [[3, P::LOOT_GAIN, '0;2;1']], @direct
    assert_equal 1, $gains.size
    assert_empty @packets
  end

  def test_story_viewer_skips_ordinary_grant_but_keeps_keys_and_personal_refills
    single
    mirror = { :story => {}, :mirror => true }
    network(false) do
      command(0, 1, 2, :local => true, :story => mirror)
      command(0, 1, 2, :story => { :mirror => true }) # unprofiled mirror, same rule
      assert_empty $gains
      command(0, 2, 1, :local => true, :story => mirror)
      command(0, 1, 5, :local => true, :personal => true, :story => mirror)
      command(0, 1, 3, :local => true, :story => { :story => {}, :mirror => false })
    end
    assert_equal [2, 1, 1], $gains.map { |row| row[1][0] }
    assert_empty @packets
  end

  def test_policy_snapshot_adopts_mode_and_adds_current_keys_once
    single
    $game_party.gain_item(@key, 1)
    $game_party.gain_item(@item, 7)
    assert_equal 'single;2,1', L.dump_policy
    data = L.dump_policy
    $game_party = LootParty.new
    L.reset_session
    2.times { L.load_policy(data) }
    assert_equal :single, L.mode
    assert_equal 1, $game_party.item_number(@key)
    assert_equal 0, $game_party.item_number(@item)
    L.load_policy('single;1,99;2,9999')
    assert_equal 0, $game_party.item_number(@item)
    assert_equal 99, $game_party.item_number(@key)
  end

  def test_battle_drops_follow_item_policy_while_host_keeps_the_rolled_rewards
    single
    $game_troop = OpenStruct.new(:make_drop_items => [@item, @key, @weapon])
    $game_message = Game_Message.new
    network do
      BSMP::Battle.stub(:host_session?, true) { BattleManager.gain_drop_items }
    end
    assert_equal [1, 1, 1], [@item, @key, @weapon].map { |item| $game_party.item_number(item) }
    assert_equal ['0;2;1'], @packets.map(&:data)
  end
end
