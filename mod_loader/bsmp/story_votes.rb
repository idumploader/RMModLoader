# Voting policy and wire state for profiled StoryInterpreter runs. The author
# counts one vote per captured participant, waits for all, and resolves ties.
# UI never writes an interpreter branch until the result has been displayed.
module BSMP
  module StoryVotes
    class Ballot
      attr_reader :author, :token, :key, :members, :original_members, :options,
        :cancel_index, :votes, :result
      attr_accessor :cancelled

      def initialize(author, token, key, members, options, cancel_index)
        @author, @token, @key = author, token, key
        @members, @original_members = members.dup, members.dup
        @options, @cancel_index, @votes = options, cancel_index, {}
        @result = options.empty? ? -1 : nil
        @cancelled = false
      end

      def enabled?(index)
        index.is_a?(Integer) && index >= 0 && @options[index] && @options[index][2]
      end

      def can_cast?(peer, index)
        !@cancelled && @result.nil? && @members.include?(peer) &&
          !@votes.key?(peer) && enabled?(index)
      end

      def cast(peer, index)
        @votes[peer] = index if can_cast?(peer, index)
      end

      def complete?
        @members.all? { |peer| @votes.key?(peer) }
      end

      def leaders
        counts = Hash.new(0)
        @votes.each_value { |index| counts[index] += 1 }
        counts.keys.select { |index| counts[index] == counts.values.max }.sort
      end

      def can_resolve?(index)
        !@cancelled && @result.nil? && complete? && leaders.include?(index)
      end

      def resolve(index)
        @result = index if can_resolve?(index)
      end

      def drop(peer)
        @members.delete(peer)
        @votes.delete(peer)
      end

      def tie?
        !@cancelled && @result.nil? && complete? && leaders.size > 1
      end
    end

    @ballots, @runs = {}, {}
    @departed = []

    def self.capture_members(run)
      run[:author] = run[:source] || Session.local_id
      return if run[:mirror]
      peers = Runtime.players.bsmp_players.select { |id, player| player.map_id == run[:map] }.keys
      run[:participants] ||= ([run[:author]] + peers).uniq - @departed
      @runs[[run[:author], run[:token]]] = run
    end

    def self.encode(token, key, operation, payload)
      StoryInterpreter.encode(token, key, operation, payload)
    end

    def self.decode(packet)
      message = StoryInterpreter.decode_envelope(packet)
      return unless message
      token, key, operation, payload = message
      return if token.empty? || key.empty? || !payload.is_a?(Array)
      if operation == 'open'
        return unless payload.size == 3
        members, options, cancel_index = payload
        return unless members.is_a?(Array) && members.size.between?(1, 128) &&
          members.all? { |id| id.is_a?(Integer) && id > 0 } && members.uniq == members
        return unless options.is_a?(Array) && options.size <= 100 && options.all? { |entry|
          entry.is_a?(Array) && entry.size == 3 && entry[0].is_a?(String) &&
            entry[0].bytesize <= 4096 && entry[1].is_a?(Integer) &&
            [true, false].include?(entry[2]) }
        return unless options.empty? || options.any? { |entry| entry[2] }
        return unless cancel_index.is_a?(Integer) && cancel_index >= -1 && cancel_index < options.size
        return if cancel_index >= 0 && !options[cancel_index][2]
      else
        return unless ['cast', 'result', 'drop'].include?(operation) && payload.size == 2 &&
          payload.all? { |value| value.is_a?(Integer) } && payload[0] > 0 && payload[1] >= 0
      end
      message
    end

    def self.allowed?(packet)
      message = decode(packet)
      return false unless message
      token, key, operation, payload = message
      author = operation == 'open' ? packet.from_id : payload[0]
      return false unless StoryInterpreter.author_active?(author, token)
      ballot = @ballots[[author, token, key]]
      case operation
      when 'open'
        !ballot && payload[0].include?(author)
      when 'cast'
        ballot && ballot.can_cast?(packet.from_id, payload[1])
      when 'result'
        ballot && packet.from_id == author && ballot.can_resolve?(payload[1])
      when 'drop'
        ballot && packet.from_id == author && payload[1] != author &&
          ballot.original_members.include?(payload[1]) && ballot.result.nil?
      end
    end

    def self.send_message(ballot, operation, payload)
      Runtime.send_packet(BasicNetworkPacket.new(Protocol::STORY_VOTE, 0,
        encode(ballot.token, ballot.key, operation, payload)))
    end

    def self.receive(packet)
      return unless Runtime.network_running? && allowed?(packet)
      token, key, operation, payload = decode(packet)
      if operation == 'open'
        ballot = Ballot.new(packet.from_id, token, key, *payload)
        @departed.each { |id| ballot.drop(id) }
        @ballots[[packet.from_id, token, key]] = ballot
      else
        ballot = @ballots[[payload[0], token, key]]
        case operation
        when 'cast' then ballot.cast(packet.from_id, payload[1])
        when 'result' then ballot.resolve(payload[1])
        when 'drop' then ballot.drop(payload[1])
        end
        resolve_majority(ballot)
      end
    end

    def self.resolve_majority(ballot)
      return unless ballot.author == Session.local_id && !ballot.cancelled && ballot.result.nil?
      return unless ballot.complete? && ballot.leaders.size == 1
      resolve(ballot, ballot.leaders.first)
    end

    def self.resolve(ballot, index)
      return false unless ballot.author == Session.local_id && ballot.can_resolve?(index)
      send_message(ballot, 'result', [ballot.author, index])
      ballot.resolve(index)
      true
    end

    def self.submit(ballot, index)
      return false unless Runtime.network_running?
      peer = Session.local_id
      return resolve(ballot, index) if ballot.tie? && peer == ballot.author
      return false unless ballot.can_cast?(peer, index)
      # Send before applying: our last local vote can immediately produce result.
      send_message(ballot, 'cast', [ballot.author, index])
      ballot.cast(peer, index)
      resolve_majority(ballot)
      true
    end

    def self.input_enabled?(ballot, index)
      peer = Session.local_id
      if ballot.tie?
        peer == ballot.author && ballot.leaders.include?(index)
      else
        ballot.can_cast?(peer, index)
      end
    end

    def self.status(ballot)
      return BSMP.t('bsmp.vote_result') unless ballot.result.nil?
      if ballot.tie?
        BSMP.t(ballot.author == Session.local_id ? 'bsmp.vote_tie_choose' : 'bsmp.vote_tie_wait')
      else
        key = ballot.votes.key?(Session.local_id) ? 'bsmp.vote_wait' : 'bsmp.vote_progress'
        BSMP.t(key) % [ballot.votes.size, ballot.members.size]
      end
    end

    def self.open(run, key, options, cancel_index)
      members = run[:participants] - @departed
      ballot = Ballot.new(run[:author], run[:token], key, members, options, cancel_index)
      packet = BasicNetworkPacket.new(Protocol::STORY_VOTE, run[:author],
        encode(run[:token], key, 'open', [members, options, cancel_index]))
      raise StoryInterpreter::Cancelled, 'invalid voting menu' unless allowed?(packet)
      @ballots[[run[:author], run[:token], key]] = ballot
      BSMP.debug_log { "story vote run=#{run[:token]} key=#{key} members=#{members.inspect}" }
      Runtime.send_packet(packet)
      ballot
    end

    def self.await(run, key)
      identity = [run[:author], run[:token], key]
      StoryInterpreter.await_author(run, 'missing voting menu') { @ballots.key?(identity) }
      @ballots[identity]
    end

    def self.finish(run)
      finish_author(run[:author], run[:token])
    end

    def self.finish_author(author, token)
      @runs.delete([author, token])
      @ballots.delete_if do |identity, ballot|
        next false unless identity[0, 2] == [author, token]
        ballot.cancelled = true if ballot.result.nil?
        true
      end
    end

    def self.peer_left(id)
      @departed << id unless @departed.include?(id)
      @runs.each_value { |run| run[:participants].delete(id) }
      @ballots.each_value do |ballot|
        next unless ballot.result.nil?
        if ballot.author == id
          ballot.cancelled = true
        elsif ballot.members.include?(id)
          send_message(ballot, 'drop', [ballot.author, id]) if ballot.author == Session.local_id
          ballot.drop(id)
          resolve_majority(ballot)
        end
      end
    end

    def self.reset
      @ballots.each_value { |ballot| ballot.cancelled = true }
      @ballots, @runs, @departed = {}, {}, []
    end

    # BS2 ChoiceEX's callback only maps a visible row onto @branch[@indent].
    # Preserve that mapping, including filtered/merged choices and cancellation.
    # Restore the branch immediately; this inspection does not select a branch.
    def self.menu(interpreter)
      message = $game_message
      return [[], -1] if message.choices.empty?
      branch = interpreter.instance_variable_get(:@branch)
      indent = interpreter.instance_variable_get(:@indent)
      had_branch, previous = branch.key?(indent), branch[indent]
      options = message.choices.each_with_index.map do |label, index|
        message.choice_proc.call(index)
        [label.dup, branch[indent], !!message.choice_enables[index]]
      end
      cancel_index = -1
      if message.choice_cancel_type > 0 && message.choice_enables[options.size]
        message.choice_proc.call(options.size)
        cancel_index = options.index { |entry| entry[1] == branch[indent] }
        unless cancel_index
          cancel_index = options.size
          options << [BSMP.t('bsmp.menu_cancel'), branch[indent], true]
        end
      end
      [options, cancel_index]
    ensure
      had_branch ? branch[indent] = previous : branch.delete(indent) if branch
    end

    def self.install_menu(ballot, interpreter, local_options)
      message = $game_message
      indent = interpreter.instance_variable_get(:@indent)
      branch = interpreter.instance_variable_get(:@branch)
      if ballot.options.empty?
        message.choices.clear
        branch[indent] = -1
        return
      end
      # Keep translated labels when the same branch exists on this peer. The
      # author's branch set and enablement define this shared story decision.
      labels = ballot.options.map do |entry|
        local = local_options.find { |row| row[1] == entry[1] }
        local ? local[0] : entry[0]
      end
      message.choices.replace(labels)
      message.choice_enables = ballot.options.map { |entry| entry[2] } + [ballot.cancel_index >= 0]
      message.choice_cancel_type = ballot.cancel_index >= 0 ? 1 : 0
      help = message.choice_help
      message.choice_help = {}
      ballot.options.each_with_index do |entry, index|
        local_index = local_options.index { |row| row[1] == entry[1] }
        message.choice_help[index] = help[local_index] if local_index && help.key?(local_index)
      end
      message.choice_proc = proc { |index| branch[indent] = ballot.options[index][1] }
      message.bsmp_story_vote = ballot
    end

    Events.register(Protocol::STORY_VOTE, method(:receive), :allow => method(:allowed?))
    Session.on(:peer_left) { |id| peer_left(id) }
    Session.on(:peer_joined) { |id, name| @departed.delete(id) }
    Session.on(:disconnected) { |reason| reset }
  end
end

class Game_Message
  attr_accessor :bsmp_story_vote
  alias bsmp_vote_message_clear clear
  def clear
    bsmp_vote_message_clear
    @bsmp_story_vote = nil
  end
end

class Game_Interpreter
  alias bsmp_vote_setup_choices setup_choices
  def setup_choices(params)
    run = bsmp_story_run
    return bsmp_vote_setup_choices(params) unless run
    key = BSMP::StoryInterpreter.next_key(run, @bsmp_story_path, @index, 'choice')
    ballot = BSMP::StoryVotes.await(run, key) if run[:mirror]
    bsmp_vote_setup_choices(params)
    options, cancel_index = BSMP::StoryVotes.menu(self)
    ballot ||= BSMP::StoryVotes.open(run, key, options, cancel_index)
    BSMP::StoryVotes.install_menu(ballot, self, options)
  end
end
