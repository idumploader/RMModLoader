# BSMP Console — commands on ExecutorEnvironment, loaded after ExecutorScene.
# set_skin is provided by 705 - ExecutorDefaultCommands.rb.

$imported ||= {}
if not $imported["IDL-BSMP-Console"]
$imported["IDL-BSMP-Console"] = "1.0"

if defined?(BSMP)

module ExecutorEnvironment
  def self.set_nick(nick)
    $game_player.nickname = nick
  end

  def self.mech
    return SceneManager.scene.spriteset.character_sprites[-1]
  end

  def self.make_server(type = BSMP.settings.lobby_type, max_players = BSMP.settings.max_players)
    # $bsmp_server = BSMP::Server.new
    $bsmp_client.leave_lobby if $bsmp_client.connected?
    $bsmp_server.create_lobby(type, max_players)
  end

  def self.make_test_client
    # $bsmp_client = BSMP::Client.new
    return if not $bsmp_server.running?
    $bsmp_client.read_channel_id = 1
    $bsmp_client.join_lobby($bsmp_server.lobby_id)
  end

  def self.make_test_player
    return if not $bsmp_server.running?
    player_id = $bsmp_server.get_lobby_owner

    client = BSMP::ServerClient.new(player_id, 1)
    $bsmp_server.add_client(client)
    $bsmp_client.update_player_data
  end

  def self.delete_test_player
    return if not $bsmp_server.running?
    player_id = $bsmp_server.get_lobby_owner

    client = $bsmp_server.find_client(player_id)
    $bsmp_server.delete_client(client) if client
  end

  def self.send_c2s_packet(type, data)
    return if not $bsmp_client.connected?
    packet = BasicNetworkPacket.new(type, 0, data)
    $bsmp_client.send_packet(packet)
  end

  def self.read_s2c_packets
    return if not $bsmp_server.running?
    $bsmp_server.read_packets
  end

  def self.show_test_window
    $bwnd = BSMP::Progress_Window.new()
    $bwnd.text = BSMP.t("bsmp.save_transfer")
    $bwnd.progress = 0.3
    $game_temp.streffect.push($bwnd)
  end
end

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-Console"]
