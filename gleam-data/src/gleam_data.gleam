import gleam/dict.{type Dict}
import gleam/list
import gleam/result
import gleam/string

/// Immutable decoded data. Number stores the original JSON-compatible token.
/// DateTime stores a TOML date, time or datetime literal without losing its kind.
pub type Value {
  Null
  Bool(Bool)
  Number(String)
  Text(String)
  DateTime(String)
  Array(List(Value))
  Object(Dict(String, Value))
}

pub type Segment {
  Key(String)
  Index(Int)
}

pub type Path =
  List(Segment)

pub fn object(entries: List(#(String, Value))) -> Value {
  Object(dict.from_list(entries))
}

pub fn entries(fields: Dict(String, Value)) -> List(#(String, Value)) {
  fields |> dict.to_list |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
}

/// Pre-order traversal. Errors stop traversal and are returned unchanged.
pub fn walk(
  value: Value,
  visit: fn(Path, Value) -> Result(Nil, e),
) -> Result(Nil, e) {
  walk_at(value, [], visit)
}

fn walk_at(
  value: Value,
  path: Path,
  visit: fn(Path, Value) -> Result(Nil, e),
) -> Result(Nil, e) {
  use _ <- result.try(visit(path, value))
  children(value)
  |> list.try_each(fn(child) {
    walk_at(child.1, list.append(path, [child.0]), visit)
  })
}

/// Post-order transformation. The original value is never mutated.
pub fn transform(
  value: Value,
  apply: fn(Path, Value) -> Result(Value, e),
) -> Result(Value, e) {
  transform_at(value, [], apply)
}

fn transform_at(
  value: Value,
  path: Path,
  apply: fn(Path, Value) -> Result(Value, e),
) -> Result(Value, e) {
  use transformed <- result.try(case value {
    Object(fields) -> {
      use pairs <- result.try(
        entries(fields)
        |> list.try_map(fn(pair) {
          use child <- result.try(transform_at(
            pair.1,
            list.append(path, [Key(pair.0)]),
            apply,
          ))
          Ok(#(pair.0, child))
        }),
      )
      Ok(object(pairs))
    }
    Array(items) -> {
      use items <- result.try(
        items
        |> list.index_map(fn(item, i) { #(i, item) })
        |> list.try_map(fn(pair) {
          transform_at(pair.1, list.append(path, [Index(pair.0)]), apply)
        }),
      )
      Ok(Array(items))
    }
    _ -> Ok(value)
  })
  apply(path, transformed)
}

pub fn children(value: Value) -> List(#(Segment, Value)) {
  case value {
    Object(fields) ->
      entries(fields) |> list.map(fn(pair) { #(Key(pair.0), pair.1) })
    Array(items) -> list.index_map(items, fn(item, i) { #(Index(i), item) })
    _ -> []
  }
}
