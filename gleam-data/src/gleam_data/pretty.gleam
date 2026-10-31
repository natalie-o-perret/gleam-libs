import gleam/dict
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_data.{type Value, Array, Object, Text}
import gleam_data/json

pub fn render(value: Value) -> Result(String, String) {
  case value {
    Array([_, ..] as rows) ->
      case table(rows) {
        Ok(output) -> Ok(output)
        Error(_) -> tree(value)
      }
    Object(_) -> tree(value)
    _ -> json.pretty(value)
  }
}

pub fn tree(value: Value) -> Result(String, String) {
  case value {
    Object(_) | Array(_) -> branches(gleam_data.children(value), "")
    _ -> json.pretty(value)
  }
}

fn branches(
  children: List(#(gleam_data.Segment, Value)),
  prefix: String,
) -> Result(String, String) {
  let count = list.length(children)
  use lines <- result.try(
    children
    |> list.index_map(fn(child, i) { #(child, i == count - 1) })
    |> list.try_map(fn(pair) {
      let #(child, last) = pair
      let connector = case last {
        True -> "└── "
        False -> "├── "
      }
      let next =
        prefix
        <> case last {
          True -> "    "
          False -> "│   "
        }
      let label = case child.0 {
        gleam_data.Key(key) -> title(key)
        gleam_data.Index(i) -> "Item " <> int.to_string(i + 1)
      }
      case gleam_data.children(child.1) {
        [] -> {
          use text <- result.try(cell(child.1))
          Ok(prefix <> connector <> label <> ": " <> text <> "\n")
        }
        descendants -> {
          use subtree <- result.try(branches(descendants, next))
          Ok(prefix <> connector <> label <> "\n" <> subtree)
        }
      }
    }),
  )
  Ok(string.concat(lines))
}

pub fn title(name: String) -> String {
  name
  |> string.replace("_", " ")
  |> string.replace("-", " ")
  |> string.split(" ")
  |> list.map(fn(word) {
    case string.pop_grapheme(word) {
      Ok(#(head, rest)) -> string.uppercase(head) <> rest
      Error(_) -> ""
    }
  })
  |> string.join(" ")
}

/// A plain fixed-width table. Every row must be an object of scalar values.
pub fn table(rows: List(Value)) -> Result(String, String) {
  use fields <- result.try(
    list.try_map(rows, fn(row) {
      case row {
        Object(fields) ->
          case
            dict.values(fields)
            |> list.any(fn(v) { !list.is_empty(gleam_data.children(v)) })
          {
            True -> Error("table rows cannot contain nested collections")
            False -> Ok(fields)
          }
        _ -> Error("table rows must be objects")
      }
    }),
  )
  let keys =
    fields
    |> list.flat_map(dict.keys)
    |> list.unique
    |> list.sort(string.compare)
  case keys {
    [] -> Ok("(empty)\n")
    _ -> {
      let headers = list.map(keys, title)
      use body <- result.try(
        list.try_map(fields, fn(row) {
          list.try_map(keys, fn(key) {
            case dict.get(row, key) {
              Ok(value) -> cell(value)
              Error(_) -> Ok("")
            }
          })
        }),
      )
      let widths =
        list.index_map(headers, fn(header, i) {
          list.fold(body, string.length(header), fn(width, row) {
            let text = list.drop(row, i) |> list.first |> result.unwrap("")
            int.max(width, string.length(text))
          })
        })
      let separator =
        list.map(widths, fn(w) { string.repeat("-", w) }) |> string.join("-+-")
      Ok(
        line(headers, widths)
        <> "\n"
        <> separator
        <> "\n"
        <> string.concat(list.map(body, fn(row) { line(row, widths) <> "\n" })),
      )
    }
  }
}

fn line(cells: List(String), widths: List(Int)) -> String {
  list.zip(cells, widths)
  |> list.map(fn(pair) {
    pair.0 <> string.repeat(" ", pair.1 - string.length(pair.0))
  })
  |> string.join(" | ")
  |> string.trim_end
}

fn cell(value: Value) -> Result(String, String) {
  let text = case value {
    Text(s) -> Ok(s)
    _ -> json.encode(value)
  }
  result.map(text, fn(s) {
    s
    |> string.replace("\n", "\\n")
    |> string.replace("\r", "\\r")
    |> string.replace("\t", "\\t")
  })
}
