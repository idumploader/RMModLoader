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

  def test_hello_encodes_independent_protocol_and_release_versions
    H.stub(:game_title, 'Game') do
      H.stub(:data_hash, 123) do
        assert_equal '9;2;7;Game;123', H.hello
      end
    end
    expected = {:protocol => 9, :mod_major => 9, :mod_minor => 12,
                :game_title => 'Игра', :data_hash => 123, :reject_format => 'reject_v2'}
    assert_equal expected, H.parse('9;9;12;Игра;123'.b)
    assert_equal expected, H.parse('9;9;12;Игра;123;optional extension'.b)
    assert_equal 'Игра', H.parse('9;9;12;Игра;123'.b)[:game_title]
  end

  def test_only_protocol_version_controls_version_admission
    assert_equal({:accepted => true, :code => :ok}, H.validate(@peer))
    [[1, 0], [2, 0], [2, 8], [9, 99]].each do |major, minor|
      peer = @peer.merge(:mod_major => major, :mod_minor => minor)
      assert H.validate(peer)[:accepted]
      assert H.mod_version_differs?(peer)
    end
    refute H.mod_version_differs?(@peer)
    [1, 2, 3, 4, 5, 6, 7, 8, 99].each do |protocol|
      result = H.validate(@peer.merge(:protocol => protocol))
      assert_equal({:accepted => false, :code => :protocol_mismatch,
                    :host_protocol => 9, :host_mod_major => 2, :host_mod_minor => 7,
                    :message => "protocol #{protocol} != 9"}, result)
    end
  end

  def test_legacy_hello_is_only_parsed_to_send_an_understood_rejection
    [1, 2].each do |major|
      [nil, 'reject_v1', 'reject_v99'].each do |format|
        data = [major, 7, 7, 7, 'Game', 123, format].compact.join(';')
        peer = H.parse(data)
        assert_equal({:protocol => major, :legacy => true, :reject_format => format}, peer)
        result = H.validate(peer)
        refute result[:accepted]
        expected = "protocol major #{major} != 9"
        expected = "reject_v1;major_mismatch;9;0;#{expected}" if format == 'reject_v1'
        assert_equal expected, R.encode(result, peer[:reject_format])
      end
    end
    # The old parser reads the first field as its major, so old hosts reject our
    # new HELLO before interpreting game/hash fields in their previous positions.
    refute_equal 2, H.hello.split(';')[0].to_i
  end

  def test_malformed_hello_never_produces_a_peer
    ['', '3', '5;2;7;Game', '3oops;2;7;Game;123', '5;two;7;Game;123',
     '5;2;-1;Game;123', '5;2;7;Game;123junk', '0;2;7;Game;123',
     '2;7;7;7;Game', '2;7;7;7;Game;invalid', "5;2;7;\xff;123".b].each do |data|
      assert_nil H.parse(data), data.inspect
    end
  end

  def test_welcome_has_fixed_bytes_and_validates_identity_and_version_fields
    H.stub(:data_hash, 123) { assert_equal '20;9;2;7;123', H::Welcome.encode(20) }
    expected = {:identity => 20, :protocol => 9, :mod_major => 9, :mod_minor => 12, :data_hash => 123}
    assert_equal expected, H::Welcome.decode('20;9;9;12;123'.b)
    assert_equal expected, H::Welcome.decode('20;9;9;12;123;extension')
    ['', '20', '0;5;2;7', '-20;9;2;7', '20garbage;5;2;7', '20;6;2',
     '20;3oops;2;7', '20;6;2;-7', '20;0;2;7', "20;6;2;\xff".b].each do |data|
      assert_nil H::Welcome.decode(data), data.inspect
    end
  end

  def test_game_and_data_checks_keep_their_settings_and_priority
    peer = @peer.merge(:game_title => @peer[:game_title] + 'X', :data_hash => @peer[:data_hash] ^ 1)
    BSMP.settings.check_game = BSMP.settings.check_data_hash = true
    assert_equal :protocol_mismatch, H.validate(peer.merge(:protocol => 3))[:code]
    assert_equal :game_mismatch, H.validate(peer)[:code]
    BSMP.settings.check_game = false
    assert_equal :content_mismatch, H.validate(peer)[:code]
    BSMP.settings.check_data_hash = false
    assert H.validate(peer)[:accepted]
  end

  def test_file_differences_warn_independently_of_strict_host_admission
    peer = @peer.merge(:data_hash => @peer[:data_hash] ^ 1)
    assert_equal :different, H.content_issue(peer)
    assert H.validate(peer)[:accepted]
    BSMP.settings.check_data_hash = true
    refute H.validate(peer)[:accepted]
    assert_nil H.content_issue(@peer)
    assert H.validate(@peer)[:accepted]
  end

  def test_unknown_fingerprint_is_not_treated_as_a_match
    H.stub(:data_hash, nil) do
      assert_equal '-', H.hello.split(';').last
      assert_nil H.parse(H.hello)[:data_hash]
      assert_nil H::Welcome.decode(H::Welcome.encode(20))[:data_hash]
      assert_equal :unverified, H.content_issue(@peer.merge(:data_hash => nil))
      assert H.validate(@peer)[:accepted]
      BSMP.settings.check_data_hash = true
      assert_equal :content_mismatch, H.validate(@peer)[:code]
    end
  end

  def test_current_welcome_requires_a_bounded_hash_but_old_host_gets_protocol_refusal
    ['', '4294967296', '123junk', '-1'].each do |field|
      assert_nil H::Welcome.decode("20;9;2;7;#{field}")
      assert_nil H.parse("9;2;7;Game;#{field}")
    end
    assert_nil H::Welcome.decode('20;9;2;7')
    assert_equal 0xffffffff, H::Welcome.decode('20;9;2;7;4294967295')[:data_hash]
    peer = H::Welcome.decode('20;6;2;7')
    assert_equal :protocol_mismatch, H.validate_host(peer)[:code]
  end

  def test_structured_encoder_matches_fixed_wire_bytes
    result = H.validate(@peer.merge(:protocol => 3))
    assert_equal 'reject_v2;protocol_mismatch;9;2;7;protocol 3 != 9', R.encode(result)
    assert_equal 'reject_v2;kicked;9;2;7;kicked', R.encode(H.reject(:kicked, 'kicked'))
    assert_raises(ArgumentError) { R.encode(H.validate(@peer)) }
  end

  def test_structured_decoder_reads_remote_fields_without_interpreting_message
    expected = {:accepted => false, :code => :protocol_mismatch,
                :host_protocol => 3, :host_mod_major => 9, :host_mod_minor => 12,
                :message => "Текст;ещё\nстрока"}
    assert_equal expected, R.decode("reject_v2;protocol_mismatch;3;9;12;Текст;ещё\nстрока".b)
    %w[protocol_mismatch game_mismatch content_mismatch kicked].each do |code|
      result = R.decode("reject_v2;#{code};5;2;7;")
      refute result[:accepted]
      assert_equal code, result[:code].to_s
      assert_equal '', result[:message]
    end
  end

  def test_all_rejections_roundtrip_with_diagnostics_containing_delimiters
    [:protocol_mismatch, :game_mismatch, :content_mismatch, :kicked].each do |code|
      result = H.reject(code, "diagnostic;with;delimiters\nand Unicode: мир")
      assert_equal result, R.decode(R.encode(result))
    end
  end

  def test_legacy_decoder_distinguishes_old_protocol_from_mod_release
    ['major_mismatch', 'minor_mismatch'].each do |code|
      result = R.decode("reject_v1;#{code};2;5;diagnostic;tail")
      assert_equal({:accepted => false, :code => :protocol_mismatch,
                    :host_protocol => '2.5', :message => 'diagnostic;tail'}, result)
    end
    result = R.decode('protocol major 3 != 2')
    assert_equal :protocol_mismatch, result[:code]
    assert_equal '2.x', result[:host_protocol]
    refute result.key?(:host_mod_major)
    result = R.decode('minor 6 not mutually accepted (ours 5)')
    assert_equal :protocol_mismatch, result[:code]
    assert_equal '?.5', result[:host_protocol]
    {'kicked' => :kicked, "different game (peer 'A' vs 'B')" => :game_mismatch,
     'content/mod mismatch (data hash)' => :content_mismatch}.each do |text, code|
      assert_equal code, R.decode(text)[:code]
      assert_equal code, R.decode("reject_v1;#{code};2;7;#{text}")[:code]
      assert_equal text, R.encode(H.reject(code, text), nil)
    end
    assert_equal({:accepted => false, :code => :unknown, :message => 'custom reason'}, R.decode('custom reason'))
  end

  def test_malformed_or_unknown_structured_data_never_becomes_an_accepted_result
    ['', 'reject_v2', 'reject_v2;protocol_mismatch', 'reject_v2;protocol_mismatch;5;2;7',
     'reject_v2;protocol_mismatch;3oops;2;7;message', 'reject_v2;kicked;5;2;-1;message',
     'reject_v2;ok;5;2;7;message', 'reject_v2;new_code;5;2;7;message',
     'reject_v1;major_mismatch', 'reject_v1;minor_mismatch;2oops;6;message',
     'reject_v1;ok;2;6;message', "\xff".b].each do |data|
      result = R.decode(data)
      refute result[:accepted], data.inspect
      assert_equal :unknown, result[:code], data.inspect
    end
  end
end
