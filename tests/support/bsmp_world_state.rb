# Deterministic host/guest state for snapshot compatibility checks.
module BSMPWorldState
  class Table
    attr_reader :writes
    def initialize(default, values = {})
      @default, @data, @writes = default, values.dup, []
    end
    def [](id); @data.key?(id) ? @data[id] : @default; end
    def []=(id, value)
      @writes << [id, value, BSMP::WorldSync.applying_fact]
      @data[id] = value
    end
  end
  class Party
    def items; []; end
    def initialize(ids); @spirits = ids.dup; end
    def add_spirit(id); @spirits << id unless @spirits.include?(id); end
  end
  class Player
    attr_reader :x, :y, :direction, :transfers
    def initialize; @x, @y, @direction, @transfers = 10, 11, 6, []; end
    def reserve_transfer(*args); @transfers << args; end
  end
  def self.setup(mode)
    c = BSMP::Config
    [:SHARED_SWITCH_RANGES, :SHARED_VARIABLE_RANGES, :PERSONAL_SWITCH_RANGES,
     :PERSONAL_VARIABLE_RANGES].each { |key| c.const_get(key).clear }
    c::SHARED_SWITCH_IDS.replace([1, 3, 5])
    c::PERSONAL_SWITCH_IDS.replace([2])
    c::SHARED_VARIABLE_IDS.replace([4, 5, 6, 7])
    c::PERSONAL_VARIABLE_IDS.replace([1, 2, 3])
    BSMP.settings.world_sync_mode = mode
    $data_system = Struct.new(:switches, :variables).new(Array.new(10), Array.new(10))
    $game_switches = Table.new(false, {1 => true, 2 => true, 5 => true, 8 => true})
    $game_variables = Table.new(0, {1 => 12, 2 => 13, 3 => 80, 4 => -65,
      5 => 'Привет', 6 => [true, false, nil, 1.25, [128, 'x']], 8 => 999})
    $game_self_switches = Table.new(false, {[80, 7, 'A'] => true, [81, 9, 'D'] => true})
    $game_party = Party.new([3, 9])
    $game_player = Player.new
    $game_map = Struct.new(:map_id, :need_refresh, :events).new(80, false, {})
  end
end
