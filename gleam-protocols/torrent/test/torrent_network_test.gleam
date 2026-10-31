import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_torrent/bencode.{Bytes, Dictionary, Integer}
import gleam_torrent/client.{type Connection}
import gleam_torrent/peer
import gleam_torrent/piece
import gleam_torrent/tracker
import gleeunit/should

@external(erlang, "torrent_test_ffi", "loopback")
fn loopback(
  server: fn(Connection) -> Result(Nil, String),
  client: fn(Int) -> Result(Nil, String),
) -> Result(Nil, String)

@external(erlang, "torrent_test_ffi", "line")
fn line(socket: Connection) -> Result(BitArray, String)

@external(erlang, "torrent_network_ffi", "send")
fn send(socket: Connection, data: BitArray) -> Result(Nil, String)

@external(erlang, "torrent_test_ffi", "untrusted_tls")
fn untrusted_tls(client: fn(Int) -> Result(Nil, String)) -> Result(Nil, String)

pub fn peer_loopback_test() {
  let hash = piece.sha1(<<"torrent":utf8>>)
  let id = piece.sha1(<<"peer":utf8>>)
  loopback(
    fn(socket) {
      use remote <- result.try(client.handshake(socket, hash, id))
      use _ <- result.try(case remote == id {
        True -> Ok(Nil)
        False -> Error("peer differs")
      })
      use message <- result.try(client.receive(socket))
      use _ <- result.try(case message {
        peer.Interested -> Ok(Nil)
        _ -> Error("expected Interested")
      })
      client.send(socket, peer.Unchoke)
    },
    fn(port) {
      use connected <- result.try(client.connect("127.0.0.1", port, hash, id))
      let result = {
        use _ <- result.try(client.send(connected.0, peer.Interested))
        use message <- result.try(client.receive(connected.0))
        case message {
          peer.Unchoke -> Ok(Nil)
          _ -> Error("expected Unchoke")
        }
      }
      client.close(connected.0)
      result
    },
  )
  |> should.equal(Ok(Nil))
}

pub fn tracker_http_loopback_test() {
  let assert Ok(body) =
    bencode.encode(
      Dictionary([
        #(<<"interval":utf8>>, Integer(60)),
        #(<<"peers":utf8>>, Bytes(<<127, 0, 0, 1, 6881:16>>)),
      ]),
    )
  loopback(
    fn(socket) {
      use request <- result.try(
        line(socket)
        |> result.try(fn(b) {
          bit_array.to_string(b)
          |> result.map_error(fn(_) { "invalid request" })
        }),
      )
      use _ <- result.try(
        case
          string.contains(request, "GET /announce?")
          && string.contains(request, "info_hash=%")
          && string.contains(request, "token=hello")
        {
          True -> Ok(Nil)
          False -> Error("incorrect announce query")
        },
      )
      use _ <- result.try(headers(socket, 0))
      send(socket, <<
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\nContent-Length: ":utf8,
        int.to_string(bit_array.byte_size(body)):utf8,
        "\r\n\r\n":utf8,
        body:bits,
      >>)
    },
    fn(port) {
      use response <- result.try(tracker.announce(
        "http://127.0.0.1:" <> int.to_string(port) <> "/announce?token=hello",
        tracker.Announce(
          piece.sha1(<<>>),
          piece.sha1(<<>>),
          6881,
          0,
          0,
          3,
          10,
          tracker.Started,
        ),
      ))
      case response.peers {
        [tracker.Peer("127.0.0.1", 6881)] -> Ok(Nil)
        _ -> Error("incorrect tracker peers")
      }
    },
  )
  |> should.equal(Ok(Nil))
}

pub fn tracker_rejects_untrusted_tls_test() {
  untrusted_tls(fn(port) {
    let response =
      tracker.announce(
        "https://127.0.0.1:" <> int.to_string(port) <> "/announce",
        tracker.Announce(
          piece.sha1(<<>>),
          piece.sha1(<<>>),
          6881,
          0,
          0,
          0,
          0,
          tracker.Regular,
        ),
      )
    case response {
      Error(message) ->
        case string.contains(message, "unknown_ca") {
          True -> Ok(Nil)
          False -> Error("unexpected TLS failure: " <> message)
        }
      Ok(_) -> Error("untrusted tracker certificate accepted")
    }
  })
  |> should.equal(Ok(Nil))
}

pub fn tracker_http_limits_test() {
  [
    #(
      "HTTP/1.1 503 Unavailable\r\nRetry-After: 86400\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
      "HTTP status 503",
    ),
    #(
      "HTTP/1.1 200 OK\r\nContent-Length: 1048577\r\nConnection: close\r\n\r\n",
      "body_too_big",
    ),
    #(
      "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n100001\r\n",
      "body_too_long",
    ),
  ]
  |> list.each(fn(response_case) {
    loopback(
      fn(socket) {
        use _ <- result.try(line(socket))
        use _ <- result.try(headers(socket, 0))
        send(socket, bit_array.from_string(response_case.0))
      },
      fn(port) {
        let response =
          tracker.announce(
            "http://127.0.0.1:" <> int.to_string(port) <> "/announce",
            tracker.Announce(
              piece.sha1(<<>>),
              piece.sha1(<<>>),
              6881,
              0,
              0,
              0,
              0,
              tracker.Regular,
            ),
          )
        case response {
          Error(message) ->
            case string.contains(message, response_case.1) {
              True -> Ok(Nil)
              False -> Error("unexpected tracker error: " <> message)
            }
          Ok(_) -> Error("tracker accepted an oversized or failed response")
        }
      },
    )
    |> should.equal(Ok(Nil))
  })
}

fn headers(socket: Connection, count: Int) -> Result(Nil, String) {
  case count < 100 {
    False -> Error("too many HTTP headers")
    True -> {
      use header <- result.try(line(socket))
      case header {
        <<"\r\n":utf8>> -> Ok(Nil)
        _ -> headers(socket, count + 1)
      }
    }
  }
}
