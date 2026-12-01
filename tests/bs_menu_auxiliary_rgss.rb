# Run in BLACK SOULS II after 1113. Creates/disposes test windows only.
# Repeat at startup and after changing render resolution in F10.
module BSMenuAuxiliaryTest
  def self.run
    windows = []
    value = $game_variables[Prico::Var_Num]
    begin
      gold = Window_Gold.new
      windows << gold
      sen = Window_Var.new
      windows << sen
      location = Window_Mapname.new
      windows << location
      gold.y = Graphics.height - gold.height
      scene = Scene_Menu.allocate
      scene.instance_variable_set(:@gold_window, gold)
      scene.instance_variable_set(:@Var_window, sen)
      scene.instance_variable_set(:@map_window, location)
      3.times do
        sen.refresh
        location.refresh
        scene.bsresolution_place_auxiliary_windows
      end
      raise 'Sen width differs from menu column' unless sen.width == gold.width
      raise 'Sen font differs from menu' unless sen.contents.font.size == gold.contents.font.size
      raise 'Sen second line clipped' unless sen.line_height * 2 - BSResolutionFix.pixels(4) <= sen.contents.height
      raise 'Gap or overlap below Sen' unless sen.y + sen.height == gold.y
      raise 'Location right edge' unless location.x + location.width == Graphics.width
      raise 'Location bottom edge' unless location.y + location.height == Graphics.height
      windows.each do |w|
        raise 'Window outside screen' unless w.x >= 0 && w.y >= 0 &&
          w.x + w.width <= Graphics.width && w.y + w.height <= Graphics.height
      end
      raise 'Sen value changed' unless value == $game_variables[Prico::Var_Num]
      [:pass, Graphics.width, Graphics.height, sen.width, sen.height, sen.contents.font.size]
    ensure
      windows.each { |w| w.dispose unless w.disposed? }
    end
  end
end
BSMenuAuxiliaryTest.run
