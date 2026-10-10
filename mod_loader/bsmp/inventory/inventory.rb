# Database item identity shared by loot, battle rewards and player trade.
module BSMP
  module Inventory
    def self.item(type, id)
      table = [$data_items, $data_weapons, $data_armors][type] if (0..2).include?(type)
      table && id > 0 ? table[id] : nil
    end

    def self.identity(item)
      type = case item
      when RPG::Item then 0
      when RPG::Weapon then 1
      when RPG::Armor then 2
      end
      type ? [type, item.id] : nil
    end

    def self.key_item?(item)
      item.is_a?(RPG::Item) && item.key_item?
    end

    def self.tradeable?(item)
      key = identity(item)
      !!key && !key_item?(item) && !Config::TRADE_ITEM_BLACKLIST.include?(key)
    end
  end
end
