import gleam/bit_array
import gleam/list
import gleam/result

pub fn new(count: Int) -> Result(BitArray, String) {
  case count >= 0 && count <= 134_217_728 {
    True -> Ok(bit_array.concat(list.repeat(<<0>>, { count + 7 } / 8)))
    False -> Error("invalid bitfield size")
  }
}

pub fn has(field: BitArray, index: Int) -> Bool {
  case index >= 0 {
    False -> False
    True ->
      case field {
        <<_:size(index), value:1, _:bits>> -> value == 1
        _ -> False
      }
  }
}

pub fn set(
  field: BitArray,
  index: Int,
  present: Bool,
) -> Result(BitArray, String) {
  case index >= 0 {
    False -> Error("negative piece index")
    True ->
      case field {
        <<before:bits-size(index), _:1, after:bits>> ->
          Ok(<<
            before:bits,
            {
              case present {
                True -> 1
                False -> 0
              }
            }:1,
            after:bits,
          >>)
        _ -> Error("piece index outside bitfield")
      }
  }
}

pub fn count(field: BitArray) -> Int {
  count_bits(field, 0)
}

fn count_bits(field: BitArray, acc: Int) -> Int {
  case field {
    <<n:1, rest:bits>> -> count_bits(rest, acc + n)
    _ -> acc
  }
}

pub fn validate(field: BitArray, pieces: Int) -> Result(Nil, String) {
  use expected <- result.try(new(pieces))
  case bit_array.bit_size(expected) == bit_array.bit_size(field) {
    False -> Error("wrong bitfield length")
    True ->
      case field {
        <<_:size(pieces), padding:bits>> ->
          case count(padding) {
            0 -> Ok(Nil)
            _ -> Error("nonzero padding bits")
          }
        _ -> Error("short bitfield")
      }
  }
}
