import gleam/json as encoding
import gleam/list
import gleam/result
import gleam/string
import gleam_data.{type Value, Array, Bool, DateTime, Null, Number, Object, Text}

@external(erlang, "gleam_data_ffi", "json_decode")
pub fn decode(input: String) -> Result(Value, String)

/// A single JSON number token, without whitespace or machine-number range limits.
@external(erlang, "gleam_data_ffi", "json_number")
pub fn valid_number(token: String) -> Bool

pub fn valid(input: String) -> Bool {
  result.is_ok(decode(input))
}

pub fn quote(input: String) -> String {
  encoding.string(input) |> encoding.to_string
}

pub fn encode(value: Value) -> Result(String, String) {
  render(value, 0, False)
}

pub fn pretty(value: Value) -> Result(String, String) {
  use output <- result.try(render(value, 0, True))
  Ok(output <> "\n")
}

pub fn format(input: String) -> Result(String, String) {
  use value <- result.try(decode(input))
  pretty(value)
}

/// Remove insignificant whitespace without changing key order or token spelling.
pub fn compact(input: String) -> Result(String, String) {
  use _ <- result.try(decode(input))
  Ok(
    strip(string.to_graphemes(input), False, False, [])
    |> list.reverse
    |> string.concat,
  )
}

fn strip(
  chars: List(String),
  quoted: Bool,
  escaped: Bool,
  acc: List(String),
) -> List(String) {
  case chars {
    [] -> acc
    [char, ..rest] ->
      case quoted {
        True ->
          case escaped {
            True -> strip(rest, True, False, [char, ..acc])
            False ->
              case char {
                "\\" -> strip(rest, True, True, [char, ..acc])
                "\"" -> strip(rest, False, False, [char, ..acc])
                _ -> strip(rest, True, False, [char, ..acc])
              }
          }
        False ->
          case char {
            " " | "\t" | "\r" | "\n" | "\r\n" -> strip(rest, False, False, acc)
            "\"" -> strip(rest, True, False, [char, ..acc])
            _ -> strip(rest, False, False, [char, ..acc])
          }
      }
  }
}

fn render(value: Value, depth: Int, pretty: Bool) -> Result(String, String) {
  case value {
    Null -> Ok("null")
    Bool(b) ->
      Ok(case b {
        True -> "true"
        False -> "false"
      })
    Text(s) | DateTime(s) -> Ok(quote(s))
    Number(n) ->
      case valid_number(n) {
        True -> Ok(n)
        False -> Error("invalid JSON number: " <> n)
      }
    Array(items) -> {
      use items <- result.try(
        list.try_map(items, fn(v) { render(v, depth + 1, pretty) }),
      )
      Ok(collection(items, "[", "]", depth, pretty))
    }
    Object(fields) -> {
      use fields <- result.try(
        gleam_data.entries(fields)
        |> list.try_map(fn(pair) {
          use value <- result.try(render(pair.1, depth + 1, pretty))
          let separator = case pretty {
            True -> ": "
            False -> ":"
          }
          Ok(quote(pair.0) <> separator <> value)
        }),
      )
      Ok(collection(fields, "{", "}", depth, pretty))
    }
  }
}

fn collection(
  items: List(String),
  open: String,
  close: String,
  depth: Int,
  pretty: Bool,
) -> String {
  case items, pretty {
    [], _ -> open <> close
    _, False -> open <> string.join(items, ",") <> close
    _, True -> {
      let pad = string.repeat("  ", depth + 1)
      open
      <> "\n"
      <> pad
      <> string.join(items, ",\n" <> pad)
      <> "\n"
      <> string.repeat("  ", depth)
      <> close
    }
  }
}
