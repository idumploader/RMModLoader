# BSMP Console — commands on ExecutorEnvironment, loaded after ExecutorScene.
# set_skin is provided by 705 - ExecutorDefaultCommands.rb.

module ExecutorEnvironment
  def self.set_nick(nick)
    $game_player.nickname = nick
  end

  def self.mech
    return SceneManager.scene.spriteset.character_sprites[-1]
  end

  def self.make_server(type = BSMP.settings.lobby_type, max_players = BSMP.settings.max_players)
    # BSMP::Runtime.server = BSMP::Server.new
    BSMP::Runtime.server.create_lobby(type, max_players)
  end

  def self.make_test_client
    # BSMP::Runtime.client = BSMP::Client.new
    return if not BSMP::Runtime.server.running?
    BSMP::Runtime.client.connect_loopback(BSMP::Runtime.server)
  end

  def self.make_test_player
    return if not BSMP::Runtime.server.running?
    player_id = BSMP::Runtime.server.get_lobby_owner

    client = BSMP::ServerClient.new(player_id, 1)
    BSMP::Runtime.server.add_client(client)
    BSMP::Runtime.client.update_player_data
  end

  def self.delete_test_player
    return if not BSMP::Runtime.server.running?
    player_id = BSMP::Runtime.server.get_lobby_owner

    client = BSMP::Runtime.server.find_client(player_id)
    BSMP::Runtime.server.delete_client(client) if client
  end

  def self.send_c2s_packet(type, data)
    return if not BSMP::Runtime.client.connected?
    packet = BasicNetworkPacket.new(type, 0, data)
    BSMP::Runtime.client.send_packet(packet)
  end

  def self.read_s2c_packets
    return if not BSMP::Runtime.server.running?
    BSMP::Runtime.server.read_packets
  end

  def self.show_test_window
    $bwnd = BSMP::Progress_Window.new()
    $bwnd.waiting = true
    $bwnd.text = BSMP.t("bsmp.save_transfer")
    $bwnd.progress = 0.3
    $game_temp.streffect.push($bwnd)
  end
end
