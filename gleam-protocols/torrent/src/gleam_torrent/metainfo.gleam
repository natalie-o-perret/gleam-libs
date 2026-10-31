import gleam/list
import gleam/result
import gleam/string
import gleam_torrent/bencode.{type Value, Integer, Items}
import gleam_torrent/piece

pub type File {
  File(path: List(String), length: Int)
}

pub type MetaInfo {
  MetaInfo(
    name: String,
    info_hash: BitArray,
    piece_length: Int,
    pieces: List(BitArray),
    files: List(File),
    multi_file: Bool,
    announce: String,
    announce_list: List(List(String)),
    trackers: List(String),
    comment: String,
    created_by: String,
    creation_date: Int,
  )
}

pub fn decode(data: BitArray) -> Result(MetaInfo, String) {
  use root <- result.try(bencode.decode(data))
  use info <- result.try(bencode.get(root, "info"))
  use name <- result.try(field_text(info, "name"))
  use _ <- result.try(safe_component(name))
  use length <- result.try(field_int(info, "piece length"))
  use hashes <- result.try(
    bencode.get(info, "pieces") |> result.try(bencode.bytes),
  )
  use pieces <- result.try(split_hashes(hashes, []))
  use files <- result.try(
    case bencode.get(info, "files"), bencode.get(info, "length") {
      Ok(Items(entries)), Error(_) -> list.try_map(entries, parse_file)
      Error(_), Ok(Integer(n)) if n >= 0 -> Ok([File([name], n)])
      _, _ -> Error("expected either files or length")
    },
  )
  let total = list.fold(files, 0, fn(n, file) { n + file.length })
  use _ <- result.try(case length > 0 && length <= 16_777_216 {
    True ->
      case list.length(pieces) == { total + length - 1 } / length {
        True -> Ok(Nil)
        False -> Error("piece count does not match content length")
      }
    False -> Error("invalid piece length")
  })
  use encoded <- result.try(bencode.encode(info))
  let announce = field_text(root, "announce") |> result.unwrap("")
  let announce_list = case bencode.get(root, "announce-list") {
    Ok(Items(tiers)) ->
      list.filter_map(tiers, fn(tier) {
        case tier {
          Items(urls) -> Ok(list.filter_map(urls, bencode.text))
          _ -> Error(Nil)
        }
      })
    _ -> []
  }
  let trackers =
    [announce, ..list.flatten(announce_list)]
    |> list.map(string.trim)
    |> list.filter(fn(s) { s != "" })
    |> list.unique
  Ok(MetaInfo(
    name,
    piece.sha1(encoded),
    length,
    pieces,
    files,
    case bencode.get(info, "files") {
      Ok(_) -> True
      Error(_) -> False
    },
    announce,
    announce_list,
    trackers,
    field_text(root, "comment") |> result.unwrap(""),
    field_text(root, "created by") |> result.unwrap(""),
    field_int(root, "creation date") |> result.unwrap(0),
  ))
}

fn field_text(value: Value, key: String) -> Result(String, String) {
  bencode.get(value, key) |> result.try(bencode.text)
}

fn field_int(value: Value, key: String) -> Result(Int, String) {
  bencode.get(value, key) |> result.try(bencode.integer)
}

fn split_hashes(
  bytes: BitArray,
  acc: List(BitArray),
) -> Result(List(BitArray), String) {
  case bytes {
    <<>> -> Ok(list.reverse(acc))
    <<hash:bytes-size(20), rest:bits>> -> split_hashes(rest, [hash, ..acc])
    _ -> Error("pieces length is not a multiple of 20")
  }
}

fn parse_file(value: Value) -> Result(File, String) {
  use length <- result.try(field_int(value, "length"))
  use path <- result.try(bencode.get(value, "path"))
  case length, path {
    n, Items([_, ..] as parts) if n >= 0 -> {
      use parts <- result.try(
        list.try_map(parts, fn(part) {
          use text <- result.try(bencode.text(part))
          use _ <- result.try(safe_component(text))
          Ok(text)
        }),
      )
      Ok(File(parts, n))
    }
    _, _ -> Error("invalid torrent file")
  }
}

fn safe_component(text: String) -> Result(Nil, String) {
  case
    text == ""
    || text == "."
    || text == ".."
    || string.contains(text, "/")
    || string.contains(text, "\\")
    || string.contains(text, "\u{0}")
  {
    True -> Error("unsafe torrent path component")
    False -> Ok(Nil)
  }
}

pub fn total_length(info: MetaInfo) -> Int {
  list.fold(info.files, 0, fn(n, file) { n + file.length })
}
