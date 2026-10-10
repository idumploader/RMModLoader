require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPContentFingerprintTest < Minitest::Test
  F = BSMP::ContentFingerprint

  def setup
    @directory = Dir.mktmpdir('bsmp-files')
    @game = File.join(@directory, 'game')
    @mods = File.join(@directory, 'mods')
    FileUtils.mkdir_p([@game, @mods])
    @packed = {'Data\\System.rvdata2' => 'system', 'Data\\Scripts.rvdata2' => 'scripts',
               'Data\\Map001.rvdata2' => "\x00map\xff".b}
    @listed, @read = 0, 0
    clear_cache
  end

  def teardown
    clear_cache
    Object.send(:remove_const, :LocalizeLayer) if Object.const_defined?(:LocalizeLayer)
    FileUtils.remove_entry(@directory)
  end

  def clear_cache
    F.instance_variable_set(:@computed, false)
    F.instance_variable_set(:@value, nil)
    F.instance_variable_set(:@entries, nil)
  end

  def write(root, name, bytes)
    path = File.join(root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, bytes)
    path
  end

  def environment
    Dir.chdir(@game) do
      ModLoader.stub(:data_directory, proc { @mods }) do
        ModLoader.stub(:list_files, proc { @listed += 1; @packed.keys }) do
          ModLoader.stub(:read_file, proc { |path|
            @read += 1
            raise IOError, 'unreadable' if @unreadable
            @packed.fetch(path)
          }) { yield }
        end
      end
    end
  end

  def test_archive_and_unpacked_game_with_empty_list_have_identical_checksums
    environment do
      packed = F.calculate
      @packed.each { |name, bytes| write(@game, name.tr('\\', '/'), bytes) }
      @packed.clear
      assert_equal packed, F.calculate
      write(@game, 'Data/Map001.rvdata2', 'changed')
      refute_equal packed, F.calculate
    end
  end

  def test_loose_files_and_localization_override_archive_without_hashing_shadowed_data
    environment do
      original = F.calculate
      write(@game, 'Data/Map001.rvdata2', 'loose')
      loose = F.calculate
      refute_equal original, loose
      @packed['Data\\Map001.rvdata2'] = 'different archive'
      assert_equal loose, F.calculate
      Object.const_set(:LocalizeLayer, Module.new)
      LocalizeLayer.const_set(:REPLACE_DIR, @mods)
      write(@mods, 'Data/Map001.rvdata2', 'translated')
      translated = F.calculate
      refute_equal loose, translated
      write(@game, 'Data/Map001.rvdata2', 'shadowed')
      assert_equal translated, F.calculate
    end
  end

  def test_sources_ignore_assets_saves_disabled_scripts_and_machine_paths
    environment do
      baseline = F.calculate
      @packed['Graphics/Picture.png'] = 'asset'
      write(@game, 'Save01.rvdata2', 'save')
      write(@game, 'Data/Map001.rvdata2.bak', 'backup')
      write(@mods, 'scripts/1 - Disabled.rb.disabled', 'disabled')
      write(@mods, 'nvram.dat', 'preferences')
      assert_equal baseline, F.calculate
      script = write(@mods, 'scripts/10 - Patch.rb', 'patch')
      patched = F.calculate
      refute_equal baseline, patched
      File.rename(script, File.join(File.dirname(script), '20 - Patch.rb'))
      refute_equal patched, F.calculate
      previous = F.calculate
      write(@mods, 'scripts_preinit/1 - Patch.rb', 'preinit')
      refute_equal previous, F.calculate
      previous = F.calculate
      write(@mods, 'bsmp/world/event_access.dat', 'profiles')
      refute_equal previous, F.calculate
      previous = F.calculate
      FileUtils.mv(@mods, @mods + '-moved')
      @mods += '-moved'
      assert_equal previous, F.calculate
    end
  end

  def test_checksum_format_has_fixed_bytes_and_detects_renames_and_empty_files
    environment do
      # Reference computed separately with Python zlib/struct, including paths
      # and network-byte-order lengths, rather than roundtripping our own codec.
      baseline = F.calculate
      assert_equal 2127515405, baseline
      @packed['Data\\Map002.rvdata2'] = @packed.delete('Data\\Map001.rvdata2')
      refute_equal baseline, F.calculate
      renamed = F.calculate
      @packed['Data\\Map003.rvdata2'] = ''
      refute_equal renamed, F.calculate
    end
  end

  def test_nested_bsmp_sources_affect_checksum_and_keep_their_logical_paths
    environment do
      write(@mods, 'bsmp/version.rb', 'version')
      baseline = F.calculate
      script = write(@mods, 'bsmp/battle/battle.rb', 'battle')
      nested = F.calculate
      refute_equal baseline, nested
      write(@mods, 'bsmp/diagnostics/test_ghost.rb.disabled', 'disabled')
      assert_equal nested, F.calculate
      assert_equal ['mod_loader/bsmp/battle/battle.rb', 'mod_loader/bsmp/version.rb'],
        F.sources.keys.grep(/\Amod_loader\/bsmp\//).sort
      File.binwrite(script, 'changed battle')
      refute_equal nested, F.calculate
      File.delete(script)
      assert_equal baseline, F.calculate
    end
  end

  def test_chunked_loose_reads_match_native_bytes
    environment do
      @packed['Data\\Map001.rvdata2'] = ('x' * (F::CHUNK_SIZE + 17)) + "\x00\xff".b
      packed = F.calculate
      @packed.each { |name, bytes| write(@game, name.tr('\\', '/'), bytes) }
      @packed.clear
      assert_equal packed, F.calculate
    end
  end

  def test_cache_survives_runtime_mutation_and_reconnect_without_reopening_files
    environment do
      baseline = F.value
      cached_entries = F.entries
      assert_equal baseline, F.checksum(cached_entries)
      old_system = $data_system
      begin
        $data_system = Object.new
        @packed['Data\\Map001.rvdata2'] = 'edited after initial hash'
        counts = [@listed, @read]
        assert_equal baseline, F.value
        assert_same cached_entries, F.entries
        BSMP::Session.prepare(:guest)
        BSMP::Session.disconnect(:left)
        assert_equal baseline, F.value
        assert_equal counts, [@listed, @read]
      ensure
        $data_system = old_system
      end
      refute_equal baseline, F.calculate
    end
  end

  def test_empty_or_unreadable_install_is_unknown_including_repeated_reads
    environment do
      saved = @packed.dup
      @packed.clear
      assert_nil F.value
      assert_nil F.entries
      @packed = saved
      assert_nil F.value
      clear_cache
      @unreadable = true
      assert_nil F.value
      assert_nil F.value
    end
  end

  def test_long_unicode_paths_hash_in_binary_without_encoding_conflicts
    environment do
      @packed['Data/' + ('карта' * 20) + '.rvdata2'] = 'unicode filename'
      assert_kind_of Integer, F.calculate
    end
  end
end
