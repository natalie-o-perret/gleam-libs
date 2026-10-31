import gleam/bit_array
import gleam/result
import gleam_sftp.{type Packet, Packet}
import gleam_sftp/attrs.{type Attributes}

pub type Request {
  Open(path: String, flags: Int, attributes: Attributes)
  Close(handle: BitArray)
  Read(handle: BitArray, offset: Int, length: Int)
  Write(handle: BitArray, offset: Int, data: BitArray)
  Stat(path: String)
  Lstat(path: String)
  Fstat(handle: BitArray)
  Setstat(path: String, attributes: Attributes)
  Fsetstat(handle: BitArray, attributes: Attributes)
  OpenDir(path: String)
  ReadDir(handle: BitArray)
  Mkdir(path: String, attributes: Attributes)
  Rmdir(path: String)
  Remove(path: String)
  Rename(from: String, to: String)
  Realpath(path: String)
}

pub fn encode(id: Int, request: Request) -> Result(Packet, String) {
  use _ <- result.try(case request {
    Close(h) | Fstat(h) | Fsetstat(h, _) | Read(h, _, _) | ReadDir(h) ->
      gleam_sftp.bytes(h)
    Write(h, _, data) -> {
      use _ <- result.try(gleam_sftp.bytes(h))
      gleam_sftp.bytes(data)
    }
    _ -> Ok(Nil)
  })
  use _ <- result.try(case gleam_sftp.u32(id) {
    True -> Ok(Nil)
    False -> Error("invalid request id")
  })
  use pair <- result.try(case request {
    Open(path, flags, attributes) -> {
      use attributes <- result.try(attrs.encode(attributes))
      case flags >= 1 && flags <= 63 {
        True ->
          Ok(#(3, <<gleam_sftp.text(path):bits, flags:32, attributes:bits>>))
        False -> Error("invalid open flags")
      }
    }
    Close(handle) -> {
      use handle <- result.try(gleam_sftp.string(handle))
      Ok(#(4, handle))
    }
    Read(handle, offset, length) ->
      case gleam_sftp.u64(offset) && length > 0 && length <= 32_768 {
        True -> {
          use handle <- result.try(gleam_sftp.string(handle))
          Ok(#(5, <<handle:bits, offset:64, length:32>>))
        }
        False -> Error("read exceeds 32 KiB or invalid offset")
      }
    Write(handle, offset, data) ->
      case gleam_sftp.u64(offset) && bit_array.byte_size(data) <= 32_768 {
        True -> {
          use handle <- result.try(gleam_sftp.string(handle))
          use data <- result.try(gleam_sftp.string(data))
          Ok(
            #(6, <<
              handle:bits,
              offset:64,
              data:bits,
            >>),
          )
        }
        False -> Error("write exceeds 32 KiB or invalid offset")
      }
    Lstat(path) -> Ok(#(7, gleam_sftp.text(path)))
    Fstat(handle) -> {
      use handle <- result.try(gleam_sftp.string(handle))
      Ok(#(8, handle))
    }
    Setstat(path, attributes) -> {
      use attributes <- result.try(attrs.encode(attributes))
      Ok(#(9, <<gleam_sftp.text(path):bits, attributes:bits>>))
    }
    Fsetstat(handle, attributes) -> {
      use handle <- result.try(gleam_sftp.string(handle))
      use attributes <- result.try(attrs.encode(attributes))
      Ok(#(10, <<handle:bits, attributes:bits>>))
    }
    OpenDir(path) -> Ok(#(11, gleam_sftp.text(path)))
    ReadDir(handle) -> {
      use handle <- result.try(gleam_sftp.string(handle))
      Ok(#(12, handle))
    }
    Remove(path) -> Ok(#(13, gleam_sftp.text(path)))
    Mkdir(path, attributes) -> {
      use attributes <- result.try(attrs.encode(attributes))
      Ok(#(14, <<gleam_sftp.text(path):bits, attributes:bits>>))
    }
    Rmdir(path) -> Ok(#(15, gleam_sftp.text(path)))
    Realpath(path) -> Ok(#(16, gleam_sftp.text(path)))
    Stat(path) -> Ok(#(17, gleam_sftp.text(path)))
    Rename(from, to) ->
      Ok(#(18, <<gleam_sftp.text(from):bits, gleam_sftp.text(to):bits>>))
  })
  Ok(Packet(pair.0, <<id:32, pair.1:bits>>))
}

pub fn decode(packet: Packet) -> Result(#(Int, Request), String) {
  use id <- result.try(gleam_sftp.read_u32(packet.payload))
  use parsed <- result.try(case packet.kind {
    3 -> {
      use path <- result.try(gleam_sftp.read_text(id.1))
      use flags <- result.try(gleam_sftp.read_u32(path.1))
      use attributes <- result.try(attrs.decode(flags.1))
      Ok(#(Open(path.0, flags.0, attributes.0), attributes.1))
    }
    4 | 8 | 12 -> {
      use handle <- result.try(gleam_sftp.read_string(id.1))
      Ok(#(
        case packet.kind {
          4 -> Close(handle.0)
          8 -> Fstat(handle.0)
          _ -> ReadDir(handle.0)
        },
        handle.1,
      ))
    }
    5 | 6 -> {
      use handle <- result.try(gleam_sftp.read_string(id.1))
      use offset <- result.try(gleam_sftp.read_u64(handle.1))
      case packet.kind {
        5 -> {
          use length <- result.try(gleam_sftp.read_u32(offset.1))
          Ok(#(Read(handle.0, offset.0, length.0), length.1))
        }
        _ -> {
          use data <- result.try(gleam_sftp.read_string(offset.1))
          Ok(#(Write(handle.0, offset.0, data.0), data.1))
        }
      }
    }
    14 -> {
      use path <- result.try(gleam_sftp.read_text(id.1))
      use attributes <- result.try(attrs.decode(path.1))
      Ok(#(Mkdir(path.0, attributes.0), attributes.1))
    }
    9 | 10 -> {
      use target <- result.try(gleam_sftp.read_string(id.1))
      use attributes <- result.try(attrs.decode(target.1))
      case packet.kind {
        10 -> Ok(#(Fsetstat(target.0, attributes.0), attributes.1))
        _ -> {
          use path <- result.try(
            bit_array.to_string(target.0)
            |> result.map_error(fn(_) { "invalid path encoding" }),
          )
          Ok(#(Setstat(path, attributes.0), attributes.1))
        }
      }
    }
    18 -> {
      use from <- result.try(gleam_sftp.read_text(id.1))
      use to <- result.try(gleam_sftp.read_text(from.1))
      Ok(#(Rename(from.0, to.0), to.1))
    }
    7 | 11 | 13 | 15 | 16 | 17 -> {
      use path <- result.try(gleam_sftp.read_text(id.1))
      let request = case packet.kind {
        7 -> Lstat(path.0)
        11 -> OpenDir(path.0)
        13 -> Remove(path.0)
        15 -> Rmdir(path.0)
        16 -> Realpath(path.0)
        _ -> Stat(path.0)
      }
      Ok(#(request, path.1))
    }
    _ -> Error("unsupported SFTP request")
  })
  use _ <- result.try(case parsed.1 {
    <<>> -> Ok(Nil)
    _ -> Error("trailing request bytes")
  })
  use _ <- result.try(encode(id.0, parsed.0))
  Ok(#(id.0, parsed.0))
}
