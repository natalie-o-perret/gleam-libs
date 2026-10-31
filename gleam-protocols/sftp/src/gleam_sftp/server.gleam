import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/result
import gleam/string
import gleam_sftp.{type Channel, Packet}
import gleam_sftp/attrs
import gleam_sftp/request.{
  type Request, Close, Fstat, Lstat, Mkdir, Open, OpenDir, Read, ReadDir,
  Realpath, Remove, Rename, Rmdir, Stat, Write,
}
import gleam_sftp/response.{
  type Response, Attrs, Data, Handle, Name, Names, Status,
}

pub type Entry {
  File(BitArray)
  Directory
}

type OpenHandle {
  FileHandle(path: String, flags: Int)
  DirectoryHandle(path: String, drained: Bool)
}

pub opaque type Server {
  Server(
    entries: Dict(String, Entry),
    handles: Dict(BitArray, OpenHandle),
    next_handle: Int,
  )
}

pub fn new() -> Server {
  Server(dict.from_list([#("/", Directory)]), dict.new(), 1)
}

pub fn get(server: Server, path: String) -> Result(BitArray, String) {
  use path <- result.try(resolve(path))
  case dict.get(server.entries, path) {
    Ok(File(data)) -> Ok(data)
    _ -> Error("not a file")
  }
}

pub fn put(
  server: Server,
  path: String,
  data: BitArray,
) -> Result(Server, String) {
  use _ <- result.try(gleam_sftp.bytes(data))
  use path <- result.try(resolve(path))
  use _ <- result.try(parent_exists(server, path))
  use _ <- result.try(case dict.get(server.entries, path) {
    Ok(Directory) -> Error("cannot overwrite a directory")
    _ -> Ok(Nil)
  })
  let entries = dict.insert(server.entries, path, File(data))
  let total =
    list.fold(dict.values(entries), 0, fn(n, e) {
      case e {
        File(data) -> n + bit_array.byte_size(data)
        Directory -> n
      }
    })
  case path != "/" && total <= 16_777_216 && dict.size(entries) <= 1000 {
    True -> Ok(Server(..server, entries: entries))
    False -> Error("virtual filesystem quota exceeded")
  }
}

pub fn resolve(path: String) -> Result(String, String) {
  case
    string.length(path) <= 4096
    && !list.any(["\u{0}", "\\"], fn(c) { string.contains(path, c) })
  {
    False -> Error("invalid virtual path")
    True -> {
      use parts <- result.try(normalise(string.split(path, "/"), []))
      Ok("/" <> string.join(list.reverse(parts), "/"))
    }
  }
}

fn normalise(
  parts: List(String),
  acc: List(String),
) -> Result(List(String), String) {
  case parts {
    [] -> Ok(acc)
    ["", ..rest] | [".", ..rest] -> normalise(rest, acc)
    ["..", ..rest] ->
      case acc {
        [] -> Error("path escapes root")
        [_, ..acc] -> normalise(rest, acc)
      }
    [part, ..rest] -> normalise(rest, [part, ..acc])
  }
}

fn parent(path: String) -> String {
  case
    path
    |> string.split("/")
    |> list.reverse
    |> list.drop(1)
    |> list.reverse
    |> string.join("/")
  {
    "" -> "/"
    other -> other
  }
}

fn parent_exists(server: Server, path: String) -> Result(Nil, String) {
  case dict.get(server.entries, parent(path)) {
    Ok(Directory) -> Ok(Nil)
    _ -> Error("parent directory missing")
  }
}

fn metadata(entry: Entry) -> attrs.Attributes {
  case entry {
    File(data) ->
      attrs.Attributes(
        ..attrs.empty(),
        size: Some(bit_array.byte_size(data)),
        permissions: Some(33_188),
      )
    Directory ->
      attrs.Attributes(
        ..attrs.empty(),
        size: Some(0),
        permissions: Some(16_877),
      )
  }
}

fn status(server: Server, code: Int, message: String) -> #(Server, Response) {
  #(server, Status(code, message, ""))
}

fn new_handle(server: Server, handle: OpenHandle) -> #(Server, Response) {
  case dict.size(server.handles) < 128 {
    False -> status(server, 4, "Handle limit exceeded")
    True -> {
      let id = bit_array.from_string("h" <> int.to_string(server.next_handle))
      #(
        Server(
          ..server,
          handles: dict.insert(server.handles, id, handle),
          next_handle: server.next_handle + 1,
        ),
        Handle(id),
      )
    }
  }
}

