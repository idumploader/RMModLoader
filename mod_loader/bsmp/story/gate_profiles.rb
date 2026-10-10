# Declarative gate addresses. Predicates are evaluated by the coordinator, never
# while matching a local touch tile or looking up an event-lock exclusion.
module BSMP
  module GateProfiles
    FIELDS = [:events, :region, :tiles, :page, :story, :predicate, :choice, :autorun]

    def self.build_index(definitions = Config::READY_GATES)
      by_id, by_event, by_region, by_tile = {}, {}, {}, {}
      definitions.each do |map, entries|
        raise ArgumentError, 'gate map must be a positive integer' unless map.is_a?(Integer) && map > 0
        entries.each do |name, options|
          id = "#{map}:#{name}"
          raise ArgumentError, "duplicate gate name #{id}" if by_id.key?(id)
          unless name.to_s =~ /\A[a-zA-Z0-9_]+\z/ && options.is_a?(Hash) && (options.keys - FIELDS).empty?
            raise ArgumentError, "invalid gate profile #{id}"
          end
          addresses = [:events, :region, :tiles].select { |key| options.key?(key) }
          raise ArgumentError, "gate #{id} requires one of :events, :region, :tiles" unless addresses.size == 1
          kind = addresses.first
          events = kind == :events ? options[:events] : []
          if kind == :events && !(events.is_a?(Array) && !events.empty? && events.uniq == events &&
              events.all? { |event| event.is_a?(Integer) && event > 0 })
            raise ArgumentError, "gate #{id} requires unique positive :events"
          end
          if kind == :region && !(options[:region].is_a?(Integer) && options[:region].between?(1, 63))
            raise ArgumentError, "invalid gate region #{id}"
          end
          tiles = options[:tiles]
          if kind == :tiles && !(tiles.is_a?(Array) && !tiles.empty? && tiles.uniq == tiles &&
              tiles.all? { |xy| xy.is_a?(Array) && xy.size == 2 && xy.all? { |n| n.is_a?(Integer) && n >= 0 } })
            raise ArgumentError, "invalid gate tiles #{id}"
          end
          if kind != :events && (options.keys & [:page, :story, :choice]).any?
            raise ArgumentError, "gate #{id}: :page, :story and :choice require :events"
          end
          page, choice = options[:page], options[:choice]
          raise ArgumentError, "invalid gate page #{id}" unless page.nil? || (page.is_a?(Integer) && page >= 0)
          if !choice.nil? && (!choice.is_a?(Hash) || choice.keys.sort != [:branch, :menu] ||
              !choice.values.all? { |value| value.is_a?(Integer) && value >= 0 })
            raise ArgumentError, "invalid gate choice #{id}"
          end
          story = options.fetch(:story, kind == :events)
          raise ArgumentError, "invalid gate story flag #{id}" unless story == true || story == false
          predicate = options[:predicate]
          raise ArgumentError, "invalid gate predicate #{id}" unless predicate.nil? || predicate.is_a?(Proc)
          autorun = options.fetch(:autorun, false)
          raise ArgumentError, "invalid gate autorun flag #{id}" unless autorun == true || autorun == false
          # A local autorun condition is the admission rule. Bypassing gathering
          # would execute the page independently on every peer, outside mirroring.
          if autorun && (kind != :events || page.nil? || choice || predicate || !story)
            raise ArgumentError, "autorun gate #{id} requires :events, :page, story=true and no :choice/:predicate"
          end
          profile = options.merge(:id => id, :map => map, :story => story, :kind => kind, :autorun => autorun)
          by_id[id] = profile
          positions = kind == :tiles ? tiles : (kind == :region ? [options[:region]] : [])
          index = kind == :tiles ? by_tile : by_region
          positions.each do |position|
            key = [map, position]
            raise ArgumentError, "overlapping gate profiles at #{key.inspect}" if index.key?(key)
            index[key] = profile
          end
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
      @by_id, @by_event, @by_region, @by_tile = by_id, by_event, by_region, by_tile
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

    # These pages enter locally, then receive a single GateSessions start.
    # AUTORUN_START must not bypass the local page condition, even off-map.
    def self.autorun?(map, event, page)
      profile = match(map, event, page)
      !!(profile && profile[:autorun])
    end

    def self.at_position(map, x, y, region)
      [@by_tile[[map, [x, y]]], @by_region[[map, region]]].compact
    end

    def self.includes_position?(profile, x, y, region)
      case profile[:kind]
      when :region then profile[:region] == region
      when :tiles then profile[:tiles].include?([x, y])
      else false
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
