import gleam/dict
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/duration
import gleam_data.{type Value, Array, Bool, DateTime, Null, Number, Object, Text}
import gleam_data/json
import tom

pub fn decode(input: String) -> Result(Value, String) {
  use table <- result.try(
    tom.parse(input) |> result.map_error(fn(_) { "invalid TOML" }),
  )
  Ok(convert(tom.Table(table)))
}

fn convert(value: tom.Toml) -> Value {
  case value {
    tom.Int(n) -> Number(int.to_string(n))
    tom.Float(n) -> Number(float.to_string(n))
    tom.Infinity(tom.Positive) -> Number("inf")
    tom.Infinity(tom.Negative) -> Number("-inf")
    tom.Nan(_) -> Number("nan")
    tom.Bool(b) -> Bool(b)
    tom.String(s) -> Text(s)
    tom.Date(date) -> DateTime(date_text(date))
    tom.Time(time) -> DateTime(time_text(time))
    tom.DateTime(date, time, offset) -> {
      let suffix = case offset {
        tom.Local -> ""
        tom.Offset(offset) -> {
          let seconds = duration.to_seconds_and_nanoseconds(offset).0
          let minutes = int.absolute_value(seconds) / 60
          case seconds {
            0 -> "Z"
            _ -> {
              case seconds < 0 {
                True -> "-"
                False -> "+"
              }
              <> padded(minutes / 60, 2)
              <> ":"
              <> padded(minutes % 60, 2)
            }
          }
        }
      }
      DateTime(date_text(date) <> "T" <> time_text(time) <> suffix)
    }
    tom.Array(items) -> Array(list.map(items, convert))
    tom.ArrayOfTables(items) ->
      Array(list.map(items, fn(table) { convert(tom.Table(table)) }))
    tom.Table(table) | tom.InlineTable(table) ->
      Object(dict.map_values(table, fn(_, value) { convert(value) }))
  }
}

fn padded(n: Int, width: Int) -> String {
  int.to_string(n) |> string.pad_start(width, "0")
}

fn date_text(date: calendar.Date) -> String {
  padded(date.year, 4)
  <> "-"
  <> padded(calendar.month_to_int(date.month), 2)
  <> "-"
  <> padded(date.day, 2)
}

fn time_text(time: calendar.TimeOfDay) -> String {
  padded(time.hours, 2)
  <> ":"
  <> padded(time.minutes, 2)
  <> ":"
  <> padded(time.seconds, 2)
  <> case time.nanoseconds {
    0 -> ""
    nanos -> "." <> padded(nanos, 9)
  }
}

pub fn valid(input: String) -> Bool {
  result.is_ok(decode(input))
}

/// Deterministic TOML using inline tables. The root must be an object.
pub fn encode(value: Value) -> Result(String, String) {
  case value {
    Object(fields) -> {
      use lines <- result.try(
        gleam_data.entries(fields)
        |> list.try_map(fn(pair) {
          use value <- result.try(literal(pair.1))
          Ok(json.quote(pair.0) <> " = " <> value)
        }),
      )
      let output = string.join(lines, "\n") <> "\n"
      case valid(output) {
        True -> Ok(output)
        False -> Error("value cannot be represented by the TOML backend")
      }
    }
    _ -> Error("TOML requires an object root")
  }
}

pub fn format(input: String) -> Result(String, String) {
  use value <- result.try(decode(input))
  encode(value)
}

fn literal(value: Value) -> Result(String, String) {
  case value {
    Null -> Error("TOML has no null value")
    Text(s) -> Ok(json.quote(s))
    Bool(_) -> json.encode(value)
    Number(n) ->
      case
        json.valid_number(n)
        || list.contains(["inf", "+inf", "-inf", "nan", "+nan", "-nan"], n)
      {
        True -> Ok(n)
        False -> Error("invalid TOML number")
      }
    DateTime(s) -> {
      // Validate the token as a datetime, not an arbitrary TOML fragment.
      case decode("value = " <> s) {
        Ok(Object(fields)) ->
          case gleam_data.entries(fields) {
            [#("value", DateTime(_))] -> Ok(s)
            _ -> Error("invalid TOML datetime")
          }
        _ -> Error("invalid TOML datetime")
      }
    }
    Array(items) -> {
      use items <- result.try(list.try_map(items, literal))
      Ok("[" <> string.join(items, ", ") <> "]")
    }
    Object(fields) -> {
      use fields <- result.try(
        gleam_data.entries(fields)
        |> list.try_map(fn(pair) {
          use value <- result.try(literal(pair.1))
          Ok(json.quote(pair.0) <> " = " <> value)
        }),
      )
      Ok("{" <> string.join(fields, ", ") <> "}")
    }
  }
}
