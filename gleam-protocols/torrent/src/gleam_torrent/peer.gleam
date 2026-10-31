import gleam/bit_array
import gleam/result

pub type Message {
  KeepAlive
  Choke
  Unchoke
  Interested
  NotInterested
  Have(Int)
  Bitfield(BitArray)
  Request(index: Int, begin: Int, length: Int)
  Piece(index: Int, begin: Int, data: BitArray)
  Cancel(index: Int, begin: Int, length: Int)
}

pub fn handshake(
  hash: BitArray,
  peer_id: BitArray,
) -> Result(BitArray, String) {
  case bit_array.bit_size(hash) == 160 && bit_array.bit_size(peer_id) == 160 {
    True ->
      Ok(<<19, "BitTorrent protocol":utf8, 0:64, hash:bits, peer_id:bits>>)
    False -> Error("handshake requires 20-byte hash and peer id")
  }
}

pub fn parse_handshake(
  data: BitArray,
  expected_hash: BitArray,
) -> Result(#(BitArray, BitArray), String) {
  case data {
    <<
      19,
      "BitTorrent protocol":utf8,
      _:64,
      hash:bytes-size(20),
      id:bytes-size(20),
      rest:bits,
    >>
      if hash == expected_hash
    -> Ok(#(id, rest))
    _ -> Error("invalid handshake or info hash mismatch")
  }
}

pub fn decode(data: BitArray) -> Result(#(Message, BitArray), String) {
  case data {
    <<0:32, rest:bits>> -> Ok(#(KeepAlive, rest))
    <<size:32, body:bytes-size(size), rest:bits>> if size <= 1_048_576 -> {
      use message <- result.try(parse_body(body))
      Ok(#(message, rest))
    }
    _ -> Error("truncated or oversized peer message")
  }
}

fn parse_body(body: BitArray) -> Result(Message, String) {
  case body {
    <<0>> -> Ok(Choke)
    <<1>> -> Ok(Unchoke)
    <<2>> -> Ok(Interested)
    <<3>> -> Ok(NotInterested)
    <<4, index:32>> -> Ok(Have(index))
    <<5, data:bits>> -> Ok(Bitfield(data))
    <<6, index:32, begin:32, size:32>> if size > 0 && size <= 16_384 ->
      Ok(Request(index, begin, size))
    <<7, index:32, begin:32, data:bits>> ->
      case
        bit_array.byte_size(data) > 0 && bit_array.byte_size(data) <= 16_384
      {
        True -> Ok(Piece(index, begin, data))
        False -> Error("invalid piece block size")
      }
    <<8, index:32, begin:32, size:32>> if size > 0 && size <= 16_384 ->
      Ok(Cancel(index, begin, size))
    _ -> Error("invalid peer message")
  }
}

pub fn encode(message: Message) -> Result(BitArray, String) {
  let body = case message {
    KeepAlive -> <<>>
    Choke -> <<0>>
    Unchoke -> <<1>>
    Interested -> <<2>>
    NotInterested -> <<3>>
    Have(i) -> <<4, i:32>>
    Bitfield(b) -> <<5, b:bits>>
    Request(i, b, n) -> <<6, i:32, b:32, n:32>>
    Piece(i, b, d) -> <<7, i:32, b:32, d:bits>>
    Cancel(i, b, n) -> <<8, i:32, b:32, n:32>>
  }
  use _ <- result.try(case bit_array.bit_size(body) % 8 == 0 {
    True -> Ok(Nil)
    False -> Error("peer messages must contain whole bytes")
  })
  let frame = <<bit_array.byte_size(body):32, body:bits>>
  use parsed <- result.try(decode(frame))
  case parsed.0 == message {
    True -> Ok(frame)
    False -> Error("integer out of uint32 range")
  }
}
