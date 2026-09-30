# Before any shared page executes, its author gathers matching command manifests.
# Only fingerprints cross the wire; scripts and commands always execute locally.
module BSMP
  module StoryAdmission
    class Rejected < StoryInterpreter::Cancelled; end
    @checks = {}

    def self.command_data(list)
      list.map { |command| [command.code, command.indent, command.parameters] }
    end

    def self.checksum(value)
      bytes = ''.force_encoding('ASCII-8BIT')
      EventAccess.signature_bytes(bytes, EventAccess.canonical(value))
      Zlib.crc32(bytes)
    end

    # Include comments and text: they occupy the indices used by story decisions.
    # Follow all explicit CE calls, including inactive branches, once per CE.
    def self.manifest(target)
      map, event, page = target
      return [[0, nil]] unless $game_map && $game_map.map_id == map
      definition = AutorunMirror.pages($game_map.events[event])[page]
      return [[0, nil]] unless definition
      result = [[0, checksum([definition.trigger, command_data(definition.list)])]]
      lists, seen = [definition.list], {}
      until lists.empty?
        lists.shift.each do |command|
          next unless command.code == 117
          id = command.parameters[0]
          next if seen[id]
          seen[id] = true
          raise StoryInterpreter::Cancelled, 'too many common events in story' if seen.size > 2000
          ce = $data_common_events[id]
          result << [id, ce ? checksum(command_data(ce.list)) : nil]
          lists << ce.list if ce
        end
      end
      result.sort_by { |row| row[0] }
    end

    def self.difference(expected, actual)
      expected.each do |id, digest|
        other = actual.assoc(id)
        return id if (id == 0 && digest.nil?) || !other || digest != other[1]
      end
      extra = actual.find { |row| !expected.assoc(row[0]) }
      extra && extra[0]
    end

    def self.encode(token, key, operation, payload)
      StoryInterpreter.encode(token, key, operation, payload)
    end

    def self.decode(packet)
      message = StoryInterpreter.decode_envelope(packet)
      return unless message
      token, key, operation, payload = message
      return unless !token.empty? && token.bytesize <= 128 && key =~ /\A\d{1,5}\z/ && payload.is_a?(Array)
      case operation
      when 'open'
        return unless payload.size == 3
        target, autorun, entries = payload
        return unless target.is_a?(Array) && target.size == 3 &&
          target.all? { |n| n.is_a?(Integer) } && target[0] > 0 && target[1] > 0 && target[2] >= 0
        return unless autorun == true || autorun == false
        return unless entries.is_a?(Array) && entries.size.between?(1, 2001) && entries.all? { |row|
          row.is_a?(Array) && row.size == 2 && row[0].is_a?(Integer) && row[0] >= 0 &&
          (row[1].nil? || (row[1].is_a?(Integer) && row[1].between?(0, 0xffffffff))) }
        ids = entries.map { |row| row[0] }
        return unless ids.first == 0 && ids == ids.uniq.sort
      when 'report'
        return unless payload.size == 2 && payload[0].is_a?(Integer) && payload[0] > 0 &&
          (payload[1].nil? || (payload[1].is_a?(Integer) && payload[1] >= 0))
      when 'result'
        return unless payload.size == 3 && payload.all? { |n| n.is_a?(Integer) && n >= 0 } &&
          payload[0] > 0 && (payload[1] > 0 || payload[2] == 0)
      else
        return
      end
      message
    end

    def self.allowed?(packet)
      message = decode(packet)
      return false unless message
      token, key, operation, payload = message
      author = operation == 'open' ? packet.from_id : payload[0]
      return false unless StoryInterpreter.author_active?(author, token)
      state = @checks[[author, token, key]]
      case operation
      when 'open'
        members = StorySequence.members_for(author, token)
        !state && members && members.include?(author)
      when 'report'
        state && !state[:result] && state[:members].include?(packet.from_id) &&
          !state[:reports].key?(packet.from_id)
      when 'result'
        state && !state[:result] && packet.from_id == author &&
          (payload[1] == 0 ? complete?(state) : state[:reports][payload[1]] == payload[2])
      end
    end

    def self.new_state(author, token, key, target, autorun, entries, members)
      { :author => author, :token => token, :key => key, :target => target,
        :autorun => autorun, :manifest => entries, :members => members.dup,
        :reports => {author => difference(entries, entries)} }
    end

    def self.send_message(state, operation, payload)
      Runtime.send_packet(BasicNetworkPacket.new(Protocol::STORY_ADMISSION, 0,
        encode(state[:token], state[:key], operation, payload)))
    end

    def self.receive(packet)
      return unless Runtime.network_running? && allowed?(packet)
      token, key, operation, payload = decode(packet)
      if operation == 'open'
        target, autorun, entries = payload
        @checks[[packet.from_id, token, key]] = new_state(packet.from_id, token, key,
          target, autorun, entries, StorySequence.members_for(packet.from_id, token))
      else
        state = @checks[[payload[0], token, key]]
        if operation == 'report'
          state[:reports][packet.from_id] = payload[1]
          resolve(state)
        else
          state[:result] = payload[1, 2]
        end
      end
    end

    def self.complete?(state)
      state[:members].all? { |id| state[:reports].key?(id) && state[:reports][id].nil? }
    end

    def self.resolve(state)
      return unless state[:author] == Session.local_id && !state[:result]
      mismatch = state[:reports].find { |id, difference| !difference.nil? }
      return unless mismatch || complete?(state)
      state[:result] = mismatch || [0, 0]
      send_message(state, 'result', [state[:author]] + state[:result])
    end

    def self.verify(run, target, ordinal, autorun)
      key = ordinal.to_s
      identity = [run[:author], run[:token], key]
      if run[:mirror]
        StoryInterpreter.await_author(run, "missing admission #{key}") { @checks[identity] }
      else
        state = @checks[identity] = new_state(run[:author], run[:token], key,
          target, autorun, manifest(target), run[:participants])
        send_message(state, 'open', [target, autorun, state[:manifest]])
        resolve(state)
      end
      state = @checks[identity]
      raise StoryInterpreter::Cancelled, 'unexpected admission page' unless state[:target] == target
      unless state[:result] || state[:reports].key?(Session.local_id)
        mismatch = difference(state[:manifest], manifest(target))
        state[:reports][Session.local_id] = mismatch
        send_message(state, 'report', [run[:author], mismatch])
      end
      until state[:result]
        StoryInterpreter.check(run)
        Fiber.yield
      end
      if state[:result][0] != 0
        reject(run, state)
        raise Rejected, "event data differs at #{target.inspect}, common event #{state[:result][1]}"
      end
      BSMP.debug_log { "story admitted run=#{run[:token]} page=#{target.inspect} members=#{state[:members].inspect}" }
    end

    def self.reject(run, state)
      run[:admission_rejected] = true
      @notice = { :target => state[:target], :peer => state[:result][0],
        :common_event => state[:result][1], :autorun => state[:autorun] }
      @map = $game_map
      @position = [$game_player.x, $game_player.y]
      @gate = run[:gate]
      @blocked = state[:autorun]
      BSMP.log("[Story] scene not started: #{@notice.inspect}\n")
    end

    def self.blocked?
      !!(@blocked && @map.equal?($game_map) && Runtime.network_running?)
    end

    def self.notice
      return unless @notice && @map.equal?($game_map) && Runtime.network_running?
      return @notice if @blocked || @position == [$game_player.x, $game_player.y]
      clear_notice
      nil
    end

    def self.suppressed?(event)
      return true if blocked?
      return false unless notice
      notice[:target][1] == event.id || (@gate && GateProfiles.for_event($game_map.map_id, event.id).
        any? { |profile| profile[:id] == @gate })
    end

    def self.finish(run)
      @checks.delete_if { |identity, state| identity[0, 2] == [run[:author], run[:token]] }
    end

    def self.peer_left(id)
      @checks.each_value do |state|
        next if state[:result] || state[:author] == id
        state[:members].delete(id)
        state[:reports].delete(id)
        resolve(state)
      end
    end

    def self.clear_notice
      @notice, @map, @position, @gate, @blocked = nil, nil, nil, nil, false
    end

    def self.reset
      @checks = {}
      clear_notice
    end

    Events.register(Protocol::STORY_ADMISSION, method(:receive), :allow => method(:allowed?))
    Session.on(:peer_left) { |id| peer_left(id) }
    Session.on(:disconnected) { reset }
  end
