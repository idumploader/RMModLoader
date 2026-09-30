# BSMP Handshake — compatibility checks and payloads.
module BSMP
  # Admission requires an equal protocol number. Release versions are carried
  # for diagnostics only; Session publishes differences for local UI notices.
  module Handshake
    DELIM = ';'

    def self.version_fields
      [Protocol::PROTOCOL_VERSION, BSMP::MAJOR_VERSION, BSMP::MINOR_VERSION]
    end

    def self.decode_version(fields)
      return nil unless fields && fields.size == 3 && fields.all? { |v| v =~ /\A\d+\z/ }
      return nil unless fields[0].to_i > 0
      {:protocol => fields[0].to_i, :mod_major => fields[1].to_i, :mod_minor => fields[2].to_i}
    end

    module Rejection
      FORMAT = 'reject_v2'
      CODES = {
        'protocol_mismatch' => :protocol_mismatch,
        'game_mismatch' => :game_mismatch,
        'content_mismatch' => :content_mismatch,
        'kicked' => :kicked
      }

      def self.encode(result, format = FORMAT)
        raise ArgumentError, 'expected a rejection' if result[:accepted] || !CODES.value?(result[:code])
        if format == FORMAT
          return [FORMAT, result[:code], result[:host_protocol], result[:host_mod_major],
                  result[:host_mod_minor], result[:message]].join(DELIM)
        end
        # Legacy peers must still understand why admission failed. Their v1
        # version fields describe the old protocol, never the new mod release.
        if format == 'reject_v1'
          code = result[:code] == :protocol_mismatch ? :major_mismatch : result[:code]
          return ['reject_v1', code, result[:host_protocol], 0, result[:message]].join(DELIM)
        end
        result[:message]
      end

      def self.decode(data)
        text = data.to_s.dup.force_encoding('UTF-8')
        return unknown unless text.valid_encoding?
        return decode_v1(text) if text.start_with?('reject_v1' + DELIM)
        return decode_legacy(text) unless text.start_with?(FORMAT + DELIM)
        fields = text.split(DELIM, 6)
        code = CODES[fields[1]]
        version = Handshake.decode_version(fields[2, 3])
        # Never intern arbitrary wire strings: RGSS Ruby cannot GC Symbols.
        return unknown unless fields.size == 6 && code && version
        Handshake.reject(code, fields[5], version)
      end

      def self.decode_v1(text)
        fields = text.split(DELIM, 5)
        code = case fields[1]
               when 'major_mismatch', 'minor_mismatch' then :protocol_mismatch
               else CODES[fields[1]]
               end
        return unknown unless fields.size == 5 && code &&
          fields[2] =~ /\A\d+\z/ && fields[3] =~ /\A\d+\z/
        {:accepted => false, :code => code,
         :host_protocol => "#{fields[2]}.#{fields[3]}", :message => fields[4]}
      end

      # Legacy compatibility ends at the decoder; consumers see one reason code.
      # Old replies do not advertise an independent mod release version.
      def self.decode_legacy(text)
        result = unknown(text)
        case text
        when 'kicked' then result[:code] = :kicked
        when /\Aprotocol major (\d+) != (\d+)\z/
          result[:code], result[:host_protocol] = :protocol_mismatch, "#{$2}.x"
        when /\Aminor (\d+) not mutually accepted \(ours (\d+)\)\z/
          result[:code], result[:host_protocol] = :protocol_mismatch, "?.#{$2}"
        when /\Adifferent game / then result[:code] = :game_mismatch
        when /\Acontent\/mod mismatch/ then result[:code] = :content_mismatch
        end
        result
      end

      def self.unknown(message = '')
        {:accepted => false, :code => :unknown, :message => message}
      end
    end

    module Welcome
      def self.encode(identity)
        ([identity] + Handshake.version_fields).join(DELIM)
      end

      def self.decode(data)
        text = data.dup.force_encoding('UTF-8')
        return nil unless text.valid_encoding?
        fields = text.split(DELIM, -1)
        return nil unless fields.size >= 4 && fields[0] =~ /\A[1-9]\d{0,19}\z/
        version = Handshake.decode_version(fields[1, 3])
        version && version.merge(:identity => fields[0].to_i)
      end
    end

    def self.hello
      (version_fields + [game_title, data_hash]).join(DELIM)
    end

    def self.parse(data)
      text = data.dup.force_encoding('UTF-8')
      return nil unless text.valid_encoding?
      fields = text.split(DELIM, -1)
      return nil unless fields.size >= 5 && fields[0] =~ /\A[1-9]\d*\z/
      # Released protocols 1.x/2.x used major;minor;min;max;title;hash.
      # Read only enough to send an understood rejection, never to admit them.
      if fields[0].to_i < 3
        return nil unless fields.size >= 6 && [1, 2, 3, 5].all? { |i| fields[i] =~ /\A\d+\z/ }
        return {:protocol => fields[0].to_i, :legacy => true, :reject_format => fields[6]}
      end
      version = decode_version(fields[0, 3])
      return nil unless version && fields[4] =~ /\A\d+\z/
      version.merge(:game_title => fields[3], :data_hash => fields[4].to_i,
                    :reject_format => Rejection::FORMAT)
    end

    # Both admission directions share the protocol rule. A refused WELCOME
    # reports the remote host's versions; a refused HELLO reports ours.
    def self.validate_protocol(peer, host_version = nil)
      if peer[:protocol] != Protocol::PROTOCOL_VERSION
        label = peer[:legacy] ? 'protocol major' : 'protocol'
        return reject(:protocol_mismatch, "#{label} #{peer[:protocol]} != #{Protocol::PROTOCOL_VERSION}", host_version)
      end
      {:accepted => true, :code => :ok}
    end

    def self.validate_host(peer)
      validate_protocol(peer, peer)
    end

    def self.validate(peer)
      result = validate_protocol(peer)
      return result unless result[:accepted]
      if BSMP.settings.check_game and peer[:game_title] != game_title
        return reject(:game_mismatch, "different game (peer '#{peer[:game_title]}' vs '#{game_title}')")
      end
      if BSMP.settings.check_data_hash and peer[:data_hash] != data_hash
        return reject(:content_mismatch, "content/mod mismatch (data hash)")
      end
      result
    end

    def self.mod_version_differs?(peer)
      peer[:mod_major] != BSMP::MAJOR_VERSION || peer[:mod_minor] != BSMP::MINOR_VERSION
    end

    # The optional version is the remote host's WELCOME metadata when a guest
    # detects a mismatch. Normal host rejections describe our own versions.
    def self.reject(code, message, version = nil)
      protocol, major, minor = version ? version.values_at(:protocol, :mod_major, :mod_minor) : version_fields
      {
        :accepted => false, :code => code,
        :host_protocol => protocol,
        :host_mod_major => major, :host_mod_minor => minor,
        :message => message
      }
    end

    def self.game_title
      $data_system ? $data_system.game_title.to_s : ""
    end

    # crc32 of a local Marshal.dump of the gameplay-relevant database. Marshal is
    # used ONLY locally here (never load()ed from a peer); the wire carries just the
    # resulting integer. Cached — the database is constant for the session.
    def self.data_hash
      # NOT cached: some games (incl. BS2) patch $data_* at runtime on save-load /
      # new-game, so the fingerprint changes with game state. Caching it would make
      # a stale (e.g. title-screen) hash sticky and wrongly reject a later in-game
      # join.
      Zlib.crc32(Marshal.dump([
        $data_actors, $data_classes, $data_skills, $data_items,
        $data_weapons, $data_armors, $data_enemies, $data_troops,
        $data_states, $data_system, $data_common_events,
      ]))
    end

  end

end
