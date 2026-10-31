import gleam/bit_array
import gleam/int
import gleam/list
import gleam/order
import gleam/result

pub type Value {
  Integer(Int)
  Bytes(BitArray)
  Items(List(Value))
  Dictionary(List(#(BitArray, Value)))
}

pub fn decode(data: BitArray) -> Result(Value, String) {
  use _ <- result.try(case bit_array.byte_size(data) <= 16_777_216 {
    True -> Ok(Nil)
    False -> Error("bencode input exceeds 16 MiB")
  })
  use pair <- result.try(parse(data, 0))
  case pair {
    #(value, <<>>) -> Ok(value)
    _ -> Error("trailing bencode data")
  }
}

fn parse(data: BitArray, depth: Int) -> Result(#(Value, BitArray), String) {
  case depth > 128 {
    True -> Error("bencode nesting exceeds 128")
    False ->
      case data {
        <<105, rest:bits>> -> {
          use pair <- result.try(digits(rest, 101, <<>>, 21))
          use text <- result.try(
            bit_array.to_string(pair.0)
            |> result.map_error(fn(_) { "invalid integer" }),
          )
          use number <- result.try(
            int.parse(text) |> result.map_error(fn(_) { "invalid integer" }),
          )
          case
            int.to_string(number) == text
            && number >= -9_223_372_036_854_775_808
            && number <= 9_223_372_036_854_775_807
          {
            True -> Ok(#(Integer(number), pair.1))
            False -> Error("noncanonical or overflowing integer")
          }
        }
        <<108, rest:bits>> -> items(rest, depth + 1, [])
        <<100, rest:bits>> -> dictionary(rest, depth + 1, [])
        <<n, _:bits>> if n >= 48 && n <= 57 -> {
          use pair <- result.try(read_bytes(data))
          Ok(#(Bytes(pair.0), pair.1))
        }
        _ -> Error("invalid bencode value")
      }
  }
}

fn digits(
  data: BitArray,
  end: Int,
  acc: BitArray,
  left: Int,
) -> Result(#(BitArray, BitArray), String) {
  case data {
    <<n, rest:bits>> if n == end -> Ok(#(acc, rest))
    <<n, rest:bits>> if left > 0 -> digits(rest, end, <<acc:bits, n>>, left - 1)
    _ -> Error("unterminated or oversized number")
  }
}

fn read_bytes(data: BitArray) -> Result(#(BitArray, BitArray), String) {
  use pair <- result.try(digits(data, 58, <<>>, 8))
  use text <- result.try(
    bit_array.to_string(pair.0) |> result.map_error(fn(_) { "invalid length" }),
  )
  use size <- result.try(
    int.parse(text) |> result.map_error(fn(_) { "invalid length" }),
  )
  case size >= 0 && int.to_string(size) == text {
    True ->
      case pair.1 {
        <<value:bytes-size(size), rest:bits>> -> Ok(#(value, rest))
        _ -> Error("truncated string")
      }
    False -> Error("noncanonical length")
  }
}

fn items(
  data: BitArray,
  depth: Int,
  acc: List(Value),
) -> Result(#(Value, BitArray), String) {
  case data {
    <<101, rest:bits>> -> Ok(#(Items(list.reverse(acc)), rest))
    _ -> {
      use pair <- result.try(parse(data, depth))
      items(pair.1, depth, [pair.0, ..acc])
    }
  }
}

fn dictionary(
  data: BitArray,
  depth: Int,
  acc: List(#(BitArray, Value)),
) -> Result(#(Value, BitArray), String) {
  case data {
    <<101, rest:bits>> -> Ok(#(Dictionary(list.reverse(acc)), rest))
    _ -> {
      use key <- result.try(read_bytes(data))
      use _ <- result.try(case acc {
        [#(previous, _), ..] ->
          case compare_bytes(previous, key.0) {
            order.Lt -> Ok(Nil)
            _ -> Error("dictionary keys must be unique and sorted")
          }
        [] -> Ok(Nil)
      })
      use pair <- result.try(parse(key.1, depth))
      dictionary(pair.1, depth, [#(key.0, pair.0), ..acc])
    }
  }
}

pub fn encode(value: Value) -> Result(BitArray, String) {
  case value {
    Integer(n)
      if n >= -9_223_372_036_854_775_808 && n <= 9_223_372_036_854_775_807
    -> Ok(<<105, int.to_string(n):utf8, 101>>)
    Integer(_) -> Error("integer exceeds int64")
    Bytes(data) ->
      case bit_array.bit_size(data) % 8 == 0 {
        True ->
          Ok(<<int.to_string(bit_array.byte_size(data)):utf8, 58, data:bits>>)
        False -> Error("bencode strings must contain whole bytes")
      }
    Items(values) -> {
      use encoded <- result.try(list.try_map(values, encode))
      Ok(<<108, bit_array.concat(encoded):bits, 101>>)
    }
    Dictionary(pairs) -> {
      let pairs = list.sort(pairs, fn(a, b) { compare_bytes(a.0, b.0) })
      use _ <- result.try(unique(pairs))
      use encoded <- result.try(
        list.try_map(pairs, fn(pair) {
          use key <- result.try(encode(Bytes(pair.0)))
          use value <- result.try(encode(pair.1))
          Ok(<<key:bits, value:bits>>)
        }),
      )
      Ok(<<100, bit_array.concat(encoded):bits, 101>>)
    }
  }
}

fn unique(pairs: List(#(BitArray, Value))) -> Result(Nil, String) {
  case pairs {
    [a, b, ..] if a.0 == b.0 -> Error("duplicate dictionary key")
    [_, ..rest] -> unique(rest)
    [] -> Ok(Nil)
  }
}

pub fn get(value: Value, key: String) -> Result(Value, String) {
  case value {
    Dictionary(pairs) ->
      list.key_find(pairs, bit_array.from_string(key))
      |> result.map_error(fn(_) { "missing key: " <> key })
    _ -> Error("expected dictionary")
  }
}

pub fn bytes(value: Value) -> Result(BitArray, String) {
  case value {
    Bytes(data) -> Ok(data)
    _ -> Error("expected bytes")
  }
}

pub fn text(value: Value) -> Result(String, String) {
  use data <- result.try(bytes(value))
  bit_array.to_string(data) |> result.map_error(fn(_) { "invalid UTF-8" })
}

pub fn integer(value: Value) -> Result(Int, String) {
  case value {
    Integer(n) -> Ok(n)
    _ -> Error("expected integer")
  }
}

pub fn compare_bytes(a: BitArray, b: BitArray) -> order.Order {
  case a, b {
    <<>>, <<>> -> order.Eq
    <<>>, _ -> order.Lt
    _, <<>> -> order.Gt
    <<x, xs:bits>>, <<y, ys:bits>> ->
      case int.compare(x, y) {
        order.Eq -> compare_bytes(xs, ys)
        other -> other
      }
    _, _ -> order.Eq
  }
}
