# Compact, generated access profiles. This file never loads code from a peer.
module BSMP
  module EventAccess
    FORMAT = 1

    # Stable across Marshal ivar ordering and RGSS's native Color/Tone objects.
    # Native display parameters do not select table IDs; opaque scripts stay unknown.
    def self.canonical(value)
      case value
      when Array
        value.map { |v| canonical(v) }
      when Hash
        value.map { |k, v| [canonical(k), canonical(v)] }.sort_by { |pair| pair[0].inspect }
      when String, Numeric, Symbol, TrueClass, FalseClass, NilClass
        value
      else
        name = value.class.name
        return [name] unless name && name.start_with?('RPG::')
        [name, value.instance_variables.sort_by(&:to_s).map { |key| [key.to_s, canonical(value.instance_variable_get(key))] }]
      end
    end

    def self.signature(list, conditions, common_events, closure)
      children = closure.map do |id|
        ce = common_events[id]
        [id, ce && ce.instance_variable_get(:@list)]
      end
      bytes = ''.force_encoding('ASCII-8BIT')
      signature_bytes(bytes, canonical([list, conditions, children]))
      Zlib.crc32(bytes)
    end

    # The exporter may use 64-bit modern Ruby while RGSS uses 32-bit Ruby 1.9.
    # Avoid Marshal's Fixnum/Bignum and string-encoding differences for signatures.
    def self.signature_bytes(buffer, value)
      case value
      when Array
        buffer << "a#{value.size}:"
        value.each { |v| signature_bytes(buffer, v) }
      when Float
        buffer << 'f' << [value].pack('E')
      when String, Symbol, Numeric
        tag = value.is_a?(String) ? 's' : (value.is_a?(Symbol) ? 'y' : 'n')
        text = value.to_s.dup.force_encoding('ASCII-8BIT')
        buffer << "#{tag}#{text.bytesize}:" << text
      when TrueClass then buffer << 't'
      when FalseClass then buffer << 'f0'
      when NilClass then buffer << 'z'
      end
    end

    def self.data
      return @data if @data
      path = File.join(ModLoader.data_directory, 'bsmp', 'world', 'event_access.dat')
      payload = Marshal.load(Zlib::Inflate.inflate(File.open(path, 'rb') { |f| f.read }))
      raise 'Unsupported event access format' unless payload[:format] == FORMAT
      @data = payload
    rescue StandardError => error
      BSMP.log("[EventLocks] profiles unavailable: #{error.message}; using exclusive requests\n")
      @data = { :entries => {}, :profiles => [], :resources => [] }
    end

    def self.shared?(resource)
      kind, id, event = resource.split(':')
      case kind
      when 'v' then WorldPolicy.shared_variable?(id.to_i)
      when 's' then WorldPolicy.shared_switch?(id.to_i)
      when 'ss' then !WorldPolicy.shared_cutscene_event?(id.to_i, event.to_i)
      else true
      end
    end

    def self.spec(id, signature)
      entry = data[:entries][id]
      object = id.sub(/:page:\d+\z/, '') if id.start_with?('map:')
      unless entry && entry[0] == signature
        return { :reads => [], :writes => [], :exclusive => true, :object => object,
          :reason => 'profile_mismatch' }
      end
      reads, writes, unknown = data[:profiles][entry[1]]
      resources = data[:resources]
      { :reads => reads.map { |i| resources[i] }.select { |r| shared?(r) },
        :writes => writes.map { |i| resources[i] }.select { |r| shared?(r) },
        # Unknown coverage stays visible in the manifest. The experimental runtime
        # deliberately skips admission for these events instead of freezing the lobby.
        :exclusive => false, :bypass => unknown, :object => object,
        :reason => unknown ? 'unknown' : 'resources' }
    end

    # Only a live main-map interpreter is admitted by the first prototype.
    # Called CEs inherit the root run. Parallel, battle and story playback retain
    # their existing protocols; they are not claimed to be isolated by this gate.
    def self.describe(interpreter)
      return nil unless $game_map && $game_map.interpreter.equal?(interpreter)
      return nil unless interpreter.instance_variable_get(:@depth).to_i == 0
      return nil if interpreter.instance_variable_get(:@bsmp_mirrored_autorun)
      return nil if interpreter.instance_variable_get(:@bsmp_local_ce)
      list = interpreter.instance_variable_get(:@list)
      return nil unless list && list.size > 1
      map = interpreter.instance_variable_get(:@map_id)
      event_id = interpreter.instance_variable_get(:@event_id).to_i
      conditions = []
      if event_id > 0
        return nil if WorldPolicy.shared_cutscene_event?(map, event_id)
        event = $game_map.events[event_id]
        return nil unless event
        pages = event.instance_variable_get(:@event).pages
        page = pages.index { |p| p.list.equal?(list) }
        return nil if GateProfiles.for_event(map, event_id).any? { |gate| gate[:page].nil? || gate[:page] == page }
        return nil if page && pages[page].trigger >= 3
        id = "map:#{map}:event:#{event_id}:page:#{page || 999999}"
        conditions = pages.map { |p| p.condition }
      else
        ce = $data_common_events.compact.find { |e| e.list.equal?(list) }
        return nil if ce && ce.trigger != 0
        id = ce ? "ce:#{ce.id}" : 'dynamic'
      end
      entry = data[:entries][id]
      closure = entry ? entry[2] : []
      { :id => id, :signature => signature(list, conditions, $data_common_events, closure),
        :map => map, :event => event_id, :list => list }
    end

    def self.current_page?(description)
      return false unless $game_map && $game_map.map_id == description[:map]
      return true if description[:event] == 0
      event = $game_map.events[description[:event]]
      return false unless event
      event.refresh
      event.instance_variable_get(:@list).equal?(description[:list]) && !event.instance_variable_get(:@erased)
    end
  end
end
