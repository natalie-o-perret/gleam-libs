import gleam/int
import gleam/io
import gleam/list
import gleam/result
import gleam/string
import gleam_torrent/metainfo

@external(erlang, "torrent_ffi", "args")
fn args() -> List(String)

@external(erlang, "torrent_ffi", "read")
fn read(path: String) -> Result(BitArray, String)

@external(erlang, "torrent_ffi", "hex")
pub fn hex(data: BitArray) -> String

@external(erlang, "torrent_ffi", "fail")
fn fail(message: String) -> Nil

pub fn info(data: BitArray) -> Result(String, String) {
  use meta <- result.try(metainfo.decode(data))
  let files =
    meta.files
    |> list.map(fn(file) {
      "  "
      <> string.join(file.path, "/")
      <> "  ("
      <> int.to_string(file.length)
      <> " bytes)"
    })
    |> string.join("\n")
  Ok(
    "Name:         "
    <> meta.name
    <> "\nInfoHash:     "
    <> hex(meta.info_hash)
    <> "\nPieceLength:  "
    <> int.to_string(meta.piece_length)
    <> "\nPieces:       "
    <> int.to_string(list.length(meta.pieces))
    <> "\nTotalLength:  "
    <> int.to_string(metainfo.total_length(meta))
    <> optional_line("Announce", meta.announce)
    <> optional_line("Comment", meta.comment)
    <> optional_line("CreatedBy", meta.created_by)
    <> case meta.multi_file {
      True -> "\nFiles:\n" <> files
      False -> ""
    }
    <> case meta.trackers {
      [] -> ""
      trackers ->
        "\nTrackers:\n"
        <> string.join(list.map(trackers, fn(url) { "  " <> url }), "\n")
    },
  )
}

fn optional_line(label: String, value: String) -> String {
  case value {
    "" -> ""
    value -> "\n" <> string.pad_end(label <> ":", 14, " ") <> value
  }
}

pub fn main() {
  case args() {
    ["info", path] ->
      case read(path) |> result.try(info) {
        Ok(text) -> io.println(text)
        Error(error) -> fail(error)
      }
    _ -> fail("usage: gleam run -- info <file.torrent>")
  }
}
