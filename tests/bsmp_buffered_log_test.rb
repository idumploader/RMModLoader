require 'minitest/autorun'
require 'tmpdir'

module Graphics
  class << self
    attr_accessor :frame_count
  end
end
module ModLoader
  class << self
    attr_accessor :data_directory
  end
end
module SceneManager
  class << self
    attr_accessor :body
  end
  def self.run
    body.call
  end
end
module BSMP
  Preferences = Struct.new(:debug, :debug_packets, :log_to_file)
  def self.settings
    @settings ||= Preferences.new(false, false, true)
  end
  def self.host?; false; end
  def self.guest?; false; end
  module Runtime
    def self.players; []; end
  end
  module MapAuthority
    def self.map_owner_here?; true; end
  end
end
require_relative '../mod_loader/bsmp/diagnostics/buffered_log'
require_relative '../mod_loader/bsmp/diagnostics/logging'

class BSMPBufferedLogTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir
    ModLoader.data_directory = @directory
    Graphics.frame_count = 0
    BSMP.settings.log_to_file = true
    BSMP.instance_variable_set(:@log_file_path, nil)
    BSMP.instance_variable_set(:@file_log_failed, false)
    @sinks = []
  end

  def teardown
    BSMP.close_file_log
    @sinks.each(&:close)
    FileUtils.remove_entry(@directory)
  end

  def sink
    @sinks << BSMP::BufferedLog.new(File.join(@directory, 'direct.log'))
    @sinks.last
  end

  def test_frame_deadline_reuses_handle_and_flushes_utf8_in_order
    writer = sink
    file = writer.instance_variable_get(:@file)
    100.times { |i| writer.write("строка #{i}\n") }
    Graphics.frame_count = 59
    writer.tick
    assert_equal '', File.binread(file.path)
    Graphics.frame_count = 60
    writer.tick
    assert_equal (0...100).map { |i| "строка #{i}\n" }.join, File.read(file.path)
    assert_same file, writer.instance_variable_get(:@file)
  end

  def test_size_threshold_flush_and_close_remaining_tail
    writer = sink
    path = writer.instance_variable_get(:@file).path
    writer.write('x' * (BSMP::BufferedLog::BUFFER_BYTES - 1))
    assert_equal 0, File.size(path)
    writer.write('y')
    assert_equal BSMP::BufferedLog::BUFFER_BYTES, File.size(path)
    writer.write('tail')
    writer.close
    assert File.binread(path).end_with?('ytail')
    writer.close
    assert_raises(IOError) { writer.write('after close') }
  end

  def test_frame_counter_reset_flushes_pending_records
    Graphics.frame_count = 500
    writer = sink
    writer.write('pending')
    Graphics.frame_count = 0
    writer.tick
    assert_equal 'pending', File.read(File.join(@directory, 'direct.log'))
  end

  def test_debug_disable_closes_and_reenable_appends
    BSMP.file_log('first')
    file = BSMP.instance_variable_get(:@file_log).instance_variable_get(:@file)
    BSMP.settings.log_to_file = false
    BSMP.update_file_log
    assert file.closed?
    assert_match(/first/, File.read(BSMP.log_file_path))
    BSMP.settings.log_to_file = true
    BSMP.file_log('second')
    BSMP.close_file_log
    assert_match(/first.*second/m, File.read(BSMP.log_file_path))
  end

  def test_debug_rotation_preserves_previous_file
    path = BSMP.log_file_path
    File.open(path, 'wb') { |f| f.write('old'); f.truncate(BSMP::LOG_MAX_BYTES) }
    File.write(path.sub('.txt', '.old.txt'), 'older')
    BSMP.file_log('new')
    BSMP.flush_file_log
    assert_equal BSMP::LOG_MAX_BYTES, File.size(path.sub('.txt', '.old.txt'))
    assert_match(/new/, File.read(path))
    refute_match(/old/, File.read(path))
  end

  def test_marker_flushes_immediately
    BSMP.file_log('before marker')
    capture_io { BSMP.mark_log('check') }
    assert_match(/before marker.*MARK #.*check/m, File.read(BSMP.log_file_path))
  end

  def test_scene_exit_flushes_even_when_game_raises
    SceneManager.body = proc do
      BSMP.file_log('last line')
      raise 'game failure'
    end
    error = assert_raises(RuntimeError) { SceneManager.run }
    assert_equal 'game failure', error.message
    assert_match(/last line/, File.read(BSMP.log_file_path))
    assert_nil BSMP.instance_variable_get(:@file_log)
  end

  def test_open_failure_is_not_retried
    BSMP.instance_variable_set(:@log_file_path, File.join(@directory, 'missing', 'log.txt'))
    output, = capture_io { BSMP.file_log('first') }
    assert_match(/File logging disabled/, output)
    Dir.mkdir(File.join(@directory, 'missing'))
    BSMP.file_log('second')
    refute File.exist?(BSMP.log_file_path)
  end

  def test_rotation_failure_closes_old_file_without_retrying_buffer
    path = File.join(@directory, 'rotate.log')
    File.write(path, 'old')
    writer = BSMP::BufferedLog.new(path, :max_bytes => 3) { raise IOError, 'rotation failed' }
    @sinks << writer
    file = writer.instance_variable_get(:@file)
    writer.write('new')
    assert_raises(IOError) { writer.flush }
    assert file.closed?
    writer.close
    assert_equal 'old', File.read(path)
  end

  def test_write_failure_closes_sink_and_disables_retries
    BSMP.file_log('pending')
    writer = BSMP.instance_variable_get(:@file_log)
    file = writer.instance_variable_get(:@file)
    def file.write(*); raise IOError, 'disk full'; end
    output, = capture_io { BSMP.flush_file_log }
    assert_match(/disk full/, output)
    assert file.closed?
    assert_nil BSMP.instance_variable_get(:@file_log)
    BSMP.file_log('retry')
    BSMP.update_file_log
    assert_nil BSMP.instance_variable_get(:@file_log)
    assert_equal '', File.read(BSMP.log_file_path)
  end
end
