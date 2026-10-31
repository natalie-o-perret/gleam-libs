import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam_sftp

/// SFTP v3 uses one flag for the paired access and modification timestamps.
pub type Attributes {
  Attributes(
    size: Option(Int),
    owner: Option(#(Int, Int)),
    permissions: Option(Int),
    times: Option(#(Int, Int)),
    extensions: List(#(BitArray, BitArray)),
  )
}

pub fn empty() -> Attributes {
  Attributes(None, None, None, None, [])
}

pub fn encode(attrs: Attributes) -> Result(BitArray, String) {
  use _ <- result.try(
    case
      list.length(attrs.extensions) <= 1024
      && list.fold(attrs.extensions, 0, fn(n, pair) {
        n + bit_array.byte_size(pair.0) + bit_array.byte_size(pair.1) + 8
      })
      <= 16_777_172
    {
      True -> Ok(Nil)
      False -> Error("attribute extensions exceed limits")
    },
  )
  use encoded_extensions <- result.try(
    list.try_map(attrs.extensions, fn(pair) {
      use name <- result.try(gleam_sftp.string(pair.0))
      use value <- result.try(gleam_sftp.string(pair.1))
      Ok(<<name:bits, value:bits>>)
    }),
  )
  use size <- result.try(case attrs.size {
    None -> Ok(#(0, <<>>))
    Some(n) ->
      case gleam_sftp.u64(n) {
        True -> Ok(#(1, <<n:64>>))
        False -> Error("invalid file size")
      }
  })
  use owner <- result.try(case attrs.owner {
    None -> Ok(#(0, <<>>))
    Some(#(uid, gid)) ->
      case gleam_sftp.u32(uid) && gleam_sftp.u32(gid) {
        True -> Ok(#(2, <<uid:32, gid:32>>))
        False -> Error("invalid owner")
      }
  })
  use mode <- result.try(case attrs.permissions {
    None -> Ok(#(0, <<>>))
    Some(n) ->
      case gleam_sftp.u32(n) {
        True -> Ok(#(4, <<n:32>>))
        False -> Error("invalid mode")
      }
  })
  use times <- result.try(case attrs.times {
    None -> Ok(#(0, <<>>))
    Some(#(atime, mtime)) ->
      case gleam_sftp.u32(atime) && gleam_sftp.u32(mtime) {
        True -> Ok(#(8, <<atime:32, mtime:32>>))
        False -> Error("invalid timestamps")
      }
  })
  use extensions <- result.try(case attrs.extensions {
    [] -> Ok(#(0, <<>>))
    pairs ->
      case list.length(pairs) <= 1024 {
        True ->
          Ok(
            #(2_147_483_648, <<
              list.length(pairs):32,
              { bit_array.concat(encoded_extensions) }:bits,
            >>),
          )
        False -> Error("too many attribute extensions")
      }
  })
  let flags = size.0 + owner.0 + mode.0 + times.0 + extensions.0
  Ok(<<
    flags:32,
    size.1:bits,
    owner.1:bits,
    mode.1:bits,
    times.1:bits,
    extensions.1:bits,
  >>)
}

pub fn decode(data: BitArray) -> Result(#(Attributes, BitArray), String) {
  use _ <- result.try(gleam_sftp.bytes(data))
  use flags <- result.try(gleam_sftp.read_u32(data))
  use _ <- result.try(case int.bitwise_and(flags.0, 2_147_483_663) == flags.0 {
    True -> Ok(Nil)
    False -> Error("unknown v3 attribute flags")
  })
  use size <- result.try(optional(flags.0, 1, flags.1, gleam_sftp.read_u64))
  use owner <- result.try(optional(flags.0, 2, size.1, read_pair))
  use mode <- result.try(optional(flags.0, 4, owner.1, gleam_sftp.read_u32))
  use times <- result.try(optional(flags.0, 8, mode.1, read_pair))
  use extensions <- result.try(
    case int.bitwise_and(flags.0, 2_147_483_648) != 0 {
      False -> Ok(#([], times.1))
      True -> {
        use count <- result.try(gleam_sftp.read_u32(times.1))
        case count.0 <= 1024 {
          True -> read_extensions(count.1, count.0, [])
          False -> Error("too many extensions")
        }
      }
    },
  )
  Ok(#(Attributes(size.0, owner.0, mode.0, times.0, extensions.0), extensions.1))
}

fn optional(
  flags: Int,
  flag: Int,
  data: BitArray,
  read: fn(BitArray) -> Result(#(a, BitArray), String),
) -> Result(#(Option(a), BitArray), String) {
  case int.bitwise_and(flags, flag) != 0 {
    True -> {
      use pair <- result.try(read(data))
      Ok(#(Some(pair.0), pair.1))
    }
    False -> Ok(#(None, data))
  }
}

fn read_pair(data: BitArray) -> Result(#(#(Int, Int), BitArray), String) {
  case data {
    <<a:32, b:32, rest:bits>> -> Ok(#(#(a, b), rest))
    _ -> Error("truncated attribute pair")
  }
}

fn read_extensions(
  data: BitArray,
  count: Int,
  acc: List(#(BitArray, BitArray)),
) -> Result(#(List(#(BitArray, BitArray)), BitArray), String) {
  case count {
    0 -> Ok(#(list.reverse(acc), data))
    _ -> {
      use key <- result.try(gleam_sftp.read_string(data))
      use value <- result.try(gleam_sftp.read_string(key.1))
      read_extensions(value.1, count - 1, [#(key.0, value.0), ..acc])
    }
  }
}
