import gleam/result
import gleam_torrent/peer.{type Message}

pub type Connection

@external(erlang, "torrent_network_ffi", "connect")
fn tcp_connect(host: String, port: Int) -> Result(Connection, String)

@external(erlang, "torrent_network_ffi", "read")
fn read(connection: Connection, length: Int) -> Result(BitArray, String)

@external(erlang, "torrent_network_ffi", "send")
fn write(connection: Connection, data: BitArray) -> Result(Nil, String)

@external(erlang, "torrent_network_ffi", "close")
pub fn close(connection: Connection) -> Nil

pub fn connect(
  host: String,
  port: Int,
  info_hash: BitArray,
  peer_id: BitArray,
) -> Result(#(Connection, BitArray), String) {
  use connection <- result.try(tcp_connect(host, port))
  case handshake(connection, info_hash, peer_id) {
    Ok(id) -> Ok(#(connection, id))
    Error(why) -> {
      close(connection)
      Error(why)
    }
  }
}

pub fn handshake(
  connection: Connection,
  info_hash: BitArray,
  peer_id: BitArray,
) -> Result(BitArray, String) {
  use wire <- result.try(peer.handshake(info_hash, peer_id))
  use _ <- result.try(write(connection, wire))
  use wire <- result.try(read(connection, 68))
  use pair <- result.try(peer.parse_handshake(wire, info_hash))
  Ok(pair.0)
}

pub fn send(connection: Connection, message: Message) -> Result(Nil, String) {
  use wire <- result.try(peer.encode(message))
  write(connection, wire)
}

pub fn receive(connection: Connection) -> Result(Message, String) {
  use header <- result.try(read(connection, 4))
  case header {
    <<0:32>> -> Ok(peer.KeepAlive)
    <<length:32>> if length <= 1_048_576 -> {
      use body <- result.try(read(connection, length))
      use pair <- result.try(peer.decode(<<length:32, body:bits>>))
      Ok(pair.0)
    }
    _ -> Error("invalid or oversized peer message length")
  }
}
