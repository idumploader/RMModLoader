# BSMP ContentFingerprint — cached checksum of installed data and mod sources.
module BSMP
  module ContentFingerprint
    CHUNK_SIZE = 262144

    # Compute on first connection and keep across save loads and reconnects.
    # A failed read is unknown, never a checksum shared by two broken installs.
    def self.value
      return @value if @computed
      @computed = true
      @entries = read_entries
      @value = checksum(@entries)
    rescue StandardError => error
      BSMP.log("[ContentFingerprint] #{error.class}: #{error.message}")
      @entries = nil
      @value = nil
    end

    def self.entries
      value
      @entries
    end

    def self.calculate
      checksum(read_entries)
    end

    def self.read_entries
      files = sources
      ['data/system.rvdata2', 'data/scripts.rvdata2'].each do |name|
        raise IOError, "Missing #{name}" unless files.key?(name)
      end
      entries = {}
      files.each do |name, source|
        kind, path = source
        entries[name.freeze] = file_checksum(kind, path).freeze
      end
      entries.freeze
    end

    def self.checksum(entries)
      crc = Zlib.crc32('BSMP files v1')
      entries.keys.sort.each do |name|
        size, checksum = entries[name]
        # Lengths and logical paths distinguish renames and file boundaries;
        # installation directories and archive/loose packaging do not matter.
        bytes = name.dup.force_encoding('ASCII-8BIT')
        crc = Zlib.crc32([bytes.bytesize].pack('N') + bytes + [size, checksum].pack('NN'), crc)
      end
      crc
    end

    def self.sources
      files = {}
      ModLoader.list_files.each do |path|
        name = path.dup.force_encoding('UTF-8').tr('\\', '/')
        next unless name =~ /\AData\/.*\.rvdata2\z/i
        files[name.downcase] = [:packed, path]
      end
      add_loose(files, '.', 'Data/**/*.rvdata2', '')
      # LocalizeLayer is an optional preinit override of the game's load_data.
      if defined?(LocalizeLayer)
        add_loose(files, LocalizeLayer::REPLACE_DIR, 'Data/**/*.rvdata2', '')
      end
      root = ModLoader.data_directory
      ['scripts_preinit/*.rb', 'scripts/*.rb', 'bsmp/**/*.rb', 'bsmp/world/event_access.dat'].each do |pattern|
        add_loose(files, root, pattern, 'mod_loader/')
      end
      files
    end

    def self.add_loose(files, root, pattern, prefix)
      root = File.expand_path(root)
      Dir.glob(File.join(root, pattern)).each do |path|
        next unless File.file?(path)
        name = prefix + path[(root.size + 1)..-1].tr('\\', '/')
        files[name.downcase] = [:loose, path]
      end
    end

    def self.file_checksum(kind, path)
      if kind == :packed
        bytes = ModLoader.read_file(path)
        return [bytes.bytesize, Zlib.crc32(bytes)]
      end
      size, crc = 0, 0
      File.open(path, 'rb') do |file|
        while bytes = file.read(CHUNK_SIZE)
          size += bytes.bytesize
          crc = Zlib.crc32(bytes, crc)
        end
      end
      [size, crc]
    end
  end
end
