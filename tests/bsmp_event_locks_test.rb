require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
require_relative 'support/bsmp_world_state'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

module ModLoader::Keyboard
  ESC = 27
end

class BSMPEventLocksTest < Minitest::Test
  L = BSMP::EventLocks
  P = BSMP::Protocol
  A = BSMP::EventAccess

  def setup
    BSMP.settings.reset
    BSMPWorldState.setup(:blacklist)
    BSMP::WorldPolicy.applied_mode = nil
    BSMP::Session.instance_variable_set(:@state, :ready)
    BSMP::Session.instance_variable_set(:@role, :host)
    BSMP::Runtime.server = BSMP::Server.new
    BSMP::Runtime.client = BSMP::Client.new
    BSMP::Runtime.server.instance_variable_set(:@running, true)
    BSMP::Runtime.server.instance_variable_set(:@server_user_id, 1)
    $game_variables.define_singleton_method(:bsmp_poll_array_changes) { }
    L.reset
    ModLoader::InputCapture.reset
    @grants = []
    @scheduler = L::Scheduler.new { |r| @grants << r[:key] }
  end

  def teardown
    L.reset
    ModLoader::InputCapture.reset
  end

  def spec(reads = [], writes = [], exclusive = false, object = nil)
    { :reads => reads, :writes => writes, :exclusive => exclusive,
      :object => object, :reason => exclusive ? 'profile_mismatch' : 'resources' }
  end

  def request(peer, token, access)
    @scheduler.request(peer, token, 'fixture', access)
  end

  def test_readers_and_disjoint_writers_can_run_together
    request(1, 'r1', spec(['v:99']))
    request(2, 'r2', spec(['v:99']))
    request(3, 'w3', spec([], ['v:3']))
    assert_equal 3, @scheduler.active.size
    assert_empty @scheduler.waiting
  end

  def test_write_intent_locks_before_first_read_and_object_lock_covers_empty_profiles
    request(1, 'buy', spec(['v:99'], ['v:99'], false, 'npc:1'))
    request(2, 'buy', spec(['v:99'], ['v:99'], false, 'npc:2'))
    request(3, 'talk', spec([], [], false, 'npc:1'))
    assert_equal [[1, 'buy']], @grants
    @scheduler.finish(1, 'buy')
    assert_equal [[1, 'buy'], [2, 'buy'], [3, 'talk']], @grants
  end

  def test_exclusive_waiter_blocks_new_readers_without_stealing_active_permission
    request(1, 'read', spec(['v:1']))
    request(2, 'mismatch', spec([], [], true))
    request(3, 'unrelated', spec([], ['v:3']))
    assert_equal [[1, 'read']], @grants
    @scheduler.finish(1, 'read')
    assert_equal [[1, 'read'], [2, 'mismatch']], @grants
    @scheduler.finish(2, 'mismatch')
    assert_equal [3, 'unrelated'], @grants.last
  end

  def test_cancellation_duplicates_and_peer_identity
    access = spec([], ['v:1'])
    2.times { request(1, 'one', access) }
    request(2, 'two', access)
    @scheduler.finish(99, 'one')
    assert_equal [[1, 'one']], @grants
    @scheduler.finish(2, 'two')
    request(2, 'two', access)
    @scheduler.finish(1, 'one')
    assert_empty @scheduler.waiting
    assert_empty @scheduler.active
    assert_equal 1, @grants.size
  end

  def test_disconnect_releases_only_departing_peers_runs
    request(1, 'one', spec([], ['v:1']))
    request(2, 'two', spec([], ['v:1']))
    request(3, 'three', spec([], ['v:3']))
    @scheduler.drop(1)
    assert_equal [[2, 'two'], [3, 'three']].sort, @scheduler.active.keys.sort
  end

  def test_generated_profiles_keep_covenant_ranks_and_mismatch_is_exclusive
    entry = A.data[:entries].fetch('ce:900')
    access = A.spec('ce:900', entry[0])
    assert_includes access[:reads], 'v:102'
    assert_includes access[:writes], 'v:102'
    assert A.spec('ce:900', entry[0] ^ 1)[:exclusive]
    assert A.spec('dynamic', 0)[:exclusive]
    assert_operator File.size(File.join(ModLoader.data_directory, 'bsmp/world/event_access.dat')), :<, 1_000_000
  end

  def test_map108_unknown_services_bypass_active_and_queued_exclusive_requests
    L.scheduler.request(88, 'holder', 'dynamic', spec([], [], true))
    L.scheduler.request(99, 'waiter', 'dynamic', spec([], [], true))
    sent = []
    L.stub(:world_state, proc { flunk 'snapshot for an unprotected event' }) do
      BSMP::Runtime.server.stub(:send_control, proc { |peer, type, data| sent << [peer, type, data] }) do
        # Two players at the SAME bonfire, plus Umeko's combined dialogue page.
        ['map:108:event:6:page:1', 'map:108:event:6:page:1', 'map:108:event:1:page:3'].each_with_index do |id, i|
          crc = A.data[:entries].fetch(id)[0]
          access = A.spec(id, crc)
          assert access[:bypass], id
          refute access[:exclusive], id
          L.receive_request(BasicNetworkPacket.new(P::EVENT_LOCK_REQUEST, 42 + i, "1-#{i};#{id};#{crc}"))
        end
      end
    end
    assert_equal 3, sent.size
    sent.each_with_index do |(peer, type, data), i|
      assert_equal 42 + i, peer
      assert_equal P::EVENT_LOCK_REPLY, type
      reader = BSMP::WorldSnapshot::Reader.new(data)
      assert_equal ["1-#{i}", 'bypass', ''], 3.times.map { BSMP::WorldSnapshot.read_blob(reader) }
    end
    assert_equal [[88, 'holder']], L.scheduler.active.keys
    assert_equal [[99, 'waiter']], L.scheduler.waiting.map { |r| r[:key] }
    id = 'map:108:event:6:page:1'
    wrong_crc = A.data[:entries].fetch(id)[0] ^ 1
    L.receive_request(BasicNetworkPacket.new(P::EVENT_LOCK_REQUEST, 77, "1-9;#{id};#{wrong_crc}"))
    assert_equal [[99, 'waiter'], [77, '1-9']], L.scheduler.waiting.map { |r| r[:key] }
    assert_equal 'profile_mismatch', L.scheduler.waiting.last[:spec][:reason]
  end

  def test_bypass_does_not_hold_up_a_subsequent_known_event
    id = 'map:108:event:6:page:1'
    crc = A.data[:entries].fetch(id)[0]
    run = L.request(:id => id, :signature => crc)
    assert_equal :granted, run[:status]
    assert_equal 'bypass', run[:mode]
    assert_empty L.scheduler.active
    # A reviewed transfer is admitted even while the bonfire run is unfinished.
    id = 'map:108:event:3:page:0'
    crc = A.data[:entries].fetch(id)[0]
    access = A.spec(id, crc)
    refute access[:bypass]
    L.request(:id => id, :signature => crc)
    assert_equal 1, L.scheduler.active.size
    assert_empty L.scheduler.waiting
    $game_variables.define_singleton_method(:bsmp_poll_array_changes) { raise 'unnecessary admission flush' }
    L.stub(:receive_finish, proc { flunk 'release for a bypassed request' }) { L.finish(run) }
  end

  def test_host_snapshot_is_taken_when_granted_after_previous_writes
    sent = []
    BSMP::Runtime.server.stub(:send_control, proc { |peer, type, data| sent << [peer, type, data] }) do
      L.receive_request(BasicNetworkPacket.new(P::EVENT_LOCK_REQUEST, 42, '1-1;dynamic;0'))
      L.receive_request(BasicNetworkPacket.new(P::EVENT_LOCK_REQUEST, 77, '1-2;dynamic;0'))
      assert_equal [42], sent.map(&:first)
      $game_variables[4] = 321
      L.receive_finish(BasicNetworkPacket.new(P::EVENT_LOCK_RELEASE, 42, '1-1'))
      assert_equal [42, 77], sent.map(&:first)
      reader = BSMP::WorldSnapshot::Reader.new(sent.last[2])
      token, mode, state = 3.times.map { BSMP::WorldSnapshot.read_blob(reader) }
      assert_equal ['1-2', 'profile_mismatch'], [token, mode]
      $game_variables[4] = -1
      $game_variables[1] = 999 # personal state must survive admission
      L.apply_world_state(state)
      assert_equal 321, $game_variables[4]
      assert_equal 999, $game_variables[1]
    end
  end

  def test_admission_snapshot_does_not_fire_join_or_respawn_callbacks
    state = L.world_state
    BSMP::WorldSnapshot.stub(:fire_after_apply, proc { flunk 'join callback during admission' }) do
      BSMP::WorldSnapshot.stub(:load_extras, proc { flunk 'join extras during admission' }) do
        L.apply_world_state(state)
      end
    end
    assert_equal false, BSMP::WorldSync.applying_fact
  end

  def test_late_grant_after_cancellation_does_not_apply_snapshot
    run = { :token => '1-1', :generation => BSMP::Session.generation, :status => :waiting }
    L.instance_variable_get(:@local)[run[:token]] = run
    L.finish(run)
    L.stub(:apply_world_state, proc { flunk 'late world snapshot applied' }) do
      L.accept('1-1', 'resources', 'ignored')
    end
    assert_empty L.instance_variable_get(:@local)
  end

  def test_array_changes_are_flushed_before_guest_release
    sent = []
    run = { :token => '1-1', :generation => BSMP::Session.generation, :status => :granted }
    L.instance_variable_get(:@local)[run[:token]] = run
    $game_variables.define_singleton_method(:bsmp_poll_array_changes) { sent << :array_fact }
    BSMP.stub(:host?, false) do
      BSMP::Runtime.stub(:send_packet, proc { |packet| sent << packet.type }) { L.finish(run) }
    end
    assert_equal [:array_fact, P::EVENT_LOCK_RELEASE], sent
  end

  def test_host_setting_is_session_scoped_and_sent_to_guests
    BSMP.settings.event_locks = false
    assert L.enabled? # Changing preferences cannot revoke an active session's locks.
    L.reset
    refute L.enabled?
    dumper, loader = BSMP::WorldSnapshot.instance_variable_get(:@extras).fetch(:event_locks)
    assert_equal '0', dumper.call
    loader.call('0')
    assert_equal false, L.instance_variable_get(:@host_enabled)
  end

  # Frame-driven body; admission/update/cleanup are the production hooks above.
  class Interpreter < Game_Interpreter
    attr_reader :effects
    def initialize(&body)
      @effects = []
      @body = body
      @fiber = Fiber.new { run }
    end
    def bsmp_event_lock_update
      @fiber.resume if @fiber
    end
    def bsmp_event_lock_run
      @body.call(self)
    end
    def bsmp_event_lock_execute
      @effects << :command
    end
    def running?; !!@fiber; end
  end

  def with_admission(interpreter, current = true)
    description = { :id => 'dynamic', :signature => 0, :map => 80, :event => 1, :list => [] }
    A.stub(:describe, description) do
      A.stub(:current_page?, current) { yield }
    end
  end

  def test_waiting_event_does_not_execute_and_rechecks_page_after_grant
    L.scheduler.request(77, 'other', 'dynamic', spec([], [], true))
    interpreter = Interpreter.new { |i| i.execute_command }
    window = Struct.new(:disposed).new(false)
    def window.update; end
    def window.dispose; self.disposed = true; end
    L.stub(:wait_window, window) do
      with_admission(interpreter, false) do
        interpreter.update
        assert_empty interpreter.effects
        assert interpreter.running?
        assert_nil L.current
        assert_equal :event_lock_wait, ModLoader::InputCapture.owner
        L.scheduler.finish(77, 'other')
        interpreter.update
        assert_empty interpreter.effects
        refute interpreter.running?
        assert window.disposed
        assert_nil ModLoader::InputCapture.owner
        assert_empty L.scheduler.active
      end
    end
  end

  def test_nested_execution_inherits_permission_and_context_does_not_leak_across_yield
    interpreter = Interpreter.new do |i|
      assert L.current
      i.execute_command
      Fiber.yield
      assert L.current
      i.execute_command
    end
    with_admission(interpreter) do
      interpreter.update
      assert_equal [:command], interpreter.effects
      assert_nil L.current
      assert_equal 1, L.scheduler.active.size
      interpreter.update
      assert_equal [:command, :command], interpreter.effects
      assert_empty L.scheduler.active
      assert_nil L.current
    end
  end

  def test_bypassed_interpreter_has_no_lease_context_and_preserves_consensus_path
    id = 'map:108:event:6:page:1'
    description = { :id => id, :signature => A.data[:entries].fetch(id)[0] }
    gate_calls = []
    interpreter = Interpreter.new do |i|
      assert_nil L.current
      assert_nil i.instance_variable_get(:@bsmp_event_lock)
      assert_empty L.instance_variable_get(:@local)
      assert i.bsmp_ready_gate('fixture', false)
      i.execute_command
      Fiber.yield
      i.execute_command
    end
    interpreter.define_singleton_method(:bsmp_event_lock_ready_gate) do |*args|
      gate_calls << args
      true
    end
    A.stub(:describe, description) do
      A.stub(:current_page?, true) do
        interpreter.update
        assert_equal [['fixture', false]], gate_calls
        assert_empty L.scheduler.active
        # Losing the connection must not abort an event that never held a lease.
        L.reset
        interpreter.update
      end
    end
    assert_equal [:command, :command], interpreter.effects
    refute interpreter.running?
  end

  def test_delayed_bypass_clears_waiting_context_before_running_body
    id = 'map:108:event:6:page:1'
    description = { :id => id, :signature => A.data[:entries].fetch(id)[0] }
    interpreter = Interpreter.new do |i|
      assert_nil L.current
      assert_nil i.instance_variable_get(:@bsmp_event_lock)
      i.execute_command
    end
    window = Object.new
    def window.update; end
    def window.dispose; end
    pending = nil
    A.stub(:describe, description) do
      A.stub(:current_page?, true) do
        L.stub(:wait_window, window) do
          L.stub(:receive_request, proc { |packet| pending = packet }) { interpreter.update }
        end
        assert_empty interpreter.effects
        L.receive_request(pending)
        interpreter.update
      end
    end
    assert_equal [:command], interpreter.effects
    assert_empty L.scheduler.active
    assert_empty L.instance_variable_get(:@local)
  end

  def test_disconnect_aborts_old_run_before_its_next_command
    interpreter = Interpreter.new do |i|
      i.execute_command
      Fiber.yield
      flunk 'resumed abandoned Script body after disconnect'
      i.execute_command
    end
    with_admission(interpreter) do
      interpreter.update
      L.reset
      interpreter.update
      assert_equal [:command], interpreter.effects
      refute interpreter.running?
    end
  end

  def test_replacing_world_cancels_local_runs_and_disposes_wait_window
    L.scheduler.request(77, 'other', 'dynamic', spec([], [], true))
    interpreter = Interpreter.new { |i| i.execute_command }
    window = Struct.new(:disposed).new(false)
    def window.update; end
    def window.dispose; self.disposed = true; end
    L.stub(:wait_window, window) do
      with_admission(interpreter) { interpreter.update }
    end
    assert_equal 1, L.scheduler.waiting.size
    L.cancel_local
    assert window.disposed
    assert_nil ModLoader::InputCapture.owner
    assert_empty L.scheduler.waiting
    interpreter.update
    refute interpreter.running?
    assert_empty interpreter.effects
  end

  def test_cancel_consumes_escape_until_key_up_without_opening_game_menu
    L.scheduler.request(77, 'other', 'dynamic', spec([], [], true))
    interpreter = Interpreter.new { |i| i.execute_command }
    window = Object.new
    def window.update; end
    def window.dispose; end
    L.stub(:wait_window, window) do
      with_admission(interpreter) do
        interpreter.update
        assert_equal :event_lock_wait, ModLoader::InputCapture.owner
        # The engine still sees B triggered; production InputCapture must hide
        # it from Scene_Map after cancellation in this very same update.
        Input.stub(:modloader_capture_trigger?, true) do
          refute Input.trigger?(:B)
          ModLoader.stub(:input_trigger?, proc { |key| key == ModLoader::Keyboard::ESC }) do
            interpreter.update
          end
          assert_nil ModLoader::InputCapture.owner
          refute Input.trigger?(:B)
          Graphics.stub(:frame_count, 1) do
            ModLoader.stub(:input_press?, proc { |key| key == ModLoader::Keyboard::ESC }) do
              refute Input.trigger?(:B) # Held Esc must not reach the next frame.
            end
            assert Input.trigger?(:B) # Normal input returns after key-up.
          end
        end
      end
    end
    assert_empty interpreter.effects
    refute interpreter.running?
    assert_empty L.scheduler.waiting
    assert_equal 1, L.scheduler.active.size
  end

  def test_grant_releases_capture_before_event_body
    L.scheduler.request(77, 'other', 'dynamic', spec([], [], true))
    interpreter = Interpreter.new do |i|
      assert_nil ModLoader::InputCapture.owner
      i.execute_command
    end
    window = Struct.new(:disposed).new(false)
    def window.update; end
    def window.dispose; self.disposed = true; end
    L.stub(:wait_window, window) do
      with_admission(interpreter) do
        interpreter.update
        assert_equal :event_lock_wait, ModLoader::InputCapture.owner
        L.scheduler.finish(77, 'other')
        interpreter.update
      end
    end
    assert window.disposed
    assert_equal [:command], interpreter.effects
  end

  def test_wait_does_not_consume_escape_owned_by_another_modal
    L.scheduler.request(77, 'other', 'dynamic', spec([], [], true))
    assert ModLoader::InputCapture.acquire(:chat)
    interpreter = Interpreter.new { |i| i.execute_command }
    window = Object.new
    def window.update; end
    def window.dispose; end
    L.stub(:wait_window, window) do
      with_admission(interpreter) do
        ModLoader.stub(:input_trigger?, proc { |key| key == ModLoader::Keyboard::ESC }) do
          interpreter.update
        end
        assert_equal :chat, ModLoader::InputCapture.owner
        assert interpreter.running?
        assert_equal 1, L.scheduler.waiting.size
        ModLoader::InputCapture.release(:chat)
        Graphics.stub(:frame_count, 1) { interpreter.update }
        assert_equal :event_lock_wait, ModLoader::InputCapture.owner
      end
    end
    assert_empty interpreter.effects
  end

  def test_disconnect_releases_wait_capture_without_resuming_interpreter
    L.scheduler.request(77, 'other', 'dynamic', spec([], [], true))
    interpreter = Interpreter.new { |i| i.execute_command }
    window = Struct.new(:disposed).new(false)
    def window.update; end
    def window.dispose; self.disposed = true; end
    L.stub(:wait_window, window) do
      with_admission(interpreter) { interpreter.update }
    end
    assert_equal :event_lock_wait, ModLoader::InputCapture.owner
    BSMP::Session.emit(:disconnected, :test)
    assert window.disposed
    assert_nil ModLoader::InputCapture.owner
    Graphics.stub(:frame_count, 1) do
      assert ModLoader::InputCapture.acquire(:chat)
      interpreter.update # Late cleanup must not release the new owner.
      assert_equal :chat, ModLoader::InputCapture.owner
    end
    refute interpreter.running?
    assert_empty interpreter.effects
  end

  def test_body_exception_releases_permission
    interpreter = Interpreter.new { raise 'script failed' }
    with_admission(interpreter) { assert_raises(RuntimeError) { interpreter.update } }
    assert_empty L.scheduler.active
    assert_nil L.current
  end

  def test_signature_ignores_string_encoding_but_detects_code_and_child_changes
    utf = 'текст'
    binary = utf.dup.force_encoding('ASCII-8BIT')
    assert_equal A.signature([utf, 2**40], [], [], []), A.signature([binary, 2**40], [], [], [])
    refute_equal A.signature([122, 99], [], [], []), A.signature([122, 100], [], [], [])
    child = Object.new
    child.instance_variable_set(:@list, [122, 99])
    first = A.signature([117, 1], [], [nil, child], [1])
    child.instance_variable_set(:@list, [122, 100])
    refute_equal first, A.signature([117, 1], [], [nil, child], [1])
  end

  def test_page_revalidation_rejects_new_page_erasure_or_transfer
    list = [1, 2]
    event = Object.new
    def event.refresh; end
    event.instance_variable_set(:@list, list)
    $game_map.events[99] = event
    description = { :map => 80, :event => 99, :list => list }
    assert A.current_page?(description)
    event.instance_variable_set(:@list, [1, 2]) # same text, different page identity
    refute A.current_page?(description)
    event.instance_variable_set(:@list, list)
    event.instance_variable_set(:@erased, true)
    refute A.current_page?(description)
    $game_map.map_id = 81
    refute A.current_page?(description)
  end

  def test_consensus_inside_lease_cancels_choice_instead_of_waiting_for_blocked_peer
    messages = []
    $game_message = Object.new
    $game_message.define_singleton_method(:add) { |text| messages << text }
    interpreter = Interpreter.new do |i|
      refute i.bsmp_ready_gate('kill', false)
      i.execute_command
    end
    BSMP::ReadyGate.stub(:signal, proc { flunk 'waiting for peers behind our lease' }) do
      with_admission(interpreter) { interpreter.update }
    end
    assert_equal 1, messages.size
    assert_equal [:command], interpreter.effects
    assert_empty L.scheduler.active
  end

  def test_configured_choice_page_is_not_leased_so_everyone_can_reach_the_menu
    interpreter = Game_Interpreter.new
    pages = Array.new(4) { Struct.new(:list, :trigger, :condition).new([1, 2], 0, nil) }
    event = Object.new
    event.instance_variable_set(:@event, Struct.new(:pages).new(pages))
    $game_map = Struct.new(:map_id, :events, :interpreter).new(108, {1 => event}, interpreter)
    interpreter.instance_variable_set(:@depth, 0)
    interpreter.instance_variable_set(:@map_id, 108)
    interpreter.instance_variable_set(:@event_id, 1)
    interpreter.instance_variable_set(:@list, pages[3].list)
    assert_nil A.describe(interpreter)
    interpreter.instance_variable_set(:@list, pages[2].list)
    refute_nil A.describe(interpreter)
  end
end
