import gleam/list
import gleam/result
import gleam/string
import gleam_data.{type Value, Array, Number, Object}
import gleam_data/json

/// Decode every document in a YAML stream. Mapping keys must be strings.
@external(erlang, "gleam_data_ffi", "yaml_decode")
pub fn decode_all(input: String) -> Result(List(Value), String)

pub fn decode(input: String) -> Result(Value, String) {
  use docs <- result.try(decode_all(input))
  case docs {
    [doc] -> Ok(doc)
    _ -> Error("expected exactly one YAML document")
  }
}

pub fn valid(input: String) -> Bool {
  result.is_ok(decode_all(input))
}

pub fn encode(value: Value) -> Result(String, String) {
  use output <- result.try(render(value, 0))
  Ok(output <> "\n")
}

pub fn encode_all(docs: List(Value)) -> Result(String, String) {
  use docs <- result.try(list.try_map(docs, encode))
  Ok(string.join(docs, "---\n"))
}

/// Value-based formatting. Comments, aliases and scalar styles are not retained.
pub fn format(input: String) -> Result(String, String) {
  use docs <- result.try(decode_all(input))
  encode_all(docs)
}

fn render(value: Value, depth: Int) -> Result(String, String) {
  let pad = string.repeat("  ", depth)
  case value {
    Object(_) ->
      case is_container(value) {
        True -> render_object(value, pad, depth)
        False -> Ok(pad <> "{}")
      }
    _ -> render_other(value, pad, depth)
  }
}

fn render_object(
  value: Value,
  pad: String,
  depth: Int,
) -> Result(String, String) {
  case value {
    Object(fields) -> {
      use lines <- result.try(
        gleam_data.entries(fields)
        |> list.try_map(fn(pair) {
          use child <- result.try(render(pair.1, depth + 1))
          case is_container(pair.1) {
            True -> Ok(pad <> json.quote(pair.0) <> ":\n" <> child)
            False ->
              Ok(pad <> json.quote(pair.0) <> ": " <> string.trim_start(child))
          }
        }),
      )
      Ok(string.join(lines, "\n"))
    }
    _ -> Error("expected object")
  }
}

fn render_other(
  value: Value,
  pad: String,
  depth: Int,
) -> Result(String, String) {
  case value {
    Number("inf") -> Ok(pad <> ".inf")
    Number("-inf") -> Ok(pad <> "-.inf")
    Number("nan") -> Ok(pad <> ".nan")
    Array([_, ..] as items) -> {
      use lines <- result.try(
        list.try_map(items, fn(item) {
          use child <- result.try(render(item, depth + 1))
          case is_container(item) {
            True -> Ok(pad <> "-\n" <> child)
            False -> Ok(pad <> "- " <> string.trim_start(child))
          }
        }),
      )
      Ok(string.join(lines, "\n"))
    }
    _ -> json.encode(value) |> result.map(fn(s) { pad <> s })
  }
}

fn is_container(value: Value) -> Bool {
  case value {
    Object(fields) -> !list.is_empty(gleam_data.entries(fields))
    Array(items) -> !list.is_empty(items)
    _ -> False
  }
}
