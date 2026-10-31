import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_irc/transport.{type Listener, type Socket}

@external(erlang, "irc_transport_ffi", "connect_data")
pub fn connect_data(address: Int, port: Int) -> Result(Socket, String)

@external(erlang, "irc_transport_ffi", "listen_data")
pub fn listen_loopback() -> Result(#(Listener, Int), String)

@external(erlang, "irc_transport_ffi", "read_data")
fn read_data(socket: Socket, length: Int) -> Result(BitArray, String)

/// DCC is plaintext. Dial only after the user approves the offered destination.
pub fn send_data(
  socket: Socket,
  data: BitArray,
  resume: Int,
) -> Result(Nil, String) {
  case
    resume >= 0
    && bit_array.bit_size(data) % 8 == 0
    && resume <= bit_array.byte_size(data)
    && bit_array.byte_size(data) <= 16_777_216
  {
    False -> Error("invalid resume offset or DCC file exceeds 16 MiB")
    True ->
      case data {
        <<_:bytes-size(resume), remaining:bits>> ->
          send_blocks(socket, remaining, resume)
        _ -> Error("invalid resume offset")
      }
  }
}

fn send_blocks(
  socket: Socket,
  data: BitArray,
  offset: Int,
) -> Result(Nil, String) {
  case data {
    <<>> -> Ok(Nil)
    _ -> {
      let size = int.min(16_384, bit_array.byte_size(data))
      let assert <<block:bytes-size(size), rest:bits>> = data
      use _ <- result.try(transport.send(socket, block))
      use ack <- result.try(read_data(socket, 4))
      let next = offset + size
      case ack {
        <<count:32>> if count == next % 4_294_967_296 ->
          send_blocks(socket, rest, next)
        _ -> Error("invalid DCC acknowledgement")
      }
    }
  }
}

pub fn receive_data(
  socket: Socket,
  size: Int,
  resume: Int,
) -> Result(BitArray, String) {
  case size >= 0 && size <= 16_777_216 && resume >= 0 && resume <= size {
    True -> receive_blocks(socket, size, resume, [])
    False -> Error("invalid DCC size or resume offset")
  }
}

fn receive_blocks(
  socket: Socket,
  size: Int,
  offset: Int,
  acc: List(BitArray),
) -> Result(BitArray, String) {
  case offset == size {
    True -> Ok(acc |> list.reverse |> bit_array.concat)
    False -> {
      let length = int.min(16_384, size - offset)
      use block <- result.try(read_data(socket, length))
      use _ <- result.try(case bit_array.bit_size(block) == length * 8 {
        True -> Ok(Nil)
        False -> Error("truncated DCC transfer")
      })
      let offset = offset + length
      use ack <- result.try(acknowledgement(offset))
      use _ <- result.try(transport.send(socket, ack))
      receive_blocks(socket, size, offset, [block, ..acc])
    }
  }
}

pub type Offer {
  Offer(filename: String, address: Int, port: Int, size: Int, token: Int)
}

pub fn parse_send(text: String) -> Result(Offer, String) {
  let parts = string.split(text, " ") |> list.filter(fn(s) { s != "" })
  case parts {
    [filename, address, port, size, ..rest] -> {
      use address <- result.try(number(address, 4_294_967_295))
      use port <- result.try(number(port, 65_535))
      use size <- result.try(number(size, 9_223_372_036_854_775_807))
      use token <- result.try(case rest {
        [] -> Ok(0)
        [token] -> number(token, 4_294_967_295)
        _ -> Error("too many DCC arguments")
      })
      use _ <- result.try(safe_filename(filename))
      case port > 0 || token > 0 {
        True -> Ok(Offer(filename, address, port, size, token))
        False -> Error("passive DCC requires token")
      }
    }
    _ -> Error("expected filename address port size and optional token")
  }
}

fn number(text: String, max: Int) -> Result(Int, String) {
  use n <- result.try(
    int.parse(text) |> result.map_error(fn(_) { "invalid DCC integer" }),
  )
  case n >= 0 && n <= max {
    True -> Ok(n)
    False -> Error("DCC integer out of range")
  }
}

fn safe_filename(text: String) -> Result(Nil, String) {
  case
    text == ""
    || text == "."
    || text == ".."
    || list.any(["/", "\\", "\r", "\n", "\u{0}", "\u{1}", " "], fn(c) {
      string.contains(text, c)
    })
  {
    True -> Error("unsafe DCC filename")
    False -> Ok(Nil)
  }
}

pub fn format_send(offer: Offer) -> Result(String, String) {
  let text =
    offer.filename
    <> " "
    <> int.to_string(offer.address)
    <> " "
    <> int.to_string(offer.port)
    <> " "
    <> int.to_string(offer.size)
    <> {
      case offer.token {
        0 -> ""
        n -> " " <> int.to_string(n)
      }
    }
  use _ <- result.try(parse_send(text))
  Ok("SEND " <> text)
}

pub fn resume(
  filename: String,
  port: Int,
  position: Int,
  accept: Bool,
) -> Result(String, String) {
  use _ <- result.try(safe_filename(filename))
  case port >= 0 && port <= 65_535 && position >= 0 {
    True ->
      Ok(
        {
          case accept {
            True -> "ACCEPT "
            False -> "RESUME "
          }
        }
        <> filename
        <> " "
        <> int.to_string(port)
        <> " "
        <> int.to_string(position),
      )
    False -> Error("invalid DCC resume")
  }
}

pub fn acknowledgement(transferred: Int) -> Result(BitArray, String) {
  case transferred >= 0 {
    True -> Ok(<<{ transferred % 4_294_967_296 }:32>>)
    False -> Error("negative transfer count")
  }
}
