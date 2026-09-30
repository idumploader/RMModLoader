require_relative 'support/bsmp_story_world'

class AdmissionEvent < Game_Event
  attr_reader :id
  def initialize(id, pages, latch = 56)
    @id, @event, @latch = id, StoryEventData.new(pages), latch
    refresh
  end
  def refresh; @page = @event.pages[$game_switches[@latch] ? 1 : 0]; end
  def trigger_in?(triggers); @page && triggers.include?(@page.trigger); end
  def list; @page.list; end
end

class Game_Map
  # Engine starting-event selection, before the actual BSMP wrapper stack.
  # The regular world policy prevents a viewer from starting an independent run.
  def bsmp_autorun_setup_starting
    return false if BSMP::Runtime.network_running? && !BSMP::MapAuthority.map_owner_here?
    events.each_value do |event|
      event.refresh
      next unless event.trigger_in?([3])
      interpreter.setup(event.list, event.id)
      return true
    end
    false
  end
end

class StoryAdmissionTest < StoryWorldTest
  C = BSMP::StoryAdmission
  ROOT = [[122, 0, [102, 102, 1, 0, 1]], [121, 0, [56, 56, 0]], [0, 0, []]]

  def setup
    super
    @offsets = Hash.new(0)
  end

  def install(p, rows, id = 1, trigger = 3, page = 0)
    select(p)
    p[:map].map_id = 92
    pages = Array.new(page) { StoryPage.new(0, commands([[0, 0, []]])) }
    pages += [StoryPage.new(trigger, commands(rows)), StoryPage.new(0, commands([[0, 0, []]]))]
    p[:map].events = {id => AdmissionEvent.new(id, pages)}
    p[:list] = pages[page].list
  end

  def drain
    400.times do
      flush
      @peers.each { |p| tick(p) }
      flush
      return unless @peers.any? { |p| p[:map].interpreter.running? }
    end
    flunk 'admission left a running interpreter'
  end

  def test_all_members_must_verify_before_even_the_first_command
    author, viewer, slow = peer(1, true), peer(2, false), peer(3, false)
    @peers.each { |p| install(p, ROOT) }
    tick(author)
    10.times { flush; tick(author); tick(viewer); flush }
    @peers.each { |p| assert_equal 0, p[:variables][102] }
    assert author[:map].interpreter.running?
    drain
    @peers.each do |p|
      select(p)
      assert_equal 1, p[:variables][102]
      refute C.blocked?
      assert_nil C.notice
    end
  end

  def reject_autorun(author_id = 1)
    author = peer(author_id, true)
    viewer = peer(author_id == 1 ? 2 : 1, false)
    install(author, ROOT)
    install(viewer, [[108, 0, ['extra comment']]] + ROOT)
    tick(author)
    drain
    [author, viewer]
  end

  def test_mismatch_parks_both_roles_before_writes_and_does_not_retrigger
    [1, 2].each do |author_id|
      setup
      reject_autorun(author_id)
      @peers.each do |p|
        select(p)
        assert_equal 0, p[:variables][102]
        refute p[:switches][56]
        refute p[:map].interpreter.running?
        assert_nil p[:map].interpreter.instance_variable_get(:@list)
        assert C.blocked?
        refute p[:player].movable?
        assert_equal [92, 1, 0], C.notice[:target]
        refute ModLoader::InputCapture.blocked?
        starts = p[:packets].count { |packet| packet.type == P::AUTORUN_START }
        20.times { tick(p); flush }
        assert_equal starts, p[:packets].count { |packet| packet.type == P::AUTORUN_START }
        refute p[:map].setup_starting_event
      end
    end
  end

  def test_pause_suppresses_background_events_and_encounters_until_session_exit
    author, viewer = reject_autorun
    select(viewer)
    updates = 0
    viewer[:map].stub(:bsmp_admission_update_events, proc { updates += 1 }) do
      viewer[:player].stub(:bsmp_admission_encounter, true) do
        3.times do
          viewer[:map].update_events
          refute viewer[:player].encounter
        end
        assert_equal 0, updates
        viewer[:network] = false
        BSMP::Session.emit(:disconnected, :user)
        viewer[:map].update_events
        assert viewer[:player].encounter
        assert_equal 1, updates
      end
    end
  end

  def test_rejected_autorun_save_load_offline_executes_first_command_once
    reject_autorun
    @peers.each do |p|
      select(p)
      # The real engine serializes Game_Map, event pages, interpreter and tables.
      bytes = Marshal.dump(p.values_at(:map, :variables, :switches, :self_switches))
      loaded = Marshal.load(bytes)
      refute loaded[0].interpreter.running?
      assert_nil loaded[0].interpreter.instance_variable_get(:@list)
      p[:network] = false
      BSMP::Session.emit(:disconnected, :user)
      DataManager.stub(:bsmp_admission_load_game, proc { |index|
        p[:map], p[:variables], p[:switches], p[:self_switches] = loaded
        select(p)
        true
      }) { assert DataManager.load_game(0) }
      refute C.blocked?
      assert p[:player].movable?
      10.times { tick(p) }
      assert_equal 1, p[:variables][102], 'saving must not skip command zero'
      assert p[:switches][56]
      refute p[:map].interpreter.running?
    end
  end

  def test_leaving_session_releases_pause_and_starts_local_autorun
    author, viewer = reject_autorun
    select(viewer)
    viewer[:network] = false
    BSMP::Session.emit(:disconnected, :user)
    10.times { tick(viewer) }
    assert_equal 1, viewer[:variables][102]
    assert viewer[:switches][56]
    assert_nil C.notice
  end

  def test_missing_page_replies_with_mismatch_instead_of_silently_dropping_start
    author, viewer = peer(1, true), peer(2, false)
    install(author, ROOT)
    viewer[:map].map_id, viewer[:map].events = 92, {}
    tick(author)
    drain
    @peers.each do |p|
      select(p)
      assert C.blocked?
      assert_equal 0, p[:variables][102]
      refute p[:map].interpreter.running?
    end
  end

  def test_common_event_manifest_is_recursive_and_cycle_safe
    p = peer(1, true)
    install(p, [[117, 0, [10]]] + ROOT)
    $data_common_events[10] = StoryCommon.new(commands([[117, 0, [11]], [0, 0, []]]))
    $data_common_events[11] = StoryCommon.new(commands([[117, 0, [10]], [0, 0, []]]))
    original = C.manifest([92, 1, 0])
    assert_equal [0, 10, 11], original.map(&:first)
    $data_common_events[11].list.unshift(StoryCommand.new(108, 0, ['changed']))
    assert_equal 11, C.difference(original, C.manifest([92, 1, 0]))
    $data_common_events[11] = nil
    assert_equal 11, C.difference(original, C.manifest([92, 1, 0]))
  end

  def test_rejected_continuation_does_not_cancel_a_slower_preceding_page
    author, viewer, slow = peer(1, true), peer(2, false), peer(3, false)
    @peers.each do |p|
      install(p, [[122, 0, [102, 102, 1, 0, 1]], [230, 0, [1]],
        [201, 0, [0, 169, 1, 1, 2, 0]], [0, 0, []]])
      rows = [[122, 0, [103, 103, 1, 0, 1]], [0, 0, []]]
      rows = [[108, 0, ['mismatch']]] + rows if p == viewer
      p[:maps] = {169 => {5 => AdmissionEvent.new(5, [StoryPage.new(3, commands(rows))])}}
    end
    tick(author)
    500.times do |frame|
      flush
      tick(author)
      tick(viewer)
      tick(slow) if frame % 7 == 0
      flush
      break if @peers.all? { |p| p[:map].map_id == 169 && !p[:map].interpreter.running? }
    end
    @peers.each do |p|
      select(p)
      assert_equal 1, p[:variables][102]
      assert_equal 0, p[:variables][103]
      assert_equal 169, p[:map].map_id
      assert C.blocked?
      assert_equal [169, 5, 0], C.notice[:target]
      assert_nil p[:map].interpreter.instance_variable_get(:@list)
    end
  end

  def test_departed_viewer_does_not_leave_the_author_waiting_for_a_report
    author, viewer = peer(1, true), peer(2, false)
    @peers.each { |p| install(p, ROOT) }
    tick(author)
    flush
    @peers.delete(viewer)
    select(author)
    BSMP::Session.emit(:peer_left, 2)
    drain
    assert_equal 1, author[:variables][102]
    refute author[:map].interpreter.running?
  end

  def test_wire_has_fixed_bytes_and_rejects_invalid_or_truncated_manifests
    bytes = ['020401017201013001067265706f72740202005405'].pack('H*')
    assert_equal bytes, C.encode('r', '0', 'report', [42, nil])
    assert_equal ['r', '0', 'report', [42, nil]], C.decode(BasicNetworkPacket.new(P::STORY_ADMISSION, 77, bytes))
    (0...bytes.bytesize).each do |length|
      assert_nil C.decode(BasicNetworkPacket.new(P::STORY_ADMISSION, 77, bytes[0, length]))
    end
    [[[92, 1], true, [[0, 5]]], [[92, 1, 0], true, [[1, 5]]],
      [[92, 1, 0], true, [[0, 5], [0, 6]]], [[92, 1, 0], true, [[0, -1]]]].each do |payload|
      assert_nil C.decode(BasicNetworkPacket.new(P::STORY_ADMISSION, 42, C.encode('r', '0', 'open', payload)))
    end
  end
end
