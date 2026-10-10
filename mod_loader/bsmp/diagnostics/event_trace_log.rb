# A walkthrough keeps every segment: unlike the debug log, rotation must not
# discard the beginning of the story. No JSON gem is required by RGSS.
module BSMP
  module EventTrace
    class Journal
      SEGMENT_BYTES = 16 * 1024 * 1024
      FRAME_LIMIT = 1000
      CHECKPOINTS = %w[TRACE_START TRACE_STOP MARK MAP WORLD_RESET SESSION]

      attr_reader :directory

      def initialize
        root = File.join(ModLoader.data_directory, 'bsmp-traces')
        Dir.mkdir(root) unless File.directory?(root)
        stamp = Time.now.strftime('%Y%m%d-%H%M%S')
        number = 1
        loop do
          @directory = File.join(root, '%s-%03d' % [stamp, number])
          begin
            Dir.mkdir(@directory)
            break
          rescue Errno::EEXIST
            number += 1
          end
        end
        @segment, @sequence, @dropped = 0, 0, 0
        path, header = next_segment
        @sink = BufferedLog.new(path, :mode => 'wb', :header => header,
          :max_bytes => SEGMENT_BYTES) { next_segment }
      end

      # Bound previews without calling arbitrary game objects' inspect methods.
      # Addresses always refer to the original data, which supplies full text.
      def self.preview(value, depth = 0)
        case value
        when nil, true, false, Numeric, Symbol then value.inspect
        when String
          text = value[0, 240]
          text += '...' if value.size > 240
          text.inspect
        when Array
          return '"<array>"' if depth >= 3
          rows = value.first(12).map { |entry| preview(entry, depth + 1) }
          rows << '"..."' if value.size > 12
          '[' + rows.join(', ') + ']'
        when Hash
          return '"<hash>"' if depth >= 3
          rows = value.first(12).map { |key, entry| preview(key, depth + 1) + '=>' + preview(entry, depth + 1) }
          rows << '"..."' if value.size > 12
          '{' + rows.join(', ') + '}'
        else
          '"<' + value.class.name.to_s + '>"'
        end
      end

      def write(kind, fields = {})
        frame = Graphics.frame_count
        if @frame != frame
          dropped_record
          @frame, @frame_rows = frame, 0
        end
        @frame_rows += 1
        if @frame_rows > FRAME_LIMIT && !CHECKPOINTS.include?(kind)
          @dropped += 1
          return
        end
        append(kind, fields)
      end

      def append(kind, fields)
        @sequence += 1
        values = fields.map { |key, value| "#{key}=#{self.class.preview(value)}" }
        @sink.write("#{@sequence}\tf#{Graphics.frame_count}\t#{kind}\t#{values.join(' ')}\n")
      end

      def dropped_record
        return if @dropped == 0
        count, @dropped = @dropped, 0
        append('TRUNCATED', :frame => @frame, :rows => count, :reason => 'frame_limit')
      end

      def tick
        @sink.tick
      end

      def flush
        @sink.flush
      end

      def close
        dropped_record
      ensure
        @sink.close
      end

      def next_segment
        @segment += 1
        path = File.join(@directory, 'part-%03d.log' % @segment)
        header = "BSMP event trace v1\tsegment=#{@segment}\tutc=#{Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')}\n"
        [path, header]
      end
    end
  end
end
