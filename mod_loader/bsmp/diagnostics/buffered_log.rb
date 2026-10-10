# Shared byte sink. Callers own formatting, rotation paths and error reporting.
module BSMP
  class BufferedLog
    BUFFER_BYTES = 64 * 1024
    FLUSH_FRAMES = 60

    def initialize(path, options = {}, &rotate)
      @buffer = ''
      @last_flush = Graphics.frame_count
      @max_bytes = options[:max_bytes]
      @rotate = rotate
      open_file(path, options[:mode] || 'ab', options[:header] || '')
    end

    def write(text)
      raise IOError, 'closed log' unless @file
      @buffer << text
      flush if @buffer.bytesize >= BUFFER_BYTES
    end

    def tick
      frame = Graphics.frame_count
      flush if frame < @last_flush || frame - @last_flush >= FLUSH_FRAMES
    end

    def flush
      return if @buffer.empty?
      if @max_bytes && @bytes > 0 && @bytes + @buffer.bytesize > @max_bytes
        close_file
        path, header = @rotate.call
        open_file(path, 'wb', header || '')
      end
      @file.write(@buffer)
      @file.flush
      @bytes += @buffer.bytesize
      @buffer.clear
      @last_flush = Graphics.frame_count
    rescue StandardError
      # A partial write must never be retried: it could duplicate records.
      discard
      raise
    end

    def close
      flush
    ensure
      close_file
    end

    def discard
      @buffer.clear
      close_file
    rescue StandardError
      # Preserve the original I/O error for the owning diagnostic subsystem.
    end

    private

    def open_file(path, mode, header)
      @file = File.open(path, mode)
      @file.sync = false
      @bytes = @file.size
      unless header.empty?
        @file.write(header)
        @file.flush
        @bytes += header.bytesize
      end
    rescue StandardError
      discard
      raise
    end

    def close_file
      file, @file = @file, nil
      file.close if file
    end
  end
end
