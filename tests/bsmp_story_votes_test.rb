require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class StoryVotesTest < Minitest::Test
  V = BSMP::StoryVotes
  S = BSMP::StoryInterpreter
  P = BSMP::Protocol
  OPTIONS = [['First', 0, true], ['Second', 1, true], ['Third', 2, true]]

  def setup
    S.reset
    V.reset
    @sent = []
    @run = { :author => 42, :token => 'run', :participants => [42, 77, 88] }
    S.observe_start(BasicNetworkPacket.new(P::AUTORUN_START, 42, '108;1;1;run'))
  end

  def as(peer)
    BSMP::Session.stub(:local_id, peer) do
      BSMP::Runtime.stub(:network_running?, true) do
        BSMP::Runtime.stub(:send_packet, proc { |p| @sent << p }) { yield }
      end
    end
  end

  def open(members = [42, 77, 88], options = OPTIONS, cancel_index = -1)
    @run[:participants] = members
    as(42) { V.open(@run, 'root:1:choice:1', options, cancel_index) }
  end

  def packet(peer, kind, payload, key = 'root:1:choice:1')
    BasicNetworkPacket.new(P::STORY_VOTE, peer, V.encode('run', key, kind, payload))
  end

  def cast(ballot, peer, index)
    as(42) { V.receive(packet(peer, 'cast', [42, index])) }
  end

  def test_wire_bytes_and_malformed_packets
    bytes = ['020401017201016b010463617374020200540002'].pack('H*')
    assert_equal bytes, V.encode('r', 'k', 'cast', [42, 1])
    assert_equal ['r', 'k', 'cast', [42, 1]], V.decode(BasicNetworkPacket.new(P::STORY_VOTE, 77, bytes))
    (0...bytes.bytesize).each { |n| assert_nil V.decode(BasicNetworkPacket.new(P::STORY_VOTE, 77, bytes[0, n])) }
    [['cast', [42, -1]], ['open', [[42, 42], OPTIONS, -1]],
     ['open', [[42], [['No', 0, false]], -1]], ['open', [[42], OPTIONS, 5]]].each do |kind, payload|
      assert_nil V.decode(packet(42, kind, payload))
    end
  end

  def test_majority_waits_for_everyone_then_publishes_once
    ballot = open
    as(42) { assert V.submit(ballot, 1) }
    cast(ballot, 77, 1)
    assert_nil ballot.result # Already a majority, but the slow voter still gets a turn.
    assert_equal 2, ballot.votes.size
    as(42) { refute V.allowed?(packet(42, 'result', [42, 1])) }
    cast(ballot, 88, 0)
    assert_equal 1, ballot.result
    cast(ballot, 88, 2)
    assert_equal 1, @sent.count { |p| V.decode(p)[2] == 'result' }
    as(77) { refute V.submit(ballot, 0) }
  end

  def test_two_player_tie_needs_author_to_choose_a_leading_option
    ballot = open([42, 77])
    as(42) { V.submit(ballot, 0) }
    cast(ballot, 77, 1)
    assert ballot.tie?
    assert_nil ballot.result
    as(77) { refute V.submit(ballot, 1) }
    as(42) do
      refute V.input_enabled?(ballot, 2)
      refute V.submit(ballot, 2)
      assert V.submit(ballot, 1)
    end
    assert_equal 1, ballot.result
  end

  def test_tie_can_exclude_authors_original_vote
    ballot = open([42, 1, 2, 3, 4])
    as(42) { V.submit(ballot, 2) }
    [[1, 0], [2, 0], [3, 1], [4, 1]].each { |id, index| cast(ballot, id, index) }
    assert_equal [0, 1], ballot.leaders
    as(42) do
      refute V.submit(ballot, 2)
      assert V.submit(ballot, 0)
    end
  end

  def test_one_vote_per_member_and_disabled_options
    ballot = open([42, 77], [['Enabled', 0, true], ['Disabled', 1, false]])
    cast(ballot, 999, 0)
    cast(ballot, 77, 1)
    assert_empty ballot.votes
    cast(ballot, 77, 0)
    cast(ballot, 77, 1)
    assert_equal({77 => 0}, ballot.votes)
  end

  def test_departure_reduces_the_bar_and_author_departure_cancels
    ballot = open
    as(42) { V.submit(ballot, 0) }
    cast(ballot, 77, 0)
    as(42) { V.peer_left(88) }
    assert_equal [42, 77], ballot.members
    assert_equal 0, ballot.result
    assert_equal ['drop', 'result'], @sent.last(2).map { |p| V.decode(p)[2] }
    other = as(42) { V.open(@run, 'next', OPTIONS, -1) }
    as(77) { V.peer_left(42) }
    assert other.cancelled
    assert_nil other.result
  end

  def test_duplicate_open_cannot_replace_votes_and_wrong_author_cannot_resolve
    ballot = open([42, 77])
    cast(ballot, 77, 0)
    as(42) do
      V.receive(packet(42, 'open', [[42, 77], OPTIONS, -1]))
      refute V.allowed?(packet(77, 'result', [42, 0]))
      refute V.allowed?(packet(77, 'drop', [42, 42]))
    end
    assert_equal({77 => 0}, ballot.votes)
  end

  def test_capture_members_survives_transfer_and_does_not_add_rejoining_peer
    run = { :map => 93, :token => 'run', :mirror => false }
    player = Struct.new(:map_id)
    players = Struct.new(:bsmp_players).new({77 => player.new(93), 88 => player.new(66)})
    BSMP::Runtime.stub(:players, players) { as(42) { V.capture_members(run) } }
    assert_equal [42, 77], run[:participants]
    players.bsmp_players[77].map_id = 169
    assert_equal [42, 77], run[:participants]
    as(42) { V.peer_left(77) }
    BSMP::Session.emit(:peer_joined, 77, 'Back')
    assert_equal [42], run[:participants]
  end

  def test_filtered_merged_choices_and_cancel_keep_real_branch_ids
    $game_message = Game_Message.new
    $game_message.choices = ['Visible branch 1', 'Merged branch 6', 'Disabled branch 9']
    $game_message.choice_enables = [true, true, false, true]
    $game_message.choice_cancel_type = 5
    $game_message.choice_help = {1 => ['Help for six']}
    interpreter = Game_Interpreter.new
    branch = {0 => :previous}
    interpreter.instance_variable_set(:@branch, branch)
    interpreter.instance_variable_set(:@indent, 0)
    $game_message.choice_proc = proc { |index| branch[0] = [1, 6, 9, 4][index] }
    options, cancel_index = V.menu(interpreter)
    assert_equal :previous, branch[0]
    assert_equal [1, 6, 9, 4], options.map { |row| row[1] }
    assert_equal 3, cancel_index
    ballot = open([42, 77], options, cancel_index)
    V.install_menu(ballot, interpreter, options)
    assert_equal ['Help for six'], $game_message.choice_help[1]
    assert_equal :previous, branch[0]
    $game_message.choice_proc.call(1)
    assert_equal 6, branch[0]
    $game_message.choice_proc.call(3)
    assert_equal 4, branch[0]
  end

  def test_cancel_redirects_to_existing_answer_without_extra_row
    $game_message = Game_Message.new
    $game_message.choices = ['Yes', 'No']
    $game_message.choice_enables = [true, true, true]
    $game_message.choice_cancel_type = 2
    interpreter = Game_Interpreter.new
    branch = {}
    interpreter.instance_variable_set(:@branch, branch)
    interpreter.instance_variable_set(:@indent, 0)
    $game_message.choice_proc = proc { |index| branch[0] = [0, 1, 1][index] }
    options, cancel_index = V.menu(interpreter)
    assert_equal 2, options.size
    assert_equal 1, cancel_index
    assert_empty branch
  end

  def test_reset_cancels_open_windows_and_discards_old_votes
    ballot = open
    V.reset
    assert ballot.cancelled
    as(42) { refute V.submit(ballot, 0) }
    as(42) { refute V.allowed?(packet(77, 'cast', [42, 0])) }
  end
end
