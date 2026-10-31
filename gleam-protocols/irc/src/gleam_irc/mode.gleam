import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub type Change {
  Change(add: Bool, mode: String, argument: Option(String))
}

pub type Kind {
  Flag
  ArgumentAlways
  ArgumentWhenSet
  ListMode
  Unknown
}

pub opaque type Set {
  Set(
    flags: List(String),
    arguments: Dict(String, String),
    lists: Dict(String, List(String)),
  )
}

pub fn new() -> Set {
  Set([], dict.new(), dict.new())
}

pub fn parse(modes: String, arguments: List(String)) -> List(Change) {
  parse_chars(string.to_graphemes(modes), arguments, True)
}

fn parse_chars(
  chars: List(String),
  args: List(String),
  add: Bool,
) -> List(Change) {
  case chars {
    [] -> []
    ["+", ..rest] -> parse_chars(rest, args, True)
    ["-", ..rest] -> parse_chars(rest, args, False)
    [mode, ..rest] -> {
      let needs_arg =
        string.contains("oOhvbeIqak", mode) || { mode == "l" && add }
      case needs_arg, args {
        True, [arg, ..args] -> [
          Change(add, mode, Some(arg)),
          ..parse_chars(rest, args, add)
        ]
        _, _ -> [Change(add, mode, None), ..parse_chars(rest, args, add)]
      }
    }
  }
}

pub fn format(changes: List(Change)) -> #(String, List(String)) {
  format_changes(changes, None, "", [])
}

fn format_changes(
  changes: List(Change),
  direction: Option(Bool),
  modes: String,
  args: List(String),
) -> #(String, List(String)) {
  case changes {
    [] -> #(modes, list.reverse(args))
    [change, ..rest] -> {
      let sign = case direction == Some(change.add) {
        True -> ""
        False ->
          case change.add {
            True -> "+"
            False -> "-"
          }
      }
      let args = case change.argument {
        None -> args
        Some(arg) -> [arg, ..args]
      }
      format_changes(rest, Some(change.add), modes <> sign <> change.mode, args)
    }
  }
}

pub fn has(set: Set, mode: String) -> Bool {
  list.contains(set.flags, mode)
}

pub fn argument(set: Set, mode: String) -> Result(String, Nil) {
  dict.get(set.arguments, mode)
}

pub fn entries(set: Set, mode: String) -> List(String) {
  dict.get(set.lists, mode) |> result.unwrap([])
}

pub fn apply(
  set: Set,
  changes: List(Change),
  classify: fn(String) -> Kind,
  validate: fn(Change) -> Result(String, String),
) -> #(Set, List(Change)) {
  list.fold(changes, #(set, []), fn(acc, change) {
    let #(set, applied) =
      apply_one(acc.0, change, classify(change.mode), validate)
    #(set, list.append(acc.1, applied))
  })
}

fn apply_one(
  set: Set,
  change: Change,
  kind: Kind,
  validate: fn(Change) -> Result(String, String),
) -> #(Set, List(Change)) {
  let existing = entries(set, change.mode)
  case kind, change.add {
    Unknown, _ -> #(set, [])
    Flag, True ->
      case has(set, change.mode) {
        True -> #(set, [])
        False -> #(Set(..set, flags: [change.mode, ..set.flags]), [change])
      }
    Flag, False ->
      case has(set, change.mode) {
        False -> #(set, [])
        True -> #(
          Set(..set, flags: list.filter(set.flags, fn(m) { m != change.mode })),
          [change],
        )
      }
    ArgumentAlways, False | ArgumentWhenSet, False ->
      case dict.has_key(set.arguments, change.mode) {
        False -> #(set, [])
        True -> #(
          Set(..set, arguments: dict.delete(set.arguments, change.mode)),
          [change],
        )
      }
    ListMode, False ->
      case change.argument {
        Some(arg) ->
          case list.contains(existing, arg) {
            True -> #(
              Set(
                ..set,
                lists: dict.insert(
                  set.lists,
                  change.mode,
                  list.filter(existing, fn(value) { value != arg }),
                ),
              ),
              [change],
            )
            False -> #(set, [])
          }
        None -> #(set, [])
      }
    _, True ->
      case validate(change) {
        Error(_) -> #(set, [])
        Ok(arg) ->
          case kind {
            ListMode ->
              case list.contains(existing, arg) {
                True -> #(set, [])
                False -> #(
                  Set(
                    ..set,
                    lists: dict.insert(
                      set.lists,
                      change.mode,
                      list.append(existing, [arg]),
                    ),
                  ),
                  [Change(..change, argument: Some(arg))],
                )
              }
            _ -> #(
              Set(
                ..set,
                arguments: dict.insert(set.arguments, change.mode, arg),
              ),
              [Change(..change, argument: Some(arg))],
            )
          }
      }
  }
}
