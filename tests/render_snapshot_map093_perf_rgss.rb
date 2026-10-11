module RenderSnapshotMap093Perf
  def self.run(scene)
    begin
      ModLoader.render_snapshot_probe_optimization(2)
      [0,3,0].each_with_index do |mode,trial|
        raise 'mode rejected' unless ModLoader.render_snapshot_probe_frame_mode(mode)
        30.times { scene.update }
        puts "PERF_BEGIN trial=#{trial} #{ModLoader.render_snapshot_probe_frame_status}"
        ModLoader.map_frame_probe_start
        started=Time.now
        240.times { scene.update }
        wall=(Time.now-started)*1000
        puts "PERF_RESULT trial=#{trial} mode=#{mode} size=#{Graphics.width}x#{Graphics.height} wall_ms=#{wall} #{ModLoader.map_frame_probe_stop}"
        state=ModLoader.render_snapshot_probe_frame_status
        puts "PERF_END trial=#{trial} #{state}"
        raise state unless state.include?('"error":""') && state.include?('"fallback":false')
        raise state if mode==3 && !state.include?('"checks":6')
        raise state unless state.include?("\"mode\":#{mode}")
      end
    ensure
      ModLoader.render_snapshot_probe_frame_mode(0)
    end
  end
end
