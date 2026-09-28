# BSMP WorldSnapshot — binary world snapshots and extension callbacks.

$imported ||= {}
if not $imported["IDL-BSMP-WorldSnapshot"]
$imported["IDL-BSMP-WorldSnapshot"] = "1.0"

if defined?(BSMP)

# Format (version-tagged, little bit-twiddling, all ints LEB128 varint):
#   u8   FORMAT
#   u8   MODE  (0 = :whitelist/shared-only, 1 = :blacklist/all-minus-personal) — stamped
#              by the host's BSMP.settings.world_sync_mode; the receiver applies the host's
#              mode. PERSONAL_* ids are excluded in BOTH modes.
#   switches:   FULL     -> varint N, then ceil(N/8) packed bits (index 1..N)
#               FILTERED -> varint COUNT, then COUNT * [varint shared_id, u8 value]
#   variables:  FULL     -> varint COUNT, then COUNT * [varint index, value] (all non-zero)
#               FILTERED -> same shape, but only the SHARED non-zero vars
#                   value = u8 tag + payload; recursive. Tags: 0 int (zigzag),
#                   1 string (len+bytes), 2 array (count + values), 3 true, 4 false,
#                   5 nil, 6 float (8 B LE). Unknown classes -> logged, stored as nil.
#   self-switches: varint COUNT, then COUNT * [varint map_id, varint event_id, u8 ch]
#                   (always world state — same in both modes)
#==============================================================================


