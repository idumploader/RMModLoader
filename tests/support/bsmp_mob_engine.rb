# Reduced RGSS movement surface plus unchanged BS2 symbol-AI methods from
# Scripts/187 - 怪物行为设定※.rb. Tests exercise the real AI decisions; rendering,
# pathfinding and event interpreter execution are observations at the boundary.
class Game_Character
  attr_accessor :x, :y, :real_x, :real_y, :direction, :move_speed, :balloon_id
  attr_reader :movement_ticks
  def initialize
    @x = @y = @real_x = @real_y = 0
    @opacity = @origin_opacity = 255
    @direction, @move_speed, @balloon_id = 2, 4, 0
    @movement_ticks = 0
  end
  def distance_x_from(x); @x - x; end
  def distance_y_from(y); @y - y; end
  def set_direction(d); @direction = d; end
  def reverse_dir(d); 10 - d; end
  def passable?(*); true; end
  def diagonal_passable?(*); true; end
  def update
    @movement_ticks += 1
    update_self_movement if is_a?(Game_Event)
    update_symbol_opacity
  end
  def update_symbol_opacity; end
  def move_toward_character(target)
    @last_target = target
    @x += (target.x <=> @x)
    @y += (target.y <=> @y) if @x == target.x
    check_event_trigger_touch(@x, @y) if is_a?(Game_Event)
  end
  def move_away_from_character(target); @last_target = target; end
  def move_type_toward_player; move_toward_character($game_player); end
  def move_away_from_player; move_away_from_character($game_player); end
  def move_type_random; @wandered = true; end
end

class Game_Player
  attr_writer :stealth_count
  def initialize; super; reset_stealth; end
  def dash?; false; end
  def _increase_stealth_count; end
  def actor; Struct.new(:name).new('Owner'); end
  def character_name; 'Actor'; end
  def character_index; 0; end
  def make_encounter_count; end
  def check_event_trigger_touch(x, y)
    $game_map.events.each_value do |event|
      event.start if event.x == x && event.y == y && event.trigger_in?([1, 2])
    end
  end
  def reset_stealth
    @stealth_count = 0
  end

  def stealth?
    !@stealth_count.zero?
  end

  def increase_steps
    _increase_stealth_count
    @stealth_count -= 1 if stealth?
  end

  def update_symbol_opacity
    if stealth? && !$game_map.interpreter.running?
      @opacity = 128
    else
      @opacity = @origin_opacity
    end
  end
end

module Audio
  def self.se_play(*); end
end

class Game_Event
  attr_reader :last_target, :wandered, :refreshes, :event_ticks, :forming
  def initialize(id = 7)
    super()
    @id, @trigger, @symbol_encount, @forming = id, 2, true, false
    @symbol_away_level, @wait_count, @stop_count = 0, 0, 100
    @reaction_distance, @reaction_distance_with_dash = 8, 10
    @visibility_distance = 3
    @reaction_before_speed, @reaction_after_speed = 3, 5
    @reaction_before_frequency, @reaction_after_frequency = 3, 5
    @reaction_balloon_id, @nonreaction_move_type = 1, 0
    @refreshes = @event_ticks = 0
  end
  def refresh; @refreshes += 1; end
  def starting?; @starting == true; end
  def trigger_in?(triggers); triggers.include?(@trigger); end
  def near_the_screen?(*); @x < 20; end
  def stop_count_threshold; 0; end
  def _update_self_movement_with_symbol; end
  def check_event_trigger_touch(x, y)
    start if x == $game_player.x && y == $game_player.y
  end
  def update
    update_symbol_reaction if @symbol_encount && @wait_count <= 0 && !@move_route_forcing
    super
    @event_ticks += 1 # Game_Event's autorun / parallel processing boundary.
  end
  def distance_from_player
    distance_x_from($game_player.x).abs + distance_y_from($game_player.y).abs
  end

  def reaction_distance
    if @forming
      @reaction_distance_with_dash.next
    elsif $game_player.dash? && $game_player.moving?
      @reaction_distance_with_dash
    else
      @reaction_distance
    end
  end

  def active_symbol_encount?
    if $game_map.interpreter.running?
      false
    elsif @erased || $game_player.stealth?
      @forming = false
      false
    else
      true
    end
  end

  def reaction?
    distance_from_player <= reaction_distance
  end

  def start_forming
    @move_speed = @reaction_after_speed
    @move_frequency = @reaction_after_frequency
    unless @reaction_balloon_id.zero?
      Audio.se_play('Audio/SE/Decision1', 50, 150)
      @balloon_id = @reaction_balloon_id
    end
  end

  def end_forming
    @move_speed = @reaction_before_speed
    @move_frequency = @reaction_before_frequency
  end

  def reaction_movement
    @move_speed = @reaction_after_speed
    @move_frequency = @reaction_after_frequency
    if @symbol_away_level.zero?
      move_type_toward_player
    elsif away?
      move_away_from_player
    else
      move_type_toward_player
    end
  end

  def nonreaction_movement
    @move_speed = @reaction_before_speed
    @move_frequency = @reaction_before_frequency
    case @nonreaction_move_type
    when 0
      move_type_random
    when 1
    end
  end

  def update_symbol_reaction
    if active_symbol_encount?
      if !@forming && reaction?
        start_forming
      elsif @forming && !reaction?
        end_forming
      end
      @forming = reaction?
    end
  end

  def update_symbol_opacity
    if @visibility_distance.zero?
      @opacity = @origin_opacity
    else
      @opacity = @origin_opacity - 50 * (distance_from_player - @visibility_distance)
    end
  end

  def update_self_movement
    if @symbol_encount
      update_symbol_movement if near_the_screen? && @stop_count > stop_count_threshold
    else
      _update_self_movement_with_symbol
    end
  end

  def update_symbol_movement
    if near_the_screen? && @stop_count > stop_count_threshold
      if active_symbol_encount?
        @forming ? reaction_movement : nonreaction_movement
      else
        nonreaction_movement
      end
    end
  end
end
