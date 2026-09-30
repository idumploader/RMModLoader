# Declarative gate addresses. Predicates are evaluated by the coordinator, never
# while matching a local touch tile or looking up an event-lock exclusion.
module BSMP
  module GateProfiles
    FIELDS = [:events, :page, :story, :predicate, :choice]

    def self.build_index(definitions = Config::READY_GATES)
      by_id, by_event = {}, {}
      definitions.each do |map, entries|
        raise ArgumentError, 'gate map must be a positive integer' unless map.is_a?(Integer) && map > 0
        entries.each do |name, options|
          id = "#{map}:#{name}"
          raise ArgumentError, "duplicate gate name #{id}" if by_id.key?(id)
          unless name.to_s =~ /\A[a-zA-Z0-9_]+\z/ && options.is_a?(Hash) && (options.keys - FIELDS).empty?
            raise ArgumentError, "invalid gate profile #{id}"
          end
          events = options[:events]
          unless events.is_a?(Array) && !events.empty? && events.uniq == events &&
              events.all? { |event| event.is_a?(Integer) && event > 0 }
            raise ArgumentError, "gate #{id} requires unique positive :events"
          end
          page, choice = options[:page], options[:choice]
          raise ArgumentError, "invalid gate page #{id}" unless page.nil? || (page.is_a?(Integer) && page >= 0)
          if !choice.nil? && (!choice.is_a?(Hash) || choice.keys.sort != [:branch, :menu] ||
              !choice.values.all? { |value| value.is_a?(Integer) && value >= 0 })
            raise ArgumentError, "invalid gate choice #{id}"
          end
          story = options.fetch(:story, true)
          raise ArgumentError, "invalid gate story flag #{id}" unless story == true || story == false
          predicate = options[:predicate]
          raise ArgumentError, "invalid gate predicate #{id}" unless predicate.nil? || predicate.is_a?(Proc)
          profile = options.merge(:id => id, :map => map, :story => story)
          by_id[id] = profile
          events.each do |event|
            siblings = (by_event[[map, event]] ||= [])
            if siblings.any? { |other| other[:choice] == choice &&
                (other[:page].nil? || page.nil? || other[:page] == page) }
              raise ArgumentError, "overlapping gate profiles at #{map}/#{event}"
            end
            siblings << profile
          end
        end
      end
      @by_id, @by_event = by_id, by_event
    end

    def self.find(id)
      @by_id[id]
    end

    def self.for_event(map, event)
      @by_event[[map, event]] || []
    end

    def self.match(map, event, page, choice = nil)
      for_event(map, event).find do |profile|
        (profile[:page].nil? || profile[:page] == page) && profile[:choice] == choice
      end
    end

    def self.page_index(event, list = nil)
      data = event && event.instance_variable_get(:@event)
      return unless data
      if list
        data.pages.index { |page| page.list.equal?(list) }
      else
        data.pages.index(event.instance_variable_get(:@page))
      end
    end

    def self.context(interpreter, choice = nil)
      return unless interpreter.instance_variable_get(:@depth) == 0 && $game_map
      map = interpreter.instance_variable_get(:@map_id)
      event = interpreter.instance_variable_get(:@event_id)
      return unless map == $game_map.map_id
      page = page_index($game_map.events[event], interpreter.instance_variable_get(:@list))
      return if page.nil?
      { :map => map, :event => event, :page => page, :choice => choice }
    end

    # menu is the zero-based ordinal of the original 102 command, including
    # conditionally skipped menus. branch is the original 402 number. ChoiceEX
    # display positions and the extra offset of merged menus are not addresses.
    def self.branches(list)
      result, menus, ordinal = {}, {}, -1
      list.each_with_index do |command, index|
        case command.code
        when 102
          ordinal += 1
          menus[command.indent] = ordinal
        when 402
          menu = menus[command.indent]
          next if menu.nil?
          tail = index + 1
          tail += 1 while tail < list.size && list[tail].indent > command.indent
          result[index] = { :menu => menu, :branch => command.parameters[0], :end => tail }
        when 404
          menus.delete(command.indent)
        end
      end
      result
    end

    def self.choice_at(list, index)
      address = branches(list)[index]
      address && { :menu => address[:menu], :branch => address[:branch] }
    end

    def self.branch_range(list, choice)
      pair = branches(list).find { |index, address|
        address[:menu] == choice[:menu] && address[:branch] == choice[:branch] }
      pair && [pair[0] + 1, pair[1][:end]]
    end

    build_index
  end
end
