require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPHandshakeTest < Minitest::Test
  H = BSMP::Handshake
  R = H::Rejection

  def setup
    BSMP.settings.reset
    @peer = H.parse(H.hello)
  end

  def test_hello_advertises_the_rejection_format_without_changing_legacy_fields
    H.stub(:game_title, 'Game') do
      H.stub(:data_hash, 123) do
        assert_equal '2;6;6;6;Game;123;reject_v1', H.hello
      end
    end
    expected = {:major => 2, :minor => 6, :accept_min => 6, :accept_max => 6,
                :game_title => 'Game', :data_hash => 123, :reject_format => 'reject_v1'}
    assert_equal expected, H.parse('2;6;6;6;Game;123;reject_v1')
    assert_equal expected.merge(:reject_format => nil), H.parse('2;6;6;6;Game;123')
  end

  def test_success_and_version_rejections_are_structured
    assert_equal({:accepted => true, :code => :ok}, H.validate(@peer))
    result = H.validate(@peer.merge(:major => 1))
    assert_equal({:accepted => false, :code => :major_mismatch,
                  :host_major => 2, :host_minor => 6, :message => 'protocol major 1 != 2'}, result)
    # Each direction of the mutual minor range check must still reject on its own.
    [@peer.merge(:minor => 5), @peer.merge(:accept_min => 7, :accept_max => 9)].each do |peer|
      result = H.validate(peer)
      refute result[:accepted]
      assert_equal :minor_mismatch, result[:code]
    end
  end

  def test_game_and_data_checks_keep_their_settings_and_priority
    peer = @peer.merge(:game_title => @peer[:game_title] + 'X', :data_hash => @peer[:data_hash] ^ 1)
    BSMP.settings.check_game = BSMP.settings.check_data_hash = true
    assert_equal :game_mismatch, H.validate(peer)[:code]
    BSMP.settings.check_game = false
    assert_equal :content_mismatch, H.validate(peer)[:code]
    BSMP.settings.check_data_hash = false
    assert H.validate(peer)[:accepted]
  end

  def test_structured_encoder_matches_fixed_wire_bytes
    result = H.validate(@peer.merge(:major => 1))
    assert_equal 'reject_v1;major_mismatch;2;6;protocol major 1 != 2', R.encode(result)
    assert_equal 'reject_v1;kicked;2;6;kicked', R.encode(H.reject(:kicked, 'kicked'))
    assert_raises(ArgumentError) { R.encode(H.validate(@peer)) }
  end

  def test_structured_decoder_reads_fields_without_interpreting_message
    expected = {:accepted => false, :code => :minor_mismatch,
                :host_major => 3, :host_minor => 12, :message => "Текст;ещё\nстрока"}
    assert_equal expected, R.decode("reject_v1;minor_mismatch;3;12;Текст;ещё\nстрока".b)
    %w[major_mismatch minor_mismatch game_mismatch content_mismatch kicked].each do |code|
      result = R.decode("reject_v1;#{code};2;6;")
      refute result[:accepted]
      assert_equal code, result[:code].to_s
      assert_equal '', result[:message]
    end
  end

  def test_all_rejections_roundtrip_with_diagnostics_containing_delimiters
    [:major_mismatch, :minor_mismatch, :game_mismatch, :content_mismatch, :kicked].each do |code|
      result = H.reject(code, "diagnostic;with;delimiters\nand Unicode: мир")
      assert_equal result, R.decode(R.encode(result))
    end
  end

  def test_legacy_encoder_preserves_existing_messages_for_unnegotiated_peers
    cases = [
      [@peer.merge(:major => 1), 'protocol major 1 != 2'],
      [@peer.merge(:minor => 5), 'minor 5 not mutually accepted (ours 6)'],
      [@peer.merge(:game_title => 'Other'), "different game (peer 'Other' vs '#{@peer[:game_title]}')"],
      [@peer.merge(:data_hash => @peer[:data_hash] ^ 1), 'content/mod mismatch (data hash)']
    ]
    BSMP.settings.check_game = BSMP.settings.check_data_hash = true
    cases.each do |peer, message|
      result = H.validate(peer)
      assert_equal message, R.encode(result, nil)
      assert_equal message, R.encode(result, 'reject_v99')
    end
    assert_equal 'kicked', R.encode(H.reject(:kicked, 'kicked'), nil)
  end

  def test_legacy_decoder_normalizes_known_reasons_and_retains_unknown_text
    result = R.decode('protocol major 2 != 1')
    assert_equal :major_mismatch, result[:code]
    assert_equal 1, result[:host_major]
    assert_nil result[:host_minor]
    result = R.decode('minor 6 not mutually accepted (ours 5)')
    assert_equal :minor_mismatch, result[:code]
    assert_equal [2, 5], result.values_at(:host_major, :host_minor)
    {'kicked' => :kicked, "different game (peer 'A' vs 'B')" => :game_mismatch,
     'content/mod mismatch (data hash)' => :content_mismatch}.each do |text, code|
      assert_equal code, R.decode(text)[:code]
    end
    assert_equal({:accepted => false, :code => :unknown, :message => 'custom reason'}, R.decode('custom reason'))
  end

  def test_malformed_or_unknown_structured_data_never_becomes_an_accepted_result
    ['', 'reject_v1', 'reject_v1;major_mismatch', 'reject_v1;minor_mismatch;2;6',
     'reject_v1;minor_mismatch;2oops;6;message', 'reject_v1;major_mismatch;-1;6;message',
     'reject_v1;ok;2;6;message', 'reject_v1;new_code;2;6;message', "\xff".b].each do |data|
      result = R.decode(data)
      refute result[:accepted], data.inspect
      assert_equal :unknown, result[:code], data.inspect
    end
  end
end
