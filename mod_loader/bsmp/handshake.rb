# BSMP Handshake — compatibility checks and payloads.
module BSMP
  # Handshake payloads + validation. The HELLO is a small ';'-delimited string the
  # guest sends right after entering the lobby; the host validates it (mutual
  # version acceptance + game + content hash) and answers WELCOME (+ world snapshot)
  # or REJECT. See spec section 4.
  module Handshake

    DELIM = ';'

    # A negotiated extension: old hosts ignore the extra HELLO field, and old
    # guests still receive the original plain-text REJECT. The message is only
    # for diagnostics/legacy peers; new consumers use code and version fields.
    module Rejection
      FORMAT = 'reject_v1'
      CODES = {
        'major_mismatch' => :major_mismatch,
        'minor_mismatch' => :minor_mismatch,
        'game_mismatch' => :game_mismatch,
        'content_mismatch' => :content_mismatch,
        'kicked' => :kicked
      }

      def self.encode(result, format = FORMAT)
        raise ArgumentError, 'expected a rejection' if result[:accepted] || !CODES.value?(result[:code])
        return result[:message] unless format == FORMAT
        [FORMAT, result[:code], result[:host_major], result[:host_minor], result[:message]].join(DELIM)
      end

      def self.decode(data)
        text = data.to_s.dup.force_encoding('UTF-8')
        return unknown unless text.valid_encoding?
        return decode_legacy(text) unless text.start_with?(FORMAT + DELIM)
        fields = text.split(DELIM, 5)
        code = CODES[fields[1]]
        # Do not turn arbitrary wire strings into Symbols (RGSS Ruby cannot GC them).
        return unknown unless fields.size == 5 && code &&
          fields[2] =~ /\A\d+\z/ && fields[3] =~ /\A\d+\z/
        {
          :accepted => false, :code => code,
          :host_major => fields[2].to_i, :host_minor => fields[3].to_i,
          :message => fields[4]
        }
      end

      # Compatibility is confined to this decoder; Session and UI receive the
      # same result shape even when the remote host predates structured REJECT.
      def self.decode_legacy(text)
        result = unknown(text)
        case text
        when 'kicked'
          result[:code] = :kicked
        when /\Aprotocol major (\d+) != (\d+)\z/
          result[:code], result[:host_major] = :major_mismatch, $2.to_i
        when /\Aminor (\d+) not mutually accepted \(ours (\d+)\)\z/
          result[:code] = :minor_mismatch
          result[:host_major], result[:host_minor] = Protocol::MAJOR_VERSION, $2.to_i
        when /\Adifferent game / then result[:code] = :game_mismatch
        when /\Acontent\/mod mismatch/ then result[:code] = :content_mismatch
        end
        result
      end

      def self.unknown(message = '')
        {:accepted => false, :code => :unknown, :message => message}
      end
    end

    # Our HELLO: own version, the peer-version range we accept, game title, and a
    # local fingerprint of the gameplay database.
    def self.hello
      [
        Protocol::MAJOR_VERSION,
        Protocol::MINOR_VERSION,
        Protocol::ACCEPTED_MINOR_MIN,
        Protocol::ACCEPTED_MINOR_MAX,
        game_title,
        data_hash,
        Rejection::FORMAT,
      ].join(DELIM)
    end

    def self.parse(data)
      a = data.dup.force_encoding("UTF-8").split(DELIM)
      {
        :major      => a[0].to_i,
        :minor      => a[1].to_i,
        :accept_min => a[2].to_i,
        :accept_max => a[3].to_i,
        :game_title => a[4].to_s,
        :data_hash  => a[5].to_i,
        :reject_format => a[6],
      }
    end

    # A semantic result, independent of the display language. Rejections include
    # our full version and the old diagnostic text for peers without the extension.
    def self.validate(peer)
      if peer[:major] != Protocol::MAJOR_VERSION
        return reject(:major_mismatch, "protocol major #{peer[:major]} != #{Protocol::MAJOR_VERSION}")
      end
      # Mutual MINOR acceptance: peer must accept our minor AND we must accept theirs.
      peer_accepts_us = peer[:accept_min] <= Protocol::MINOR_VERSION && Protocol::MINOR_VERSION <= peer[:accept_max]
      we_accept_peer  = Protocol::ACCEPTED_MINOR_MIN <= peer[:minor] && peer[:minor] <= Protocol::ACCEPTED_MINOR_MAX
      if not (peer_accepts_us and we_accept_peer)
        return reject(:minor_mismatch, "minor #{peer[:minor]} not mutually accepted (ours #{Protocol::MINOR_VERSION})")
      end
      if peer[:major] != Protocol::MAJOR_VERSION || peer[:minor] != Protocol::MINOR_VERSION
        BSMP.debug_log { "BSMP handshake: minor differs (peer #{peer[:major]}.#{peer[:minor]}, us #{Protocol::MAJOR_VERSION}.#{Protocol::MINOR_VERSION}) but mutually accepted" }
      end
      if BSMP.settings.check_game and peer[:game_title] != game_title
        return reject(:game_mismatch, "different game (peer '#{peer[:game_title]}' vs '#{game_title}')")
      end
      if BSMP.settings.check_data_hash and peer[:data_hash] != data_hash
        return reject(:content_mismatch, "content/mod mismatch (data hash)")
      end
      {:accepted => true, :code => :ok}
    end

    def self.reject(code, message)
      {
        :accepted => false, :code => code,
        :host_major => Protocol::MAJOR_VERSION, :host_minor => Protocol::MINOR_VERSION,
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
