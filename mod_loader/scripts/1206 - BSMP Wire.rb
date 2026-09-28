# BSMP Wire — UTF-8 packet reads and binary framing/compression.

$imported ||= {}
if not $imported["IDL-BSMP-Wire"]
$imported["IDL-BSMP-Wire"] = "1.0"

if defined?(BSMP)
# from the C++ byte buffer on every call, and #data= doesn't preserve a string's encoding
# tag. So tagging a packet's data UTF-8 anywhere never sticks — the next getter hands back
# ASCII-8BIT again, and a multibyte name/face later blows up (Encoding::UndefinedConversion
# at a string concat). Fix it once at the source: re-tag UTF-8 on every read. The wire is
# UTF-8, and force_encoding only changes the tag of the throwaway copy the getter returns,
# so the native bytes are untouched and Marshal-based handlers (Wire.unpack, world snapshot)
# stay byte-correct — Wire.unpack re-forces ASCII-8BIT internally before it slices framing.
class BasicNetworkPacket
  alias bsmp_raw_data data
  def data
    d = bsmp_raw_data
    d.is_a?(String) ? d.force_encoding("UTF-8") : d
  end
end

module BSMP
  # Wire framing for BasicNetworkPacket.data: a 1-byte flags header followed by the
  # payload, optionally zlib-compressed. Lives entirely in Ruby — the native packet
  # treats data as an opaque binary blob — so the C++ transport stays untouched and
  # there's room for more flag bits later. Applied ONLY at the true wire boundary
  # (Client/Server send + read); packets dispatched locally stay plaintext.
  module Wire

    FLAG_COMPRESSED = 0x01

    # Below this many bytes deflate rarely wins and just burns CPU, so movement spam
    # and other tiny packets ship raw (paying only the 1-byte flag).
    COMPRESS_THRESHOLD = 256

    # data (any encoding) -> framed binary string: flags byte + payload.
    def self.pack(data)
      bin = data.to_s.dup.force_encoding("ASCII-8BIT")
      if bin.bytesize >= COMPRESS_THRESHOLD
        deflated = Zlib::Deflate.deflate(bin, Zlib::BEST_COMPRESSION)
        # Only flag compressed if it actually shrank (deflate can grow tiny/noisy data).
        return flag_byte(FLAG_COMPRESSED) + deflated if deflated.bytesize < bin.bytesize
      end
      flag_byte(0) + bin
    end

    # framed binary string -> original payload (binary). Tolerates empty input.
    def self.unpack(data)
      return "" if data.nil? or data.bytesize == 0
      # Treat the frame as raw bytes: the packet getter now hands us a UTF-8-tagged string,
      # and [] would then slice by CHARACTERS — wrong for binary framing. Force ASCII-8BIT
      # first so getbyte/[] index by bytes.
      data = data.dup.force_encoding("ASCII-8BIT")
      flags = data.getbyte(0)
      body = data[1, data.bytesize - 1] || ""
      (flags & FLAG_COMPRESSED) != 0 ? Zlib::Inflate.inflate(body) : body
    end

    # Build a framed COPY of packet and hand it to the native sender, leaving the
    # caller's packet untouched (some are dispatched locally right after sending).
    def self.send_framed(user_id, channel_id, packet, flags)
      framed = BasicNetworkPacket.new(packet.type, packet.from_id, pack(packet.data))
      SteamAPI.send_basic_packet(user_id, channel_id, framed, flags)
    end

    def self.flag_byte(bits)
      [bits].pack("C")
    end

  end
end

end # if defined?(BSMP)
end # not $imported["IDL-BSMP-Wire"]
