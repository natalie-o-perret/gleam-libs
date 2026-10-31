import gleam/bit_array
import gleam/result

pub type Socket

pub type Listener

@external(erlang, "ftp_daemon_ffi", "listen_range")
pub fn listen_range(start: Int, end: Int) -> Result(#(Listener, Int), String)

@external(erlang, "ftp_transport_ffi", "connect")
pub fn connect(host: String, port: Int, line: Bool) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "upgrade")
pub fn upgrade(socket: Socket, host: String) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "upgrade")
pub fn upgrade_with_roots(
  socket: Socket,
  host: String,
  roots: List(BitArray),
) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "active_target")
pub fn active_target(
  control: Socket,
  name: String,
  argument: String,
) -> Result(#(String, Int), String)

@external(erlang, "ftp_transport_ffi", "connect_peer")
pub fn connect_peer(
  control: Socket,
  host: String,
  port: Int,
) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "connect_passive")
pub fn connect_passive(control: Socket, port: Int) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "active_listener")
pub fn active_listener(
  control: Socket,
  extended: Bool,
) -> Result(#(Listener, String), String)

@external(erlang, "ftp_transport_ffi", "trusted_local")
pub fn trusted_local(socket: Socket) -> Bool

@external(erlang, "ftp_transport_ffi", "send")
pub fn send(socket: Socket, data: BitArray) -> Result(Nil, String)

@external(erlang, "ftp_transport_ffi", "receive")
pub fn receive(socket: Socket) -> Result(BitArray, String)

@external(erlang, "ftp_transport_ffi", "receive_timeout")
fn receive_timeout(socket: Socket, timeout_ms: Int) -> Result(BitArray, String)

pub fn receive_line_timeout(
  socket: Socket,
  timeout_ms: Int,
) -> Result(String, String) {
  use _ <- result.try(case timeout_ms >= 0 && timeout_ms <= 3_600_000 {
    True -> Ok(Nil)
    False -> Error("invalid read timeout")
  })
  use data <- result.try(receive_timeout(socket, timeout_ms))
  bit_array.to_string(data) |> result.map_error(fn(_) { "invalid UTF-8" })
}

@external(erlang, "ftp_transport_ffi", "close")
pub fn close(socket: Socket) -> Nil

@external(erlang, "ftp_transport_ffi", "listen")
pub fn listen_loopback(
  port: Int,
  line: Bool,
) -> Result(#(Listener, Int), String)

@external(erlang, "ftp_transport_ffi", "accept")
pub fn accept(listener: Listener) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "accept_peer")
pub fn accept_peer(
  listener: Listener,
  control: Socket,
) -> Result(Socket, String)

@external(erlang, "ftp_transport_ffi", "close_listener")
pub fn close_listener(listener: Listener) -> Nil

pub fn receive_line(socket: Socket) -> Result(String, String) {
  use data <- result.try(receive(socket))
  bit_array.to_string(data) |> result.map_error(fn(_) { "invalid UTF-8" })
}

pub fn read_all(socket: Socket, limit: Int) -> Result(BitArray, String) {
  use _ <- result.try(case limit >= 0 {
    True -> Ok(Nil)
    False -> Error("negative transfer limit")
  })
  read_chunks(socket, limit, <<>>)
}

fn read_chunks(
  socket: Socket,
  left: Int,
  acc: BitArray,
) -> Result(BitArray, String) {
  case receive(socket) {
    Error("closed") -> Ok(acc)
    Error(why) -> Error(why)
    Ok(data) ->
      case bit_array.byte_size(data) <= left {
        True ->
          read_chunks(socket, left - bit_array.byte_size(data), <<
            acc:bits,
            data:bits,
          >>)
        False -> Error("data transfer exceeds limit")
      }
  }
}
