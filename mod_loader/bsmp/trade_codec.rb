module BSMP
  module Trade
    MAX_ITEMS = 6
    MAX_COUNT = 9999
    INVITE_SECONDS = 30
    IDLE_SECONDS = 180
    PREPARE_SECONDS = 15

    # One bounded codec for actions, invitations, live offers and final decisions.
    # Structural validation here; membership/phase/inventory checks belong to Trade.
    module Message
      ACTIONS = %w[accept offer confirm cancel prepared failed ack recover]
      PHASES = %w[invited active preparing committed cancelled]
      REASONS = %w[none declined busy unavailable changed inventory timeout left cancelled]

      def self.number(text, max = 0xffffffffffffffff)
        return unless text && text =~ /\A\d{1,20}\z/
        value = text.to_i
        value if value <= max
      end

      def self.token?(token)
        token && token.size <= 96 && token =~ /\A\d+-\d+-\d+-\d+\z/
      end

      def self.offer_text(offer)
        offer.map { |entry| entry.join(',') }.join('|')
      end

      def self.offer(data)
        return [] if data == ''
        rows = data.split('|', -1)
        return if rows.size > MAX_ITEMS
        result, seen = [], {}
        rows.each do |row|
          fields = row.split(',', -1)
          return unless fields.size == 3
          type, id, count = fields.map { |s| number(s, MAX_COUNT) }
          return unless type && type <= 2 && id && id > 0 && count && count > 0
          key = [type, id]
          return if seen[key]
          seen[key] = true
          result << [type, id, count]
        end
        result
      end

      def self.encode(message)
        op, token = message[:op], message[:token]
        if op == 'state'
          header = [op, token, message[:phase], message[:revision], *message[:peers],
                    message[:ready], message[:map], message[:reason]]
          [header.join(';'), *message[:offers].map { |items| offer_text(items) }].join("\n")
        elsif op == 'request'
          [op, token, message[:peer], message[:map]].join(';')
        else
          data = [op, token, message[:revision]].join(';')
          op == 'offer' ? data + "\n" + offer_text(message[:offer]) : data
        end
      end

      def self.decode(data)
        return unless data.is_a?(String) && data.bytesize <= 2048 && data.ascii_only?
        lines = data.split("\n", -1)
        fields = lines.shift.to_s.split(';', -1)
        op, token = fields[0, 2]
        return unless token?(token)
        result = { :op => op, :token => token }
        if op == 'request'
          return unless fields.size == 4 && lines.empty?
          peer, map = number(fields[2]), number(fields[3], 999999)
          return unless peer && peer > 0 && map && map > 0
          result.merge(:peer => peer, :map => map)
        elsif op == 'state'
          return unless fields.size == 9 && lines.size == 2
          phase, reason = fields[2], fields[8]
          revision, first, second, ready, map = fields[3, 5].map { |s| number(s) }
          offers = lines.map { |line| offer(line) }
          return unless PHASES.include?(phase) && REASONS.include?(reason)
          return unless revision && revision <= 0xffffffff && first && first > 0 &&
            second && second > 0 && first != second && ready && ready <= 3 && map && map > 0 &&
            map <= 999999 && offers.all?
          result.merge(:phase => phase, :revision => revision, :peers => [first, second],
                       :ready => ready, :map => map, :reason => reason, :offers => offers)
        elsif ACTIONS.include?(op)
          return unless fields.size == 3
          revision = number(fields[2], 0xffffffff)
          return unless revision
          if op == 'offer'
            return unless lines.size == 1
            items = offer(lines[0])
            return unless items
            result[:offer] = items
          else
            return unless lines.empty?
          end
          result.merge(:revision => revision)
        end
      end
    end
  end
end
