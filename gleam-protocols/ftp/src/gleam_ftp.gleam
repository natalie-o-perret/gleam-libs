import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result
import gleam/string

pub type Command {
  Command(name: String, argument: String)
}

pub type Reply {
  Reply(code: Int, lines: List(String))
}

pub fn parse(line: String) -> Result(Command, String) {
  let line = strip_end(line)
  use _ <- result.try(safe_line(line))
  let pair = case string.split_once(line, " ") {
    Ok(pair) -> pair
    Error(_) -> #(line, "")
  }
  let name = string.uppercase(pair.0)
  case
    name != ""
    && list.all(string.to_graphemes(name), fn(c) {
      string.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ", c)
    })
  {
    True -> Ok(Command(name, pair.1))
    False -> Error("invalid FTP command")
  }
}

pub fn format(command: Command) -> Result(String, String) {
  let line =
    command.name
    <> {
      case command.argument {
        "" -> ""
        arg -> " " <> arg
      }
    }
  use parsed <- result.try(parse(line))
  case parsed == Command(string.uppercase(command.name), command.argument) {
    True -> Ok(line <> "\r\n")
    False -> Error("ambiguous FTP command")
  }
}

pub fn reply_line(raw: String) -> Result(#(Int, Bool, String), String) {
  let line = strip_end(raw)
  use _ <- result.try(safe_line(line))
  let bytes = bit_array.from_string(line)
  case bytes {
    <<a, b, c, separator, text:bits>>
      if a >= 49 && a <= 53 && b >= 48 && b <= 57 && c >= 48 && c <= 57
    -> {
      use text <- result.try(
        bit_array.to_string(text)
        |> result.map_error(fn(_) { "invalid reply text" }),
      )
      case separator {
        32 -> Ok(#({ a - 48 } * 100 + { b - 48 } * 10 + c - 48, True, text))
        45 -> Ok(#({ a - 48 } * 100 + { b - 48 } * 10 + c - 48, False, text))
        _ -> Error("invalid reply separator")
      }
    }
    _ -> Error("invalid FTP reply")
  }
}

pub fn format_reply(reply: Reply) -> Result(String, String) {
  case reply.code >= 100 && reply.code <= 599 && reply.lines != [] {
    False -> Error("invalid reply")
    True -> {
      use lines <- result.try(
        list.try_map(reply.lines, fn(line) { safe_line("000 " <> line) }),
      )
      let _ = lines
      Ok(format_reply_lines(int.to_string(reply.code), reply.lines))
    }
  }
}

fn format_reply_lines(code: String, lines: List(String)) -> String {
  case lines {
    [] -> ""
    [last] -> code <> " " <> last <> "\r\n"
    [first, ..rest] ->
      code <> "-" <> first <> "\r\n" <> format_reply_lines(code, rest)
  }
}

pub fn strip_end(text: String) -> String {
  case string.ends_with(text, "\n") {
    True -> string.drop_end(text, 1)
    False -> text
  }
}

pub fn safe_line(text: String) -> Result(Nil, String) {
  case
    bit_array.byte_size(bit_array.from_string(text)) <= 510
    && !list.any(["\r", "\n", "\u{0}"], fn(c) { string.contains(text, c) })
  {
    True -> Ok(Nil)
    False -> Error("control byte or oversized FTP line")
  }
}

pub fn epsv_port(reply: Reply) -> Result(Int, String) {
  use text <- result.try(case reply.code {
    229 ->
      list.last(reply.lines) |> result.map_error(fn(_) { "empty EPSV reply" })
    _ -> Error("expected 229 reply")
  })
  use middle <- result.try(parentheses(text))
  case bit_array.from_string(middle) {
    <<delimiter, delimiter2, delimiter3, rest:bits>>
      if delimiter == delimiter2 && delimiter == delimiter3
    -> {
      use rest <- result.try(
        bit_array.to_string(rest)
        |> result.map_error(fn(_) { "invalid EPSV reply" }),
      )
      use delimiter <- result.try(
        bit_array.to_string(<<delimiter>>)
        |> result.map_error(fn(_) { "invalid delimiter" }),
      )
      case string.split(rest, delimiter) {
        [port, ""] -> port_number(port)
        _ -> Error("invalid EPSV tuple")
      }
    }
    _ -> Error("invalid EPSV tuple")
  }
}

pub fn pasv_address(reply: Reply) -> Result(#(String, Int), String) {
  use text <- result.try(case reply.code {
    227 ->
      list.last(reply.lines) |> result.map_error(fn(_) { "empty PASV reply" })
    _ -> Error("expected 227 reply")
  })
  use middle <- result.try(parentheses(text))
  use values <- result.try(
    list.try_map(string.split(middle, ","), fn(s) {
      use n <- result.try(
        int.parse(string.trim(s))
        |> result.map_error(fn(_) { "invalid PASV integer" }),
      )
      case n >= 0 && n <= 255 {
        True -> Ok(n)
        False -> Error("PASV integer out of range")
      }
    }),
  )
  case values {
    [a, b, c, d, p, q] if p * 256 + q > 0 ->
      Ok(#(
        list.map([a, b, c, d], int.to_string) |> string.join("."),
        p * 256 + q,
      ))
    _ -> Error("invalid PASV tuple")
  }
}

fn parentheses(text: String) -> Result(String, String) {
  use pair <- result.try(
    string.split_once(text, "(")
    |> result.map_error(fn(_) { "missing passive tuple" }),
  )
  use pair <- result.try(
    string.split_once(pair.1, ")")
    |> result.map_error(fn(_) { "missing passive tuple end" }),
  )
  Ok(pair.0)
}

fn port_number(text: String) -> Result(Int, String) {
  use port <- result.try(
    int.parse(text) |> result.map_error(fn(_) { "invalid port" }),
  )
  case port > 0 && port <= 65_535 {
    True -> Ok(port)
    False -> Error("port out of range")
  }
}

/// Resolve virtual paths. No host filesystem paths are accepted or returned.
pub fn resolve(cwd: String, path: String) -> Result(String, String) {
  case
    list.any(["\u{0}", "\\", "\r", "\n"], fn(c) { string.contains(path, c) })
  {
    True -> Error("invalid path")
    False -> {
      let full = case string.starts_with(path, "/") {
        True -> path
        False -> cwd <> "/" <> path
      }
      use parts <- result.try(normalise(string.split(full, "/"), []))
      Ok("/" <> string.join(list.reverse(parts), "/"))
    }
  }
}

fn normalise(
  parts: List(String),
  acc: List(String),
) -> Result(List(String), String) {
  case parts {
    [] -> Ok(acc)
    ["", ..rest] | [".", ..rest] -> normalise(rest, acc)
    ["..", ..rest] ->
      case acc {
        [] -> Error("path escapes root")
        [_, ..acc] -> normalise(rest, acc)
      }
    [part, ..rest] -> normalise(rest, [part, ..acc])
  }
}

/// Convert local LF and literal CR bytes to the FTP network ASCII representation.
@external(erlang, "ftp_transport_ffi", "encode_ascii")
pub fn encode_ascii(bytes: BitArray) -> BitArray

/// Decode CRLF and CR NUL without requiring the data to be UTF-8.
@external(erlang, "ftp_transport_ffi", "decode_ascii")
pub fn decode_ascii(bytes: BitArray) -> BitArray
