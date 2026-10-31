import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam/uri
import gleam_torrent/bencode.{type Value, Bytes, Items}

@external(erlang, "torrent_network_ffi", "http_get")
fn http_get(url: String, host: String) -> Result(BitArray, String)

pub fn announce(url: String, request: Announce) -> Result(Response, String) {
  use endpoint <- result.try(
    uri.parse(url) |> result.map_error(fn(_) { "invalid tracker URL" }),
  )
  use host <- result.try(
    case endpoint.scheme, endpoint.host, endpoint.userinfo, endpoint.fragment {
      Some("http"), Some(host), None, None
      | Some("https"), Some(host), None, None
        if host != ""
      -> Ok(host)
      _, _, _, _ ->
        Error("tracker URL must be HTTP(S) without userinfo or fragment")
    },
  )
  use existing <- result.try(case endpoint.query {
    None -> Ok([])
    Some(query) ->
      uri.parse_query(query)
      |> result.map_error(fn(_) { "invalid tracker query" })
  })
  let reserved = [
    "info_hash",
    "peer_id",
    "port",
    "uploaded",
    "downloaded",
    "left",
    "compact",
    "numwant",
    "event",
  ]
  let existing =
    existing
    |> list.filter(fn(pair) { !list.contains(reserved, pair.0) })
    |> uri.query_to_string
  use query <- result.try(query(request))
  let query = case existing {
    "" -> query
    other -> other <> "&" <> query
  }
  let url = uri.to_string(uri.Uri(..endpoint, query: Some(query)))
  use body <- result.try(http_get(url, host))
  decode(body)
}

pub type Peer {
  Peer(host: String, port: Int)
}

pub type Response {
  Response(
    interval: Int,
    min_interval: Int,
    complete: Int,
    incomplete: Int,
    tracker_id: String,
    peers: List(Peer),
  )
}

pub type Event {
  Started
  Stopped
  Completed
  Regular
}

pub type Announce {
  Announce(
    info_hash: BitArray,
    peer_id: BitArray,
    port: Int,
    uploaded: Int,
    downloaded: Int,
    left: Int,
    num_want: Int,
    event: Event,
  )
}

pub fn query(request: Announce) -> Result(String, String) {
  case
    bit_array.bit_size(request.info_hash) == 160
    && bit_array.bit_size(request.peer_id) == 160
    && request.port > 0
    && request.port <= 65_535
    && request.uploaded >= 0
    && request.downloaded >= 0
    && request.left >= 0
  {
    False -> Error("invalid announce request")
    True -> {
      let event = case request.event {
        Started -> "&event=started"
        Stopped -> "&event=stopped"
        Completed -> "&event=completed"
        Regular -> ""
      }
      let want = case request.num_want >= 0 {
        True -> "&numwant=" <> int.to_string(request.num_want)
        False -> ""
      }
      Ok(
        "info_hash="
        <> percent(request.info_hash)
        <> "&peer_id="
        <> percent(request.peer_id)
        <> "&port="
        <> int.to_string(request.port)
        <> "&uploaded="
        <> int.to_string(request.uploaded)
        <> "&downloaded="
        <> int.to_string(request.downloaded)
        <> "&left="
        <> int.to_string(request.left)
        <> "&compact=1"
        <> want
        <> event,
      )
    }
  }
}

fn percent(data: BitArray) -> String {
  case data {
    <<>> -> ""
    <<n, rest:bits>> ->
      "%" <> hex_digit(n / 16) <> hex_digit(n % 16) <> percent(rest)
    _ -> ""
  }
}

fn hex_digit(n: Int) -> String {
  string.slice("0123456789ABCDEF", n, 1)
}

pub fn decode(data: BitArray) -> Result(Response, String) {
  use value <- result.try(bencode.decode(data))
  use _ <- result.try(case value {
    bencode.Dictionary(_) -> Ok(Nil)
    _ -> Error("tracker response must be a dictionary")
  })
  case bencode.get(value, "failure reason") {
    Ok(reason) ->
      Error(bencode.text(reason) |> result.unwrap("tracker failure"))
    Error(_) -> {
      use peers <- result.try(case bencode.get(value, "peers") {
        Ok(Bytes(data)) -> compact(data, [])
        Ok(Items(peers)) -> list.try_map(peers, dictionary_peer)
        Error(_) -> Ok([])
        _ -> Error("invalid peers")
      })
      Ok(Response(
        number(value, "interval"),
        number(value, "min interval"),
        number(value, "complete"),
        number(value, "incomplete"),
        bencode.get(value, "tracker id")
          |> result.try(bencode.text)
          |> result.unwrap(""),
        peers,
      ))
    }
  }
}

fn number(value: Value, key: String) -> Int {
  bencode.get(value, key) |> result.try(bencode.integer) |> result.unwrap(0)
}

fn compact(data: BitArray, acc: List(Peer)) -> Result(List(Peer), String) {
  case data {
    <<>> -> Ok(list.reverse(acc))
    <<a, b, c, d, port:16, rest:bits>> if port > 0 ->
      compact(rest, [
        Peer(list.map([a, b, c, d], int.to_string) |> string.join("."), port),
        ..acc
      ])
    _ -> Error("invalid compact peer list")
  }
}

fn dictionary_peer(value: Value) -> Result(Peer, String) {
  use host <- result.try(bencode.get(value, "ip") |> result.try(bencode.text))
  let port = number(value, "port")
  case host != "" && port > 0 && port <= 65_535 {
    True -> Ok(Peer(host, port))
    False -> Error("invalid peer address")
  }
}
