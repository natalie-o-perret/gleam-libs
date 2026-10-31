import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam_data.{type Value, Array, Number, Object, Text}

@external(erlang, "gleam_data_ffi", "identifier_name")
pub fn identifier_name(name: String) -> Bool

@external(erlang, "gleam_data_ffi", "identifier_shape")
fn shape(value: String) -> String

@external(erlang, "gleam_data_ffi", "random_like")
fn random_like(value: String, kind: String) -> Result(String, String)

/// Per-call random replacements. Not complete privacy redaction.
pub fn identifiers(value: Value) -> Result(Value, String) {
  use output <- result.try(apply(value, "", dict.new()))
  Ok(output.0)
}

fn apply(
  value: Value,
  name: String,
  state: Dict(String, String),
) -> Result(#(Value, Dict(String, String)), String) {
  case value {
    Text("") -> Ok(#(value, state))
    Text(s) ->
      case identifier_name(name) || shape(s) != "like" {
        True -> {
          use #(replacement, state) <- result.try(mapped(
            "string:" <> s,
            s,
            shape(s),
            state,
          ))
          Ok(#(Text(replacement), state))
        }
        False -> Ok(#(value, state))
      }
    Number(n) ->
      case identifier_name(name) {
        False -> Ok(#(value, state))
        True -> {
          case int.parse(n) {
            Ok(_) -> {
              use #(replacement, state) <- result.try(mapped(
                "int:" <> n,
                n,
                "decimal",
                state,
              ))
              Ok(#(Number(replacement), state))
            }
            Error(_) ->
              case float.parse(n) {
                Ok(f) ->
                  case f == float.floor(f) {
                    True -> {
                      let original = int.to_string(float.truncate(f))
                      use #(replacement, state) <- result.try(mapped(
                        "float:" <> original,
                        original,
                        "decimal",
                        state,
                      ))
                      Ok(#(Number(replacement <> ".0"), state))
                    }
                    False -> Ok(#(value, state))
                  }
                _ -> Ok(#(value, state))
              }
          }
        }
      }
    Array(items) -> {
      use output <- result.try(
        list.try_fold(items, #([], state), fn(acc, item) {
          use child <- result.try(apply(item, name, acc.1))
          Ok(#([child.0, ..acc.0], child.1))
        }),
      )
      Ok(#(Array(list.reverse(output.0)), output.1))
    }
    Object(fields) -> {
      use output <- result.try(
        gleam_data.entries(fields)
        |> list.try_fold(#(dict.new(), state), fn(acc, pair) {
          use child <- result.try(apply(pair.1, pair.0, acc.1))
          use #(key, state) <- result.try(case shape(pair.0) {
            "like" -> Ok(#(pair.0, child.1))
            kind -> mapped("string:" <> pair.0, pair.0, kind, child.1)
          })
          case dict.has_key(acc.0, key) {
            True -> Error("anonymised object key collision")
            False -> Ok(#(dict.insert(acc.0, key, child.0), state))
          }
        }),
      )
      Ok(#(Object(output.0), output.1))
    }
    _ -> Ok(#(value, state))
  }
}

fn mapped(
  key: String,
  original: String,
  kind: String,
  state: Dict(String, String),
) -> Result(#(String, Dict(String, String)), String) {
  case dict.get(state, key) {
    Ok(replacement) -> Ok(#(replacement, state))
    Error(_) -> {
      use replacement <- result.try(random_like(original, kind))
      Ok(#(replacement, dict.insert(state, key, replacement)))
    }
  }
}