pub fn handle(server: Server, request: Request) -> #(Server, Response) {
  case request {
    Fstat(id) ->
      case dict.get(server.handles, id) {
        Ok(FileHandle(path, _)) -> handle(server, Stat(path))
        _ -> status(server, 4, "Invalid file handle")
      }
    Close(id) ->
      case dict.get(server.handles, id) {
        Ok(_) ->
          status(
            Server(..server, handles: dict.delete(server.handles, id)),
            0,
            "",
          )
        Error(_) -> status(server, 4, "Invalid handle")
      }
    Read(id, offset, length) ->
      case dict.get(server.handles, id) {
        Ok(FileHandle(path, flags))
          if offset >= 0 && length > 0 && length <= 32_768
        ->
          case int.bitwise_and(flags, 1) != 0, get(server, path) {
            True, Ok(data) -> {
              let size = int.min(length, bit_array.byte_size(data) - offset)
              case size > 0 {
                False -> status(server, 1, "EOF")
                True ->
                  case data {
                    <<_:bytes-size(offset), block:bytes-size(size), _:bits>> -> #(
                      server,
                      Data(block),
                    )
                    _ -> status(server, 4, "Invalid read")
                  }
              }
            }
            _, _ -> status(server, 3, "Not readable")
          }
        _ -> status(server, 4, "Invalid handle or read length")
      }
    Write(id, offset, data) ->
      case dict.get(server.handles, id) {
        Ok(FileHandle(path, flags)) if offset >= 0 ->
          case
            int.bitwise_and(flags, 2) != 0,
            get(server, path),
            bit_array.byte_size(data) <= 32_768
            && bit_array.bit_size(data) % 8 == 0
          {
            True, Ok(previous), True -> {
              let offset = case int.bitwise_and(flags, 4) != 0 {
                True -> bit_array.byte_size(previous)
                False -> offset
              }
              case
                offset <= 16_777_216
                && offset + bit_array.byte_size(data) <= 16_777_216
              {
                False -> status(server, 4, "File quota exceeded")
                True -> {
                  let padding =
                    int.max(0, offset - bit_array.byte_size(previous))
                  let previous = <<
                    previous:bits,
                    { bit_array.concat(list.repeat(<<0>>, padding)) }:bits,
                  >>
                  let assert <<before:bytes-size(offset), after:bits>> =
                    previous
                  let skip =
                    int.min(
                      bit_array.byte_size(data),
                      bit_array.byte_size(after),
                    )
                  let assert <<_:bytes-size(skip), after:bits>> = after
                  case
                    put(server, path, <<before:bits, data:bits, after:bits>>)
                  {
                    Ok(server) -> status(server, 0, "")
                    Error(_) -> status(server, 4, "File quota exceeded")
                  }
                }
              }
            }
            _, _, _ -> status(server, 3, "Not writable")
          }
        _ -> status(server, 4, "Invalid handle")
      }
    ReadDir(id) ->
      case dict.get(server.handles, id) {
        Ok(DirectoryHandle(_, True)) -> status(server, 1, "EOF")
        Ok(DirectoryHandle(path, False)) -> {
          let names =
            server.entries
            |> dict.to_list
            |> list.filter(fn(pair) { pair.0 != path && parent(pair.0) == path })
            |> list.map(fn(pair) {
              Name(
                string.split(pair.0, "/") |> list.last |> result.unwrap(""),
                "",
                metadata(pair.1),
              )
            })
          let server =
            Server(
              ..server,
              handles: dict.insert(
                server.handles,
                id,
                DirectoryHandle(path, True),
              ),
            )
          case names {
            [] -> status(server, 1, "EOF")
            _ -> #(server, Names(names))
          }
        }
        _ -> status(server, 4, "Not a directory handle")
      }
    Rename(from, to) -> rename(server, from, to)
    _ -> {
      let path = case request {
        Open(p, _, _)
        | Stat(p)
        | Lstat(p)
        | OpenDir(p)
        | Mkdir(p, _)
        | Rmdir(p)
        | Remove(p)
        | Realpath(p) -> p
        _ -> ""
      }
      case resolve(path) {
        Error(_) -> status(server, 3, "Invalid path")
        Ok(path) -> path_request(server, path, request)
      }
    }
  }
}

fn path_request(
  server: Server,
  path: String,
  request: Request,
) -> #(Server, Response) {
  case dict.size(server.handles) >= 128, request {
    True, Open(_, _, _) -> status(server, 4, "Handle limit exceeded")
    _, _ -> path_request_available(server, path, request)
  }
}