end

# Pause ownership is runtime-only. An empty interpreter serializes normally and
# starts the still-active autorun from its first command after an offline load.
class Game_Map
  alias bsmp_admission_starting setup_starting_event
  def setup_starting_event
    return false if BSMP::StoryAdmission.blocked?
    bsmp_admission_starting
  end

  alias bsmp_admission_update_events update_events
  def update_events
    return if BSMP::StoryAdmission.blocked?
    bsmp_admission_update_events
  end

  alias bsmp_admission_setup setup
  def setup(map_id)
    BSMP::StoryAdmission.clear_notice
    bsmp_admission_setup(map_id)
  end
end

class Game_Event
  alias bsmp_admission_start start
  def start
    return if BSMP::StoryAdmission.suppressed?(self)
    bsmp_admission_start
  end
end

class Game_Player
  alias bsmp_admission_movable movable?
  def movable?
    !BSMP::StoryAdmission.blocked? && bsmp_admission_movable
  end

  alias bsmp_admission_encounter encounter
  def encounter
    !BSMP::StoryAdmission.blocked? && bsmp_admission_encounter
  end
end

module DataManager
  class << self
    alias bsmp_admission_load_game load_game
    def load_game(index)
      result = bsmp_admission_load_game(index)
      BSMP::StoryAdmission.reset if result
      result
    end

    alias bsmp_admission_new_game setup_new_game
    def setup_new_game
      bsmp_admission_new_game
      BSMP::StoryAdmission.reset
    end
  end
end
