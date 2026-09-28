require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)

class BSMPSessionNoticeTest < Minitest::Test
  S = BSMP::Session
  U = BSMP::UI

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
    S.disconnect(:rejected, 'protocol major 2 != 1')
    S.instance_variable_set(:@detail, 'overwritten')
    S.flush_deferred
    U.update_session_notice
    assert_includes $message_boxes.first, 'Your BSMP: 2.1'
    assert_includes $message_boxes.first, 'Host BSMP: 1.x'
    refute_includes $message_boxes.first, 'overwritten'
  end

  def test_all_user_facing_reasons_and_handshake_verdicts
    [:kicked, :host_left, :join_failed, :create_failed, :handshake_timeout].each do |reason|
      refute_empty U.session_notice_text(reason, nil)
    end
    assert_equal BSMP.t('bsmp.notice_kicked'), U.session_notice_text(:rejected, 'kicked')
    assert_equal BSMP.t('bsmp.notice_game'), U.session_notice_text(:rejected, "different game (peer 'A' vs 'B')")
    assert_equal BSMP.t('bsmp.notice_content'), U.session_notice_text(:rejected, 'content/mod mismatch (data hash)')
    assert_includes U.session_notice_text(:rejected, 'minor 0 not mutually accepted (ours 1)'), BSMP.t('bsmp.notice_version')
    assert_equal BSMP.t('bsmp.notice_rejected'), U.session_notice_text(:rejected, nil)
    assert_includes U.session_notice_text(:rejected, "Custom\nreason"), 'Reason: Custom reason'
    assert_nil U.session_notice_text(:left, nil)
  end
end