fn path_request_available(
  server: Server,
  path: String,
  request: Request,
) -> #(Server, Response) {
  case request {
    Stat(_) | Lstat(_) ->
      case dict.get(server.entries, path) {
        Ok(entry) -> #(server, Attrs(metadata(entry)))
        Error(_) -> status(server, 2, "No such file")
      }
    Realpath(_) -> #(server, Names([Name(path, "", attrs.empty())]))
    Open(_, flags, attributes) -> {
      let _ = attributes
      let existing = dict.get(server.entries, path)
      let write = int.bitwise_and(flags, 2) != 0
      let create = int.bitwise_and(flags, 8) != 0
      let truncate = int.bitwise_and(flags, 16) != 0
      let exclusive = int.bitwise_and(flags, 32) != 0
      case
        flags > 0
        && flags <= 63
        && { int.bitwise_and(flags, 3) != 0 }
        && { !truncate || write }
        && { !exclusive || create }
        && { int.bitwise_and(flags, 4) == 0 || write }
      {
        False -> status(server, 4, "Invalid open flags")
        True ->
          case existing {
            Ok(Directory) -> status(server, 4, "Is a directory")
            Ok(File(_)) if exclusive -> status(server, 4, "File exists")
            Error(_) if !create -> status(server, 2, "No such file")
            _ -> {
              let prepared = case existing, truncate {
                Error(_), _ | _, True -> put(server, path, <<>>)
                _, _ -> Ok(server)
              }
              case prepared {
                Ok(server) -> new_handle(server, FileHandle(path, flags))
                Error(_) -> status(server, 4, "Cannot create file")
              }
            }
          }
      }
    }
    OpenDir(_) ->
      case dict.get(server.entries, path) {
        Ok(Directory) -> new_handle(server, DirectoryHandle(path, False))
        _ -> status(server, 2, "Not a directory")
      }
    Mkdir(_, _) ->
      case
        parent_exists(server, path),
        dict.has_key(server.entries, path),
        dict.size(server.entries) < 1000
      {
        Ok(_), False, True ->
          status(
            Server(
              ..server,
              entries: dict.insert(server.entries, path, Directory),
            ),
            0,
            "",
          )
        _, _, _ -> status(server, 4, "Cannot create directory")
      }
    Remove(_) ->
      case dict.get(server.entries, path), open_path(server, path) {
        Ok(File(_)), False ->
          status(
            Server(..server, entries: dict.delete(server.entries, path)),
            0,
            "",
          )
        _, _ -> status(server, 4, "File missing or open")
      }
    Rmdir(_) ->
      case
        dict.get(server.entries, path),
        list.any(dict.keys(server.entries), fn(p) {
          p != path && parent(p) == path
        }),
        open_path(server, path)
      {
        Ok(Directory), False, False if path != "/" ->
          status(
            Server(..server, entries: dict.delete(server.entries, path)),
            0,
            "",
          )
        _, _, _ -> status(server, 4, "Directory unavailable, open or nonempty")
      }
    _ -> status(server, 8, "Unsupported operation")
  }
}

fn open_path(server: Server, path: String) -> Bool {
  list.any(dict.values(server.handles), fn(handle) {
    case handle {
      FileHandle(p, _) | DirectoryHandle(p, _) -> p == path
    }
  })
}

fn rename(server: Server, from: String, to: String) -> #(Server, Response) {
  case resolve(from), resolve(to) {
    Ok(from), Ok(to) ->
      case
        dict.get(server.entries, from),
        dict.has_key(server.entries, to),
        parent_exists(server, to),
        list.any(dict.keys(server.entries), fn(path) {
          { path == from || string.starts_with(path, from <> "/") }
          && open_path(server, path)
        })
      {
        Ok(_), False, Ok(_), False if from != "/" -> {
          let moved =
            server.entries
            |> dict.to_list
            |> list.filter(fn(pair) {
              pair.0 == from || string.starts_with(pair.0, from <> "/")
            })
          case to == from || string.starts_with(to, from <> "/") {
            True -> status(server, 4, "Cannot move a directory into itself")
            False -> {
              let entries =
                list.fold(moved, server.entries, fn(entries, pair) {
                  dict.delete(entries, pair.0)
                })
              let entries =
                list.fold(moved, entries, fn(entries, pair) {
                  let suffix = string.drop_start(pair.0, string.length(from))
                  dict.insert(entries, to <> suffix, pair.1)
                })
              status(Server(..server, entries: entries), 0, "")
            }
          }
        }
        _, _, _, _ ->
          status(server, 4, "Only closed entries can be renamed to a new path")
      }
    _, _ -> status(server, 3, "Invalid path")
  }
}

/// Authentication and SSH encryption belong to the supplied channel, not SFTP.
pub fn serve(channel: Channel, server: Server) -> Result(Server, String) {
  use packet <- result.try(gleam_sftp.receive(channel))
  case packet {
    Packet(1, <<3:32>>) -> {
      use _ <- result.try(gleam_sftp.send(channel, Packet(2, <<3:32>>)))
      serve_loop(channel, server)
    }
    _ -> Error("expected SFTP INIT v3")
  }
}

fn serve_loop(channel: Channel, server: Server) -> Result(Server, String) {
  case gleam_sftp.receive(channel) {
    Error("closed") -> Ok(Server(..server, handles: dict.new()))
    Error(error) -> Error(error)
    Ok(packet) ->
      case request.decode(packet) {
        Ok(#(id, request)) -> {
          let #(server, response) = handle(server, request)
          use packet <- result.try(response.encode(id, response))
          use _ <- result.try(gleam_sftp.send(channel, packet))
          serve_loop(channel, server)
        }
        Error(_) ->
          case gleam_sftp.read_u32(packet.payload) {
            Ok(#(id, _)) -> {
              let code = case packet.kind {
                3
                | 4
                | 5
                | 6
                | 7
                | 8
                | 9
                | 10
                | 11
                | 12
                | 13
                | 14
                | 15
                | 16
                | 17
                | 18 -> 5
                _ -> 8
              }
              use packet <- result.try(response.encode(
                id,
                Status(code, "Malformed or unsupported request", ""),
              ))
              use _ <- result.try(gleam_sftp.send(channel, packet))
              serve_loop(channel, server)
            }
            Error(_) -> Error("missing request id")
          }
      }
  }
}
