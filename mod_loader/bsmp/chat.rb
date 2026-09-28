# BSMP Chat — lobby-wide text, host-attributed names and bounded local history.
module BSMP
  module Chat
    HOTKEY = ModLoader::Keyboard::F6
    MAX_TEXT = 256
    MAX_HISTORY = 100
    DISPLAY_SECONDS = 8.0
    MIN_INTERVAL = 0.7
    @history = []
    @received_at = {}
    @draft = ''
    @scroll = 0

    class << self
      attr_reader :history, :draft, :scroll
    end

    module Message
      def self.clean(text, limit)
        text.to_s.gsub(/[[:cntrl:]]/, ' ').strip[0, limit]
      end
      def self.encode(name, text); "#{clean(name, 40)}\n#{clean(text, MAX_TEXT)}"; end
      def self.decode(data)
        return nil if data.bytesize > 1285 || !data.valid_encoding?
        fields = data.split("\n", 2)
        return nil unless fields.size == 2
        name, text = clean(fields[0], 40), clean(fields[1], MAX_TEXT)
        text.empty? ? nil : [name, text]
      end
    end

    def self.available?
      Session.role && Session.state != :connecting && Session.state != :disconnected
    end

    def self.active?; !!@active; end

    def self.append(name, text)
      @history << [name, text]
      @history.shift while @history.size > MAX_HISTORY
      @shown_at = Time.now.to_f
      @scroll = [@scroll + 1, @history.size - 1].min if @scroll > 0
    end

    def self.publish(name, text)
      data = Message.encode(name, text)
      append(name, text)
      Runtime.server.clients.each { |client| Runtime.server.send_control(client.user_id, Protocol::CHAT, data) }
    end

    def self.receive_client(id, data)
      fields = Message.decode(data)
      return unless fields
      time = Time.now.to_f
      previous = @received_at[id]
      return if previous && time >= previous && time - previous < MIN_INTERVAL
      @received_at[id] = time
      player = Runtime.players[id]
      name = player ? player.nickname.to_s : ''
      name = BSMP.t('bsmp.name_player') if name.empty?
      publish(Message.clean(name, 40), fields[1])
    end

    def self.receive_host(data)
      return unless available? && Session.role == :guest
      fields = Message.decode(data)
      append(*fields) if fields
    end

    def self.send_text(text)
      return false unless available?
      text = Message.clean(text, MAX_TEXT)
      return false if text.empty?
      if Session.role == :host
        actor = $game_player && $game_player.actor
        name = actor ? actor.name : BSMP.t('bsmp.connection_host')
        publish(Message.clean(name, 40), text)
      else
        Runtime.client.send_packet(BasicNetworkPacket.new(Protocol::CHAT, 0, Message.encode('', text)))
      end
      true
    end

    def self.open
      return unless available? && ModLoader::InputCapture.acquire(:chat)
      @active, @scroll = true, 0
      @input_frame = Graphics.frame_count
    end

    def self.close
      return unless active?
      @active = false
      ModLoader::InputCapture.release(:chat)
      @draft = ''
    end

    def self.input_blocked?; ModLoader::InputCapture.blocked?; end

    def self.update_input
      return if @input_frame == Graphics.frame_count
      @input_frame = Graphics.frame_count
      unless available?
        close
        return
      end
      return unless active?
      k = ModLoader::Keyboard
      if ModLoader.input_trigger?(k::ESC)
        close
      elsif ModLoader.input_trigger?(k::RETURN)
        close if send_text(@draft)
      elsif ModLoader.input_repeat?(k::BACK)
        @draft = @draft[0...-1]
      elsif ModLoader.input_trigger?(k::PRIOR)
        @scroll = [@scroll + 5, [@history.size - 1, 0].max].min
      elsif ModLoader.input_trigger?(k::NEXT)
        @scroll = [@scroll - 5, 0].max
      else
        # Exclude control, function and navigation keys. OEM keys include punctuation.
        ([k::SPACE] + (0x30..0x5A).to_a + (0x60..0x6F).to_a + (0xBA..0xE2).to_a).each do |key|
          next unless ModLoader.input_trigger?(key)
          value = ModLoader::TextInput.character(key).gsub(/[[:cntrl:]]/, '')
          @draft = (@draft + value)[0, MAX_TEXT]
        end
      end
    end

    def self.visible?
      active? || (@shown_at && Time.now.to_f - @shown_at < DISPLAY_SECONDS)
    end

    def self.peer_left(id); @received_at.delete(id); end

    def self.reset
      close
      @history.clear
      @received_at.clear
      @shown_at = nil
      @scroll = 0
      UI.clear_chat
    end
  end
end

ModLoader::Hotkeys.register(:chat,
  :key => BSMP::Chat::HOTKEY, :capture => :chat,
  :enabled => proc { BSMP::Chat.available? }
) { BSMP::Chat.active? ? BSMP::Chat.close : BSMP::Chat.open }
ModLoader::Hotkeys.on_reset(:chat) { BSMP::Chat.close }

class Scene_Base
  alias bsmp_chat_terminate terminate
  def terminate
    BSMP::Chat.close
    BSMP::UI.clear_chat
    bsmp_chat_terminate
  end

end

BSMP::Session.on(:disconnected) { |reason| BSMP::Chat.reset }
BSMP::Session.on(:peer_left) { |id| BSMP::Chat.peer_left(id) }

BSMP::Events.register(BSMP::Protocol::CHAT,
  :relay => :none,
  :server => proc { |packet| BSMP::Chat.receive_client(packet.from_id, packet.data) },
  :client => proc { |packet| BSMP::Chat.receive_host(packet.data) })
