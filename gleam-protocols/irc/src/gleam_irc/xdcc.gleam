import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam/string

pub type Pack {
  Pack(number: Int, gets: Int, size: Int, filename: String)
}

pub fn parse_notice(text: String) -> Result(Pack, String) {
  case string.split_once(string.trim(text), "[") {
    Ok(#(prefix, rest)) -> {
      let parts =
        string.split(string.trim(prefix), " ") |> list.filter(fn(s) { s != "" })
      case parts, string.split_once(rest, "]") {
        ["#" <> number, gets], Ok(#(size, filename)) -> {
          use number <- result.try(parse_int(number))
          use gets <- result.try(parse_int(string.drop_end(gets, 1)))
          use size <- result.try(parse_size(string.trim(size)))
          case
            number > 0
            && gets >= 0
            && string.ends_with(list.last(parts) |> result.unwrap(""), "x")
            && string.trim(filename) != ""
          {
            True -> Ok(Pack(number, gets, size, string.trim(filename)))
            False -> Error("invalid pack notice")
          }
        }
        _, _ -> Error("unrecognised pack notice")
      }
    }
    _ -> Error("unrecognised pack notice")
  }
}

fn parse_int(text: String) -> Result(Int, String) {
  int.parse(text) |> result.map_error(fn(_) { "invalid pack number" })
}

fn parse_size(text: String) -> Result(Int, String) {
  let upper = string.uppercase(text)
  let multiplier = case string.slice(upper, string.length(upper) - 1, 1) {
    "K" -> 1024
    "M" -> 1_048_576
    "G" -> 1_073_741_824
    _ -> 1
  }
  let raw = case multiplier {
    1 -> upper
    _ -> string.drop_end(upper, 1)
  }
  let raw = case string.contains(raw, ".") {
    True -> raw
    False -> raw <> ".0"
  }
  use value <- result.try(
    float.parse(raw) |> result.map_error(fn(_) { "invalid pack size" }),
  )
  case value >=. 0.0 && value <=. 8_000_000_000.0 {
    True -> Ok(float.truncate(value *. int.to_float(multiplier)))
    False -> Error("pack size out of range")
  }
}

pub fn request(number: Int) -> Result(String, String) {
  case number > 0 {
    True -> Ok("XDCC SEND #" <> int.to_string(number))
    False -> Error("invalid pack number")
  }
}
