require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPSessionNoticeTest < Minitest::Test
  S = BSMP::Session
  U = BSMP::UI
  H = BSMP::Handshake

  def setup
    S.disconnect(:left)
    S.flush_deferred
    U.instance_variable_set(:@session_notice, nil)
    $message_boxes = []
  end

  def test_disconnect_is_presented_once_after_deferred_cleanup
    S.prepare(:guest)
    S.disconnect(:kicked)
    U.update_session_notice
    assert_empty $message_boxes
    S.flush_deferred
    U.update_session_notice
    assert_equal [BSMP.t('bsmp.notice_kicked')], $message_boxes
    U.update_session_notice
    refute S.disconnect(:kicked)
    S.flush_deferred
    U.update_session_notice
    assert_equal 1, $message_boxes.size
  end

  def test_old_disconnect_notice_is_discarded_after_reconnect
    S.prepare(:guest)
    S.disconnect(:host_left)
    S.prepare(:guest)
    S.flush_deferred
    U.update_session_notice
    assert_empty $message_boxes
  end

  def test_normal_leave_and_session_replacement_are_silent
    [:left, :replaced].each do |reason|
      S.prepare(:guest)
      S.disconnect(reason)
      S.flush_deferred
      U.update_session_notice
    end
    assert_empty $message_boxes
  end

  def test_rejection_details_are_captured_before_the_next_frame
    S.prepare(:guest)
    result = H::Rejection.decode('reject_v2;protocol_mismatch;3;1;4;diagnostic')
    S.disconnect(:rejected, result)
    S.instance_variable_set(:@detail, 'overwritten')
    S.flush_deferred
    U.update_session_notice
    assert_includes $message_boxes.first, 'Your BSMP: 2.7'
    assert_includes $message_boxes.first, 'Host BSMP: 1.4'
    assert_includes $message_boxes.first, 'Your protocol: 9'
    assert_includes $message_boxes.first, 'Host protocol: 3'
    refute_includes $message_boxes.first, 'overwritten'
  end

  def test_all_user_facing_reasons_and_handshake_verdicts
    [:kicked, :host_left, :join_failed, :create_failed, :handshake_timeout].each do |reason|
      refute_empty U.session_notice_text(reason, nil)
    end
    [:kicked, :game_mismatch, :content_mismatch].zip(%w[kicked game content]).each do |code, key|
      result = H.reject(code, 'diagnostic wording can change')
      assert_equal BSMP.t("bsmp.notice_#{key}"), U.session_notice_text(:rejected, result)
    end
    result = H::Rejection.decode('reject_v1;minor_mismatch;2;5;diagnostic')
    text = U.session_notice_text(:rejected, result)
    assert_includes text, BSMP.t('bsmp.notice_protocol')
    assert_includes text, 'Host protocol: 2.5'
    refute_includes text, 'Host BSMP:'
    assert_equal BSMP.t('bsmp.notice_rejected'), U.session_notice_text(:rejected, nil)
    assert_includes U.session_notice_text(:rejected, H::Rejection.decode("Custom\nreason")), 'Reason: Custom reason'
    assert_nil U.session_notice_text(:left, nil)
  end

  def test_legacy_major_notice_shows_old_protocol_without_guessing_a_mod_version
    result = H::Rejection.decode('protocol major 3 != 2')
    text = U.session_notice_text(:rejected, result)
    assert_includes text, 'Host protocol: 2.x'
    refute_includes text, 'Host BSMP:'
  end

  def test_rejection_uses_local_translation_and_code_instead_of_diagnostic_text
    result = H::Rejection.decode('reject_v2;protocol_mismatch;3;2;5;different game (obsolete wording)')
    translations = {
      'bsmp.notice_protocol' => 'Сетевые протоколы несовместимы.',
      'bsmp.notice_protocols' => "Ваш протокол: %s\nПротокол хоста: %s",
      'bsmp.notice_versions' => "У вас: %s\nУ хоста: %s"
    }
    ModLoader::I18n.stub(:[], proc { |key| translations.fetch(key) }) do
      assert_equal "Сетевые протоколы несовместимы.\n\nВаш протокол: 9\nПротокол хоста: 3\n\nУ вас: 2.7\nУ хоста: 2.5",
        U.session_notice_text(:rejected, result)
    end
    assert_equal 'different game (obsolete wording)', result[:message]
  end

  def test_release_difference_is_local_nonblocking_and_cleared_with_the_session
    BSMP::Chat.reset
    S.prepare(:guest)
    S.emit(:version_difference, 9, 12)
    assert_equal [['BSMP', BSMP.t('bsmp.notice_version_difference') % ['2.7', '9.12', 9]]],
      BSMP::Chat.history
    assert BSMP::Chat.visible?
    U.update_session_notice
    assert_empty $message_boxes
    S.disconnect(:left)
    assert_empty BSMP::Chat.history
  end

  def test_unknown_and_malformed_rejections_still_produce_a_safe_notice
    ['reject_v1;new_code;2;6;message', 'reject_v1;minor_mismatch;two;6;message', "\xff".b].each do |data|
      assert_equal BSMP.t('bsmp.notice_rejected'), U.session_notice_text(:rejected, H::Rejection.decode(data))
    end
    result = H::Rejection.decode("Custom\n" + 'a' * 300)
    assert_equal BSMP.t('bsmp.notice_rejected') + "\n\nReason: Custom " + 'a' * 233,
      U.session_notice_text(:rejected, result)
  end

  def test_content_warning_is_local_nonblocking_and_uses_translated_text
    BSMP::Chat.reset
    S.prepare(:guest)
    [:different, :unverified].each do |issue|
      S.emit(:content_difference, 42, issue)
    end
    assert_equal [
      ['BSMP', BSMP.t('bsmp.notice_content_difference') % '42'],
      ['BSMP', BSMP.t('bsmp.notice_content_unverified') % '42']
    ], BSMP::Chat.history
    U.update_session_notice
    assert_empty $message_boxes
    S.disconnect(:left)
    assert_empty BSMP::Chat.history
  end
end
