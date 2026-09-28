require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
Dir[File.expand_path('../mod_loader/scripts/*BSMP*.rb', __dir__)].sort_by { |p| File.basename(p).to_i }.each { |p| load p }

class BSMPBattleInputCodecTest < Minitest::Test
  I = BSMP::BattleInput

  def setup
    I.reset
  end

  def test_request_bytes_and_legacy_budget
    assert_equal '7;7200', I::Request.encode(7, 7200)
    assert_equal [7, 7200], I::Request.decode('7;7200')
    assert_equal [7, nil], I::Request.decode('7')
    assert_equal [7, nil], I::Request.decode('7;')
    assert_equal [7, 0], I::Request.decode('7;0;ignored')
  end

  def test_reply_bytes_and_existing_target_specs
    assert_equal '7;s;42;f:99.3', I::Reply.encode(7, 's', 42, 'f:99.3')
    assert_equal '7;e;0;0', I::Reply.encode(7, 'e', 0, '0')
    assert_equal [7, 's', 42, 'f:99.3'], I::Reply.decode('7;s;42;f:99.3')
    assert_equal [7, 'a', 0, 'n'], I::Reply.decode('7;a;0;n;ignored')
    assert_equal [7, 'g', 0, 'self'], I::Reply.decode('7;g;0;self')
    assert_nil I::Reply.decode('7;s;42')
    assert_nil I::Reply.decode('7;s;42;')
    assert_nil I::Reply.decode(nil)
    # Preserve the receiver's existing integer conversion; no stricter validation.
    assert_equal [0, 'x', 0, 'n'], I::Reply.decode('bad;x;bad;n')
  end

  def test_sender_uses_existing_packet_id_and_budget
    proxy = Struct.new(:id).new(7)
    packets = []
    I.stub(:timeout_frames, 7200) do
      $bsmp_server.stub(:send_packet_to, proc { |client, packet| packets << [client, packet.type, packet.data] }) do
        I.send_input_request(:peer, proxy)
      end
    end
    assert_equal [[:peer, 34, '7;7200']], packets
  end

  def test_owner_validation_and_action_application_remain_in_handler
    proxy = Struct.new(:id, :bsmp_owner).new(7, 99)
    I.instance_variable_set(:@awaiting, proxy)
    applied = []
    I.stub(:apply_spec, proc { |*args| applied << args }) do
      I.on_reply(88, '7;s;42;f:99.3')
      I.on_reply(99, '8;s;42;f:99.3')
      I.on_reply(99, '7;s;42')
      assert_empty applied
      refute I.instance_variable_get(:@advance)
      I.on_reply(99, '7;s;42;f:99.3')
      assert_equal [[proxy, 's', 42, 'f:99.3', 99]], applied
      assert I.instance_variable_get(:@advance)
      I.on_reply(99, '7;e;0;0')
      assert I.instance_variable_get(:@escape_requested)
      assert_equal 1, applied.size
    end
  end
end
