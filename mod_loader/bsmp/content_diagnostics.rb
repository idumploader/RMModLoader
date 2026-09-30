# Optional details for a file mismatch; never delays admission or world sync.
module BSMP
  module ContentDiagnostics
    @pending = {}

    module Manifest
      FORMAT = 'files_v1'
      MAX_FILES = 4096
      MAX_BYTES = 262144

      def self.valid_name?(name)
        name.bytesize <= 512 && name.valid_encoding? && name == name.downcase &&
          (name.start_with?('data/') || name.start_with?('mod_loader/')) &&
          name !~ /[[:cntrl:]\\]/ &&
          name.split('/', -1).none? { |part| part.empty? || part == '.' || part == '..' }
      end

      def self.encode(entries)
        return nil if entries.size > MAX_FILES
        lines = [FORMAT]
        entries.keys.sort.each do |name|
          return nil unless valid_name?(name)
          lines << ([name] + entries[name]).join("\t")
        end
        data = lines.join("\n")
        data.bytesize <= MAX_BYTES ? data : nil
      end

      def self.decode(data)
        return nil if data.bytesize > MAX_BYTES
        text = data.dup.force_encoding('UTF-8')
        return nil unless text.valid_encoding?
        lines = text.split("\n", -1)
        return nil unless lines.shift == FORMAT && lines.size <= MAX_FILES
        entries = {}
        lines.each do |line|
          name, size, crc, extra = line.split("\t", -1)
          return nil if extra || !name || !valid_name?(name) || entries.key?(name)
          return nil unless [size, crc].all? { |n| n && n =~ /\A\d{1,10}\z/ && n.to_i <= 0xffffffff }
          entries[name] = [size.to_i, crc.to_i]
        end
        entries
      end
    end

    def self.differences(local, remote)
      (local.keys | remote.keys).sort.map do |name|
        kind = if !local.key?(name)
          :missing_local
        elsif !remote.key?(name)
          :missing_peer
        elsif local[name] != remote[name]
          :changed
        end
        [name, kind] if kind
      end.compact
    end

    def self.start(id, issue, expected)
      return unless issue == :different && expected && !@pending.key?(id)
      entries = ContentFingerprint.entries
      return unless entries
      payload = Manifest.encode(entries)
      unless payload
        BSMP.log('[ContentDiagnostics] File list exceeds diagnostic format limits')
        return
      end
      @pending[id] = expected
      if Session.role == :host
        Runtime.server.send_control(id, Protocol::CONTENT_MANIFEST, payload)
      elsif Session.role == :guest
        Runtime.client.send_packet(BasicNetworkPacket.new(Protocol::CONTENT_MANIFEST, 0, payload))
      end
    end

    def self.receive(id, data)
      expected = @pending[id]
      return unless expected
      remote = Manifest.decode(data)
      # Correlate details with the fingerprint already received in the handshake.
      # Unsolicited, stale and malformed lists cannot become a diagnostic result.
      return unless remote && ContentFingerprint.checksum(remote) == expected
      @pending.delete(id)
      local = ContentFingerprint.entries
      changes = differences(local, remote)
      # The console prints inspected strings, escaping embedded newlines.
      # Emit each file as its own record so the report stays readable there.
      BSMP.log("[ContentDiagnostics] #{changes.size} file differences with #{id}")
      changes.each do |name, kind|
        BSMP.log("[ContentDiagnostics] #{id} #{kind}: #{name}; local=#{local[name].inspect}; peer=#{remote[name].inspect}")
      end
      UI.show_content_details(id, changes)
    end

    def self.peer_left(id); @pending.delete(id); end
    def self.reset; @pending.clear; end

    Events.register(Protocol::CONTENT_MANIFEST,
      :server => proc { |packet| receive(packet.from_id, packet.data) },
      :client => proc { |packet| receive(Runtime.client.server_user_id, packet.data) })
    Session.on(:content_difference) { |id, issue, expected| start(id, issue, expected) }
    Session.on(:peer_left) { |id| peer_left(id) }
    Session.on(:disconnected) { reset }
  end
end
