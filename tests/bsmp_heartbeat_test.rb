require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

module Graphics
  def self.height; 480; end
end

class BSMPHeartbeatTest < Minitest::Test
  H = BSMP::Heartbeat
  S = BSMP::Session
  R = BSMP::Runtime
  P = BSMP::Protocol

  def setup
    H.reset
    BSMP::UI.clear_connection_indicator
    R.client, R.server, R.players = BSMP::Client.new, BSMP::Server.new, BSMP::Players.new
    @sent = []
    R.client.define_singleton_method(:send_packet) { |packet| }
  end

  def start(role)
    S.instance_variable_set(:@role, role)
    H.start
  end

  def request
    R.client.stub(:send_packet, proc { |packet| @sent << packet }) { H.update }
    H::Message.decode(@sent.last.data)[1]
  end

  def test_thresholds_real_time_and_recovery_require_a_recent_matching_reply
    H.stub(:now, 100.0) do
      start(:guest)
      request
      H.update
      assert_equal 1, @sent.size
      assert_empty H.warnings
    end
    H.stub(:now, 102.99) { assert_empty H.warnings }
    H.stub(:now, 103.0) { assert_equal :warning, H.warnings.first[1] }
    H.stub(:now, 110.0) do
      assert_equal :lost, H.warnings.first[1]
      H.receive_reply("reply;#{H::Message.decode(@sent.first.data)[1]}")
      assert_equal :lost, H.warnings.first[1]
      H.receive_reply('reply;99999999')
      assert_equal :lost, H.warnings.first[1]
      seq = request
      H.receive_reply("reply;#{seq}")
      assert_empty H.warnings
    end
    H.stub(:now, 113.0) do
      H.receive_reply(@sent.last.data.sub('request', 'reply'))
      assert_equal :warning, H.warnings.first[1], 'duplicate replies must not renew health'
    end
  end

  def test_reconnect_and_clock_rollback_invalidate_pending_requests
    old = nil
    H.stub(:now, 100.0) { start(:guest); old = request }
    H.stub(:now, 101.0) { start(:guest); assert_operator request, :>, old }
    H.stub(:now, 104.0) do
      H.receive_reply("reply;#{old}")
      assert_equal :warning, H.warnings.first[1]
    end
    H.stub(:now, 90.0) { assert_empty H.warnings; request }
    H.stub(:now, 93.0) { assert_equal :warning, H.warnings.first[1] }
    H.reset
    assert_empty H.warnings
  end

  def test_host_tracks_guests_separately_and_never_relays_probes
    R.server.clients << BSMP::ServerClient.new(42, 0)
    R.server.instance_variable_set(:@running, true)
    replies = []
    H.stub(:now, 100.0) { start(:host); H.peer_joined(42, 'Alice'); H.peer_joined(43, 'Bob') }
    R.server.stub(:send_control, proc { |*args| replies << args }) do
      R.server.stub(:send_packet_to_all_except, proc { raise 'heartbeat was relayed' }) do
        H.stub(:now, 102.0) do
          [99, 42].each do |id|
            R.server.send(:on_packet_read, id, BasicNetworkPacket.new(P::HEARTBEAT, 999, BSMP::Wire.pack('request;7')))
          end
          assert_equal [[42, P::HEARTBEAT, 'reply;7']], replies
        end
      end
    end
    H.stub(:now, 103.0) { assert_equal [['Bob', :warning]], H.warnings }
    H.stub(:now, 105.0) do
      H.receive_request(42, 'request;7') # replay does not refresh the timestamp
      assert_equal [['Alice', :warning], ['Bob', :warning]], H.warnings
    end
    H.peer_left(43)
    H.stub(:now, 112.0) { assert_equal [['Alice', :lost]], H.warnings }
  end

  def test_client_accepts_replies_only_from_its_host
    R.client.instance_variable_set(:@server_user_id, 42)
    seq = nil
    H.stub(:now, 100.0) { start(:guest); seq = request }
    H.stub(:now, 102.0) do
      R.client.send(:on_packet_read, 99, BasicNetworkPacket.new(P::HEARTBEAT, 42, BSMP::Wire.pack("reply;#{seq}")))
    end
    H.stub(:now, 103.0) { assert_equal :warning, H.warnings.first[1] }
    H.stub(:now, 103.1) do
      seq = request
      R.client.send(:on_packet_read, 42, BasicNetworkPacket.new(P::HEARTBEAT, 42, BSMP::Wire.pack("reply;#{seq}")))
      assert_empty H.warnings
    end
  end

  def test_codec_rejects_invalid_and_extra_fields
    assert_equal ['request', 12], H::Message.decode('request;12')
    assert_equal 'reply;12', H::Message.encode('reply', 12)
    ['', 'reply', 'reply;0', 'reply;-1', 'reply;1;2', 'other;1', 'request;nan'].each do |value|
      assert_nil H::Message.decode(value)
    end
  end

  def test_indicator_reuses_window_blinks_and_disposes_on_recovery
    ui = BSMP::UI
    windows = []
    fake_class = Struct.new(:visible, :disposed) do
      def dispose; self.disposed = true; end
    end
    Graphics.stub(:height, 480) do
      BSMP::Connection_Window.stub(:new, proc { |rows| windows << fake_class.new; windows.last }) do
        H.stub(:warnings, [['Host', :warning]]) do
          H.stub(:now, 100.0) { ui.update_connection_indicator }
          assert windows.first.visible
          H.stub(:now, 100.6) { ui.update_connection_indicator }
          refute windows.first.visible
          assert_equal 1, windows.size
        end
        H.stub(:warnings, [['Host', :lost]]) { ui.update_connection_indicator }
        assert windows.first.disposed
        assert_equal 2, windows.size
        H.stub(:warnings, []) { ui.update_connection_indicator }
        assert windows.last.disposed
      end
    end
  end
end
