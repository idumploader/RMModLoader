module BSMP
  module Trade
    # Bag quantities exclude equipment. Reserve both outgoing stock and incoming
    # capacity until the coordinator's decision. Concurrent event/network changes
    # to those items wait behind the decision; they are never discarded.
    class Reservation
      attr_reader :party

      def initialize(party, outgoing, incoming)
        @party, @outgoing, @incoming = party, outgoing, incoming
        @queued, @items = [], {}
        (outgoing + incoming).each do |type, id, count|
          item = Inventory.item(type, id)
          raise ArgumentError, 'untradeable item' unless Inventory.tradeable?(item)
          @items[[type, id]] = item
        end
        @items.each do |key, item|
          count = party.item_number(item)
          give, take = quantity(outgoing, key), quantity(incoming, key)
          raise ArgumentError, 'inventory changed' if count < give
          raise ArgumentError, 'inventory full' if count - give + take > party.max_item_number(item)
        end
      end

      def quantity(offer, key)
        row = offer.find { |type, id, _| [type, id] == key }
        row ? row[2] : 0
      end

      def queue(party, item, amount, include_equip)
        return false if @applying || !@party.equal?(party) || !@items.value?(item)
        @queued << [item, amount, include_equip]
        true
      end

      def available_count(party, item, count)
        return count if @applying || !@party.equal?(party) || !@items.value?(item)
        reserved = quantity(@outgoing, Inventory.identity(item))
        spent = @queued.inject(0) { |sum, row| sum + (row[0] == item && row[1] < 0 ? row[1] : 0) }
        [count - reserved + spent, 0].max
      end

      def finish(commit)
        return if @finished
        @applying = true
        # Apply one net delta per item: reciprocal offers cannot hit a temporary
        # stack limit, and no interpreter command can broadcast this as loot.
        @items.each do |key, item|
          delta = quantity(@incoming, key) - quantity(@outgoing, key)
          @party.gain_item(item, delta) if commit && delta != 0
        end
        @finished = true
        @queued.each { |args| @party.gain_item(*args) }
        @queued.clear
      ensure
        @applying = false
      end
    end
  end
end

class Game_Party
  alias bsmp_trade_item_number item_number
  def item_number(item)
    count = bsmp_trade_item_number(item)
    reservation = BSMP::Trade.reservation
    reservation ? reservation.available_count(self, item, count) : count
  end

  alias bsmp_trade_gain_item gain_item
  def gain_item(item, amount, include_equip = false)
    reservation = BSMP::Trade.reservation
    return if reservation && reservation.queue(self, item, amount, include_equip)
    bsmp_trade_gain_item(item, amount, include_equip)
  end
end
