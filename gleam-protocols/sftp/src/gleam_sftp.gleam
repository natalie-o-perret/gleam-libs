import gleam/bit_array
import gleam/result

pub type Packet {
  Packet(kind: Int, payload: BitArray)
}

pub type Channel {
  Channel(
    read: fn(Int) -> Result(BitArray, String),
    write: fn(BitArray) -> Result(Nil, String),
  )
}

pub fn encode(packet: Packet) -> Result(BitArray, String) {
  use _ <- result.try(bytes(packet.payload))
  let length = bit_array.byte_size(packet.payload) + 1
  case packet.kind >= 0 && packet.kind <= 255 && length <= 16_777_216 {
    True -> Ok(<<length:32, packet.kind, packet.payload:bits>>)
    False -> Error("invalid SFTP type or packet length")
  }
}

pub fn decode(data: BitArray) -> Result(#(Packet, BitArray), String) {
  use _ <- result.try(bytes(data))
  case data {
    <<length:32, body:bytes-size(length), rest:bits>>
      if length > 0 && length <= 16_777_216
    ->
      case body {
        <<kind, payload:bits>> -> Ok(#(Packet(kind, payload), rest))
        _ -> Error("empty packet")
      }
    _ -> Error("truncated or oversized SFTP packet")
  }
}

pub fn receive(channel: Channel) -> Result(Packet, String) {
  use header <- result.try(channel.read(4))
  case header {
    <<length:32>> if length > 0 && length <= 16_777_216 -> {
      use body <- result.try(
        channel.read(length)
        |> result.map_error(fn(error) {
          case error {
            "closed" -> "truncated SFTP packet body"
            other -> other
          }
        }),
      )
      use pair <- result.try(decode(<<header:bits, body:bits>>))
      case pair.1 {
        <<>> -> Ok(pair.0)
        _ -> Error("channel returned excess data")
      }
    }
    _ -> Error("invalid SFTP frame length")
  }
}

pub fn send(channel: Channel, packet: Packet) -> Result(Nil, String) {
  use data <- result.try(encode(packet))
  channel.write(data)
}

pub fn string(data: BitArray) -> Result(BitArray, String) {
  use _ <- result.try(bytes(data))
  case bit_array.byte_size(data) <= 16_777_216 {
    True -> Ok(<<bit_array.byte_size(data):32, data:bits>>)
    False -> Error("SFTP string exceeds frame limit")
  }
}

/// Checks byte alignment before a bit array crosses a wire or OS boundary.
pub fn bytes(data: BitArray) -> Result(Nil, String) {
  case bit_array.bit_size(data) % 8 == 0 {
    True -> Ok(Nil)
    False -> Error("SFTP values must contain whole bytes")
  }
}

pub fn text(data: String) -> BitArray {
  let data = bit_array.from_string(data)
  <<bit_array.byte_size(data):32, data:bits>>
}

pub fn read_string(data: BitArray) -> Result(#(BitArray, BitArray), String) {
  use _ <- result.try(bytes(data))
  case data {
    <<length:32, value:bytes-size(length), rest:bits>> if length <= 16_777_216 ->
      Ok(#(value, rest))
    _ -> Error("truncated SFTP string")
  }
}

pub fn read_text(data: BitArray) -> Result(#(String, BitArray), String) {
  use pair <- result.try(read_string(data))
  use text <- result.try(
    bit_array.to_string(pair.0)
    |> result.map_error(fn(_) { "invalid UTF-8 path or text" }),
  )
  Ok(#(text, pair.1))
}

pub fn read_u32(data: BitArray) -> Result(#(Int, BitArray), String) {
  use _ <- result.try(bytes(data))
  case data {
    <<n:32, rest:bits>> -> Ok(#(n, rest))
    _ -> Error("truncated uint32")
  }
}

pub fn read_u64(data: BitArray) -> Result(#(Int, BitArray), String) {
  use _ <- result.try(bytes(data))
  case data {
    <<n:64, rest:bits>> -> Ok(#(n, rest))
    _ -> Error("truncated uint64")
  }
}

pub fn u32(n: Int) -> Bool {
  n >= 0 && n <= 4_294_967_295
}

pub fn u64(n: Int) -> Bool {
  n >= 0 && n <= 18_446_744_073_709_551_615
}
