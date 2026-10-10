require 'tmpdir'
require_relative 'support/bsmp_story_world'

# The existing story fixture omits names/IDs that real RPG data always has.
class StoryEventData
  def name; 'Story fixture'; end
end
class StoryCommon
  def id; $data_common_events.index(self); end
  def name; 'Common event fixture'; end
  def trigger; 0; end
end
class << BSMP.settings
  attr_accessor :event_trace
end
module BSMP
  def self.mark_log(*); end
  module Runtime
    def self.net_pump; end
  end
end
%w[version diagnostics/buffered_log diagnostics/event_trace_log diagnostics/event_trace].each do |name|
  load File.expand_path("../mod_loader/bsmp/#{name}.rb", __dir__)
end

class BSMPEventTraceStoryTest < StoryWorldTest
  T = BSMP::EventTrace

  def select(p)
    super
    # Two simulated clients have separate RPG objects in one Ruby process.
    T.instance_variable_set(:@map_lists, nil)
    T.instance_variable_set(:@database_lists, nil)
  end

  def with_trace
    Dir.mktmpdir('bsmp-story-trace') do |directory|
      ModLoader.stub(:data_directory, directory) do
        Q.stub(:enabled?, false) do
          BSMP.settings.event_trace = true
          T.start
          assert T.active?, T.last_error
          yield
          assert T.active?, T.last_error
          T.stop
          @trace = Dir[File.join(T.directory, '*.log')].sort.map { |file| File.read(file) }.join
        end
      end
    end
  ensure
    T.stop
    BSMP.settings.event_trace = false
  end

  def test_real_map093_death_chain_in_solo_keeps_game_results_and_ce_addresses
    solo = peer(1, true)
    solo[:network] = false
    with_trace do
      start(solo)
      finish(solo)
      assert_arrived(solo)
      assert_empty solo[:packets]
    end
    assert_includes @trace, 'source="map:93:event:48:page:1"'
    assert_includes @trace, 'source="ce:78"'
    assert_includes @trace, 'target=[169, 22, 23, 8]'
    assert_empty T.instance_variable_get(:@runs)
  end

  def test_real_story_author_and_slow_mirror_keep_single_battle_and_separate_views
    author, viewer = peer(2, true), peer(1, false)
    with_trace do
      start(author)
      finish(author)
      deliver(author, viewer)
      finish(viewer)
      assert_arrived(author)
      assert_arrived(viewer)
      assert_equal [1, 0], [author[:battles], viewer[:battles]]
      assert_empty viewer[:packets]
      assert_nil S.view
    end
    assert_includes @trace, 'scope=:story_mirror'
    assert_includes @trace, 'scope=:story_author'
    assert_includes @trace, 'origin=:network'
    assert_includes @trace, 'story=['
  end
end
