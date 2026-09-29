require 'minitest/autorun'
require_relative 'support/bsmp_rgss'
ModLoader::Keyboard.constants(false).each { |name| ModLoader::Keyboard.send(:remove_const, name) }
load File.expand_path('../mod_loader/scripts/7 - ModLoaderKeyboard.rb', __dir__)
load File.expand_path('../mod_loader/scripts/1200 - BSMP Bootstrap.rb', __dir__)
module Graphics
  class << self; attr_accessor :frame_count; end
end
module ModLoader
  def self.input_repeat?(*); false; end
end

class BSMPChatTest < Minitest::Test
  C = BSMP::Chat
  S = BSMP::Session
  R = BSMP::Runtime
  P = BSMP::Protocol
  K = ModLoader::Keyboard

  def setup
    Graphics.frame_count = 100
    C.reset
    C.instance_variable_set(:@input_frame, nil)
    C.instance_variable_set(:@release_guard, false)
    ModLoader::InputCapture.reset
    @scene = Scene_Base.new
    R.client, R.server, R.players = BSMP::Client.new, BSMP::Server.new, BSMP::Players.new
    S.instance_variable_set(:@state, :ready)
    S.instance_variable_set(:@role, :guest)
    R.client.instance_variable_set(:@server_user_id, 42)
    @packets = []
  end

  def tick(*keys)
    Graphics.frame_count += 1
    ModLoader.stub(:input_trigger?, proc { |k| keys.include?(k) }) do
      ModLoader.stub(:input_press?, proc { |k| keys.include?(k) }) do
        ModLoader.stub(:input_repeat?, proc { |k| keys.include?(k) }) do
          SceneManager.stub(:scene, @scene) { ModLoader::Hotkeys.update(@scene) }
          C.update_input
          C.update_input # Runtime can service the chat twice in one frame.
        end
      end
    end
  end

  def test_guest_waits_for_host_echo_and_rejects_direct_peer_messages
    R.client.stub(:send_packet, proc { |p| @packets << p }) { assert C.send_text('Привет; мир!') }
    assert_equal [[P::CHAT, "\nПривет; мир!"]], @packets.map { |p| [p.type, p.data] }
    assert_empty C.history
    R.client.send(:on_packet_read, 99, BasicNetworkPacket.new(P::CHAT, 42, BSMP::Wire.pack("Fake\nwrong")))
    assert_empty C.history
    R.client.send(:on_packet_read, 42, BasicNetworkPacket.new(P::CHAT, 42, BSMP::Wire.pack("Аня\nПривет; мир!")))
    assert_equal [['Аня', 'Привет; мир!']], C.history
  end

  def test_host_assigns_name_and_broadcasts_to_all_including_sender
    S.instance_variable_set(:@role, :host)
    R.server.clients << BSMP::ServerClient.new(7, 0) << BSMP::ServerClient.new(8, 0)
    R.players.add(7, 'Аня')
    R.server.stub(:send_control, proc { |*args| @packets << args }) do
      R.server.send(:on_packet_read, 7, BasicNetworkPacket.new(P::CHAT, 999, BSMP::Wire.pack("Impersonated\nПривет")))
      assert_equal [[7, P::CHAT, "Аня\nПривет"], [8, P::CHAT, "Аня\nПривет"]], @packets
      assert_equal [['Аня', 'Привет']], C.history
      R.server.send(:on_packet_read, 99, BasicNetworkPacket.new(P::CHAT, 7, BSMP::Wire.pack("Unknown\nNo")))
      assert_equal 2, @packets.size
      C.receive_client(7, "Name\nToo soon")
      assert_equal 1, C.history.size
    end
  end

  def test_codec_and_history_are_bounded_and_plain_text
    assert_equal ['Имя', '\\C[2] текст'], C::Message.decode("Имя\n\\C[2] текст")
    assert_nil C::Message.decode("bad\n\xFF".force_encoding('UTF-8'))
    assert_nil C::Message.decode('missing separator')
    assert_nil C::Message.decode("Name\n  ")
    assert_nil C::Message.decode("Name\n" + 'a' * 1300)
    assert_equal 256, C::Message.decode("Name\n" + 'Я' * 300)[1].size
    110.times { |n| C.append('Name', n.to_s) }
    assert_equal 100, C.history.size
    assert_equal ['Name', '10'], C.history.first
  end

  def test_keyboard_open_type_send_and_release_capture
    tick(K::F6)
    assert C.active?
    assert_equal :chat, ModLoader::InputCapture.owner
    assert C.input_blocked?
    ModLoader::TextInput.stub(:character, 'Я') { tick(0x41) }
    assert_equal 'Я', C.input.text
    assert_equal 0, Input.dir4
    R.client.stub(:send_packet, proc { |p| @packets << p }) { tick(K::RETURN) }
    refute C.active?
    assert_nil ModLoader::InputCapture.owner
    assert C.input_blocked?, 'closing Enter must not activate game input in the same frame'
    Graphics.frame_count += 1
    ModLoader.stub(:input_press?, true) { assert C.input_blocked? }
    ModLoader.stub(:input_press?, false) { refute C.input_blocked? }
    assert_equal "\nЯ", @packets.first.data
  end

  def test_editor_moves_cursor_and_limits_paste_without_losing_the_suffix
    tick(K::F6)
    C.input.replace('Я' * 254 + '!')
    tick(K::LEFT)
    ModLoader::Clipboard.stub(:read, "😀лишнее\n") { tick(K::CTRL, K::V, K::RETURN) }
    assert C.active?, 'pasting must not send even when Enter is pressed in the same frame'
    assert_equal 'Я' * 254 + '😀!', C.input.text
    assert_equal 255, C.input.cursor
    tick(K::BACK)
    assert_equal 'Я' * 254 + '!', C.input.text
    tick(K::HOME)
    tick(K::DELETE)
    ModLoader::TextInput.stub(:character, 'Ю') { tick(K::A) }
    assert_equal 'Ю' + 'Я' * 253 + '!', C.input.text
    tick(K::RIGHT)
    assert_equal 2, C.input.cursor
    tick(K::END)
    assert_equal C.input.text.length, C.input.cursor
    copied = []
    ModLoader::Clipboard.stub(:write, proc { |text| copied << text }) { tick(K::CTRL, K::C) }
    assert_equal [C.input.text], copied
    ModLoader::Clipboard.stub(:read, nil) { tick(K::CTRL, K::V, K::RETURN) }
    assert C.active?
    R.client.stub(:send_packet, proc { |packet| @packets << packet }) { tick(K::RETURN) }
    assert_equal "\nЮ" + 'Я' * 253 + '!', @packets.first.data
    assert_equal '', C.input.text
    assert_equal 0, C.input.cursor
  end

  def test_escape_clears_draft_and_history_scroll_stays_with_chat
    12.times { |i| C.append('Peer', i.to_s) }
    tick(K::F6)
    C.input.replace('черновик')
    tick(K::PRIOR)
    assert_equal 5, C.scroll
    tick(K::NEXT)
    assert_equal 0, C.scroll
    assert_equal 'черновик', C.input.text
    tick(K::ESC)
    refute C.active?
    assert_equal '', C.input.text
    assert_nil ModLoader::InputCapture.owner
  end

  def test_menu_scene_change_and_disconnect_release_chat
    ModLoader::InputCapture.acquire(:menu)
    C.open
    refute C.active?
    ModLoader::InputCapture.reset
    C.open
    Scene_Base.new.terminate
    refute C.active?
    assert_nil ModLoader::InputCapture.owner
    C.append('Name', 'Hello')
    C.open
    S.emit(:disconnected, :left)
    refute C.active?
    assert_empty C.history
    refute C.visible?
  end

end