module BSMP
  module WorldSnapshot
    # Bump when the wire layout below changes incompatibly.
    FORMAT = 4   # 3: added covenant spirits section. 4: MODE byte + filtered (shared-only) snapshot

    SELF_SWITCH_CHARS = "ABCD"

    # True once a game is actually loaded (the $game_* objects exist). Handshake
    # must not dump/apply from the title screen.
    def self.ready?
      $game_switches and $game_variables and $game_self_switches and $data_system
    end

    # --- generic extension points (game-agnostic) ----------------------------
    # Other modules attach a game-specific payload to the world snapshot and react
    # once it's applied, WITHOUT WorldSnapshot knowing what the payload means. Each extra is
    # keyed and length-framed, so receivers dispatch by key (registration order is
    # irrelevant) and skip unknown keys cleanly; an older host that writes no extras
    # is tolerated (the section is simply absent at EOF). First user: 1280 (BS2
    # bonfire respawn). KEEP game-specific knowledge OUT of here.
    def self.register_extra(key, dumper, loader)
      (@extras ||= {})[key.to_sym] = [dumper, loader]
    end

    # Run blk after a snapshot is fully applied (AFTER the fact-guard is released, so
    # a handler may touch game state — e.g. reserve a player transfer — without its
    # writes being re-broadcast as facts).
    def self.after_apply(&blk)
      (@after_apply ||= []) << blk
    end

    # Length-prefixed (LEB128 count + raw bytes) opaque blob — the framing that makes
    # the extras section order- and version-independent.
    def self.write_blob(w, s)
      s = s.to_s.dup.force_encoding("ASCII-8BIT")
      write_uint(w, s.bytesize)
      w << s
    end

    def self.read_blob(r)
      r.bytes(r.uint)
    end

    def self.dump_extras(w)
      ex = @extras || {}
      write_uint(w, ex.size)
      ex.each do |k, (dumper, _loader)|
        write_blob(w, k.to_s)
        write_blob(w, (dumper.call rescue ""))
      end
    end

    def self.load_extras(r)
      return if r.eof?           # older host: no extras section -> leave defaults
      r.uint.times do
        key  = read_blob(r).to_sym
        data = read_blob(r)      # consumed by length regardless of whether we know it
        e = @extras && @extras[key]
        (e[1].call(data) rescue nil) if e   # unknown key already skipped
      end
    end

    def self.fire_after_apply
      (@after_apply || []).each { |b| b.call rescue nil }
    end

    # --- serialize -----------------------------------------------------------

    def self.dump
      w = "".force_encoding("ASCII-8BIT")
      w << [FORMAT].pack("C")
      # Host-side mode choice, stamped into the blob so the receiver applies the same mode.
      full = (WorldPolicy.own_sync_mode == :blacklist)
      w << [full ? 1 : 0].pack("C")
      dump_switches(w, full)
      dump_variables(w, full)
      dump_self_switches(w)
      dump_spirits(w)
      dump_extras(w)            # game-specific payloads (length-framed, appended last)
      w
    end

    # Covenant tokens ("spirits") the party owns — world progress (they unlock summoning
    # that character in battle), so a joiner adopts the host's set.
    def self.dump_spirits(w)
      ids = $game_party ? ($game_party.instance_variable_get(:@spirits) || []) : []
      write_uint(w, ids.size)
      ids.each { |id| write_uint(w, id) }
    end

    def self.dump_switches(w, full)
      if full
        n = WorldPolicy.switch_count
        write_uint(w, n)
        bytes = Array.new((n + 7) / 8, 0)
        (1..n).each do |i|
          # personal switches are never shared, even in :blacklist mode -> leave the bit 0
          bytes[(i - 1) >> 3] |= (1 << ((i - 1) & 7)) if $game_switches[i] and not WorldPolicy.personal_switch?(i)
        end
        w << bytes.pack("C*")
      else
        # Shared switches only: every shared id with its value (incl. false, so a host-OFF
        # clears a guest's stale ON). Peer-local switches are left out entirely.
        ids = WorldPolicy.shared_switch_id_list
        write_uint(w, ids.size)
        ids.each do |i|
          write_uint(w, i)
          w << [$game_switches[i] ? 1 : 0].pack("C")
        end
      end
    end

    def self.dump_variables(w, full)
      indices = if full
        # :blacklist -> every non-zero var EXCEPT personal ones (id_list already excludes
        # personal in :whitelist).
        (1..WorldPolicy.variable_count).select { |i| $game_variables[i] != 0 and not WorldPolicy.personal_variable?(i) }
      else
        WorldPolicy.shared_variable_id_list.select { |i| $game_variables[i] != 0 }
      end
      write_uint(w, indices.size)
      indices.each do |i|
        write_uint(w, i)
        encode_value(w, $game_variables[i])
      end
    end

    def self.dump_self_switches(w)
      data = self_switch_data
      trues = data ? data.select { |_, v| v } : {}
      write_uint(w, trues.size)
      trues.each do |key, _|
        map_id, event_id, ch = key
        write_uint(w, map_id)
        write_uint(w, event_id)
        w << [SELF_SWITCH_CHARS.index(ch) || 0].pack("C")
      end
    end

    # --- deserialize (full replace; host world is canonical) -----------------

    def self.load(blob)
      return false if not ready?
      r = Reader.new(blob)
      format = r.u8
      if format != FORMAT
        p "BSMP::WorldSnapshot: snapshot format #{format} != #{FORMAT}, ignoring"
        return false
      end
      full = (r.u8 == 1)  # host-stamped mode: 1 = :blacklist (all minus personal), 0 = :whitelist
      WorldPolicy.applied_mode = full ? :blacklist : :whitelist  # adopt the host's mode for event-ownership
      # Applying the snapshot writes thousands of switches/vars; guard so the
      # live-sync setter hooks don't re-broadcast each one as a fact.
      WorldSync.apply_fact do
        load_switches(r, full)
        load_variables(r, full)
        load_self_switches(r)
        load_spirits(r)
        load_extras(r)          # stash game-specific payloads (handlers run post-guard)
      end
      $game_map.need_refresh = true if $game_map
      fire_after_apply          # now safe for handlers to touch game state
      true
    end

    def self.load_switches(r, full)
      if full
        n = r.uint
        raw = r.bytes((n + 7) / 8)
        (1..n).each do |i|
          next if WorldPolicy.personal_switch?(i)   # never let the host's world touch our personal switches
          bit = (raw.getbyte((i - 1) >> 3) >> ((i - 1) & 7)) & 1
          $game_switches[i] = (bit == 1)
        end
      else
        # Filtered: set only the shared ids the host sent; peer-local switches untouched.
        count = r.uint
        count.times do
          i = r.uint
          $game_switches[i] = (r.u8 == 1)
        end
      end
    end

    def self.load_variables(r, full)
      if full
        # :blacklist: reset every var (so a guest's stray non-zero doesn't survive) EXCEPT
        # personal ones, then apply the host's set.
        (1..WorldPolicy.variable_count).each { |i| $game_variables[i] = 0 unless WorldPolicy.personal_variable?(i) }
      else
        # Filtered: clear only the SHARED vars (so a host-zero shared var clears the guest's
        # stale value), leaving the guest's peer-local vars intact, then apply the host's set.
        WorldPolicy.shared_variable_id_list.each { |i| $game_variables[i] = 0 }
      end
      count = r.uint
      count.times do
        i = r.uint
        v = decode_value(r)                       # consume to keep the stream aligned
        $game_variables[i] = v unless WorldPolicy.personal_variable?(i)  # never apply personal (defends vs old host)
      end
    end

    # Recursive value codec for variable contents. Only ever constructs plain
    # Ruby primitives (no object instantiation from peer data), so it's RCE-safe
    # unlike Marshal.load.
    def self.encode_value(w, v)
      case v
      when Integer
        w << [0].pack("C")
        write_sint(w, v)
      when String
        b = v.dup.force_encoding("ASCII-8BIT")
        w << [1].pack("C")
        write_uint(w, b.bytesize)
        w << b
      when Array
        w << [2].pack("C")
        write_uint(w, v.size)
        v.each { |e| encode_value(w, e) }
      when TrueClass
        w << [3].pack("C")
      when FalseClass
        w << [4].pack("C")
      when NilClass
        w << [5].pack("C")
      when Float
        w << [6].pack("C")
        w << [v].pack("E") # 8-byte little-endian double
      else
        # Unknown class (Hash, Symbol, custom object): can't safely transfer.
        # Store as nil so the stream stays deterministic; log it.
        p "BSMP::WorldSnapshot: unsupported value class #{v.class}, stored as nil"
        w << [5].pack("C")
      end
    end

    def self.decode_value(r)
      tag = r.u8
      case tag
      when 0 then r.sint
      when 1 then r.bytes(r.uint).force_encoding("UTF-8")
      when 2
        Array.new(r.uint) { decode_value(r) }
      when 3 then true
      when 4 then false
      when 5 then nil
      when 6 then r.bytes(8).unpack("E")[0]
      else nil
      end
    end

    def self.load_self_switches(r)
      data = self_switch_data
      data.clear if data # full replace; we re-add only the host's true ones
      count = r.uint
      count.times do
        map_id   = r.uint
        event_id = r.uint
        ch       = SELF_SWITCH_CHARS[r.u8, 1] || "A"
        $game_self_switches[[map_id, event_id, ch]] = true
      end
    end

    def self.load_spirits(r)
      n = r.uint
      ids = []
      n.times { ids << r.uint }          # always drain the bytes first (spirits is the last
                                          # section, so an early return below is still safe)
      return unless $game_party and $game_party.respond_to?(:add_spirit)
      # add_spirit is idempotent; we're inside the apply_fact guard so it won't echo.
      ids.each { |id| $game_party.add_spirit(id) }
    end

    # --- counts / internals --------------------------------------------------

    def self.self_switch_data
      $game_self_switches.instance_variable_get(:@data)
    end

    # --- varint primitives ---------------------------------------------------

    # Unsigned LEB128.
    def self.write_uint(w, n)
      raise "write_uint: negative #{n}" if n < 0
      loop do
        b = n & 0x7F
        n >>= 7
        if n == 0
          w << [b].pack("C")
          break
        end
        w << [b | 0x80].pack("C")
      end
    end

    # Signed via zigzag (Bignum-safe: no fixed-width shift).
    def self.write_sint(w, n)
      write_uint(w, n >= 0 ? n * 2 : -n * 2 - 1)
    end

    # Cursor reader over a binary string.
    class Reader
      def initialize(str)
        @s = str.dup.force_encoding("ASCII-8BIT")
        @pos = 0
      end

      def u8
        b = @s.getbyte(@pos)
        @pos += 1
        b
      end

      def uint
        result = 0
        shift = 0
        loop do
          b = @s.getbyte(@pos)
          @pos += 1
          result |= (b & 0x7F) << shift
          break if (b & 0x80) == 0
          shift += 7
        end
        result
      end

      def sint
        z = uint
        z.even? ? z >> 1 : -((z + 1) >> 1)
      end

      def bytes(n)
        s = @s[@pos, n] || ""
        @pos += n
        s
      end

      def eof?
        @pos >= @s.bytesize
      end
    end

  end

end # module BSMP

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-WorldSnapshot"]
