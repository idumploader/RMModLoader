# Run after 1115 in BLACK SOULS II; no scene or actor changes.
module BSStatusHeaderTest
  def self.run
    window = Window_Status.new($game_party.menu_actor)
    begin
      window.visible = false
      calls = []
      original = window.method(:draw_text)
      window.define_singleton_method(:draw_text) do |*args|
        if args[0].is_a?(Rect)
          calls << [args[0].clone, args[1].to_s]
        else
          calls << [Rect.new(*args[0,4]), args[4].to_s]
        end
        original.call(*args)
      end
      Window_Status::NUMBER_PAGES.times do |page|
        calls.clear
        window.instance_variable_set(:@page,page)
        window.refresh
        level = calls.find { |rect,text| text == "#{Vocab::level_a} #{$game_party.menu_actor.level}" }
        indicator = calls.find { |rect,text| text == window.bsmenuscale_page_text(page) }
        raise 'Missing level or page indicator' unless level && indicator
        raise 'Level overlaps page indicator' unless level[0].x + level[0].width < indicator[0].x
        logical_width = (window.contents.width / BSResolutionFix.scale).round
        raise 'Page indicator outside contents' unless indicator[0].x >= 0 && indicator[0].x + indicator[0].width <= logical_width
      end
      [:pass, Graphics.width, Graphics.height, Window_Status::NUMBER_PAGES]
    ensure
      window.dispose
    end
  end
end
BSStatusHeaderTest.run
