require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPContentDiagnosticsTest < Minitest::Test
  D = BSMP::ContentDiagnostics
  F = BSMP::ContentFingerprint
  P = BSMP::Protocol
  S = BSMP::Session

  def setup
    D.reset
    BSMP::Chat.reset
    @local = {'data/map001.rvdata2' => [10, 123], 'data/map002.rvdata2' => [20, 456]}
    @remote = {'data/map001.rvdata2' => [10, 789], 'data/map003.rvdata2' => [30, 456]}
    @hash = F.checksum(@remote)
    @sent, @logs, @shown = [], [], []
    @payload = D::Manifest.encode(@remote)
  end

  def environment(role = :host)
    S.stub(:role, role) do
      F.stub(:entries, @local) do
        BSMP.stub(:log, proc { |line| @logs << line }) do
          BSMP::UI.stub(:show_content_details, proc { |id, changes| @shown << [id, changes] }) do
            if role == :host
              BSMP::Runtime.server.stub(:send_control, proc { |*args| @sent << args }) { yield }
            else
              BSMP::Runtime.client.stub(:send_packet, proc { |packet| @sent << packet }) { yield }
            end
          end
        end
      end
    end
  end

  def test_manifest_codec_matches_fixed_wire_bytes_and_reads_independent_input
    assert_equal "files_v1\ndata/map001.rvdata2\t10\t123\ndata/map002.rvdata2\t20\t456",
      D::Manifest.encode(@local)
    assert_equal({'data/карта.rvdata2' => [2, 0xffffffff]},
      D::Manifest.decode("files_v1\ndata/карта.rvdata2\t2\t4294967295".b))
    assert_equal @local, D::Manifest.decode(D::Manifest.encode(@local.to_a.reverse.to_h))
  end

  def test_malformed_duplicate_unsafe_and_oversize_manifests_are_rejected
    ['', 'files_v2', "files_v1\n", "files_v1\ndata/x\t1", "files_v1\ndata/x\t1\t2\textra",
     "files_v1\ndata/x\t-1\t2", "files_v1\ndata/x\t0\t4294967296", "files_v1\ndata/x\t0\t2junk",
     "files_v1\ndata/x\t0\t2\ndata/x\t0\t2", "files_v1\n/data/x\t0\t2",
     "files_v1\ndata/../secret\t0\t2", "files_v1\ndata//x\t0\t2",
     "files_v1\ndata/\x01x\t0\t2", "files_v1\ndata/\xff\t0\t2".b,
     "files_v1\ndata\\x\t0\t2", "files_v1\nData/x\t0\t2",
     'x' * (D::Manifest::MAX_BYTES + 1)].each do |data|
      assert_nil D::Manifest.decode(data), data[0, 70].inspect
    end
    entries = (0..D::Manifest::MAX_FILES).map { |i| ["data/map#{i}.rvdata2", [0, 0]] }.to_h
    assert_nil D::Manifest.encode(entries)
    lines = entries.map { |name, pair| ([name] + pair).join("\t") }
    assert_nil D::Manifest.decode((['files_v1'] + lines).join("\n"))
  end

  def test_changed_missing_and_identical_files_have_distinct_meanings
    assert_equal [
      ['data/map001.rvdata2', :changed],
      ['data/map002.rvdata2', :missing_peer],
      ['data/map003.rvdata2', :missing_local]
    ], D.differences(@local, @remote)
    assert_empty D.differences(@local, @local)
    assert_equal [['data/map001.rvdata2', :changed]],
      D.differences(@local, @local.merge('data/map001.rvdata2' => [11, 123]))
  end

  def test_exchange_is_once_per_mismatch_and_reports_all_differences_to_log
    environment do
      2.times { D.start(42, :different, @hash) }
      assert_equal [[42, P::CONTENT_MANIFEST, D::Manifest.encode(@local)]], @sent
      2.times { D.receive(42, @payload) }
      assert_equal [[42, D.differences(@local, @remote)]], @shown
      assert_equal 4, @logs.size
      assert @logs.all? { |line| !line.include?("\n") }, 'console records must not contain escaped newlines'
      assert_includes @logs[1], 'changed: data/map001.rvdata2; local=[10, 123]; peer=[10, 789]'
    end
  end

  def test_guest_sends_only_to_host_and_does_not_wait_for_optional_response
    environment(:guest) do
      D.start(42, :different, @hash)
      assert_equal 1, @sent.size
      assert_equal [P::CONTENT_MANIFEST, 0, D::Manifest.encode(@local)], @sent[0].to_a
      # There is no admission/world-sync state owned by this optional exchange.
      assert_empty @shown
      D.reset
      D.receive(42, @payload)
      assert_empty @shown
    end
  end

  def test_unsolicited_wrong_hash_invalid_and_departed_peer_results_are_ignored
    environment do
      D.receive(42, @payload)
      assert_empty @shown
      D.start(42, :different, @hash)
      D.receive(99, @payload)
      D.receive(42, D::Manifest.encode(@local))
      D.receive(42, 'bad')
      assert_empty @shown
      D.peer_left(42)
      D.receive(42, @payload)
      assert_empty @shown
      D.start(42, :different, @hash)
      D.receive(42, @payload)
      assert_equal 1, @shown.size
    end
  end

  def test_unverified_and_matching_connections_do_not_send_a_manifest
    environment do
      D.start(42, :unverified, nil)
      D.start(42, nil, F.checksum(@local))
      assert_empty @sent
      assert_empty @shown
    end
  end

  def test_chat_has_file_paths_missing_side_labels_and_bounded_summary
    changes = D.differences(@local, @remote)
    BSMP::UI.show_content_details(42, changes)
    assert_equal [
      BSMP.t('bsmp.notice_content_files') % ['42', 3],
      BSMP.t('bsmp.notice_content_changed') % 'data/map001.rvdata2',
      BSMP.t('bsmp.notice_content_missing_peer') % 'data/map002.rvdata2',
      BSMP.t('bsmp.notice_content_missing_local') % 'data/map003.rvdata2'
    ], BSMP::Chat.history.map(&:last)
    BSMP::Chat.reset
    BSMP::UI.show_content_details(42, changes * 10)
    assert_equal 6, BSMP::Chat.history.size
    assert_equal BSMP.t('bsmp.notice_content_more') % 26, BSMP::Chat.history.last[1]
  end
end
