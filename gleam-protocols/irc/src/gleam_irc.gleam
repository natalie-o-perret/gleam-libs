import gleam/bit_array
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub type Prefix {
  Prefix(nick: String, user: String, host: String)
}

pub type Message {
  Message(
    tags: List(#(String, String)),
    prefix: Option(Prefix),
    command: String,
    params: List(String),
  )
}

pub fn message(command: String, params: List(String)) -> Message {
  Message([], None, command, params)
}

fn strip_line_end(text: String) -> String {
  case string.ends_with(text, "\r\n") {
    True -> string.drop_end(text, 1)
    False ->
      case string.ends_with(text, "\n") {
        True -> string.drop_end(text, 1)
        False -> text
      }
  }
}

fn trim_spaces(text: String) -> String {
  case text {
    " " <> rest -> trim_spaces(rest)
    _ -> text
  }
}

pub fn parse(raw: String) -> Result(Message, String) {
  let raw = strip_line_end(raw)
  use _ <- result.try(case raw == "" || forbidden(raw) {
    True -> Error("empty message or forbidden control byte")
    False -> Ok(Nil)
  })
  use tagged <- result.try(case raw {
    "@" <> rest -> {
      use pair <- result.try(split_required(rest))
      use tags <- result.try(list.try_map(string.split(pair.0, ";"), parse_tag))
      case bit_array.byte_size(bit_array.from_string(pair.0)) <= 4094 {
        True -> Ok(#(tags, pair.1))
        False -> Error("tags exceed 4094 bytes")
      }
    }
    _ -> Ok(#([], raw))
  })
  use _ <- result.try(
    case bit_array.byte_size(bit_array.from_string(tagged.1)) <= 510 {
      True -> Ok(Nil)
      False -> Error("IRC message exceeds 510 bytes")
    },
  )
  use sourced <- result.try(case tagged.1 {
    ":" <> rest -> {
      use pair <- result.try(split_required(rest))
      Ok(#(Some(parse_prefix(pair.0)), pair.1))
    }
    _ -> Ok(#(None, tagged.1))
  })
  let pair = token(sourced.1)
  use _ <- result.try(valid_command(pair.0))
  let params = parameters(pair.1)
  case list.length(params) <= 15 {
    True -> Ok(Message(tagged.0, sourced.0, string.uppercase(pair.0), params))
    False -> Error("more than 15 IRC parameters")
  }
}

fn split_required(text: String) -> Result(#(String, String), String) {
  case string.split_once(text, " ") {
    Ok(#("", _)) -> Error("empty token")
    Ok(#(a, b)) -> Ok(#(a, trim_spaces(b)))
    Error(_) -> Error("missing separator")
  }
}

fn token(text: String) -> #(String, String) {
  case string.split_once(text, " ") {
    Ok(#(a, b)) -> #(a, trim_spaces(b))
    Error(_) -> #(text, "")
  }
}

fn parameters(text: String) -> List(String) {
  case text {
    "" -> []
    ":" <> rest -> [rest]
    _ -> {
      let pair = token(text)
      [pair.0, ..parameters(pair.1)]
    }
  }
}

fn forbidden(text: String) -> Bool {
  string.contains(text, "\r")
  || string.contains(text, "\n")
  || string.contains(text, "\u{0}")
}

fn valid_command(command: String) -> Result(Nil, String) {
  let chars = string.to_graphemes(command)
  let letters =
    list.all(chars, fn(c) {
      string.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz", c)
    })
  let numeric =
    list.length(chars) == 3
    && list.all(chars, fn(c) { string.contains("0123456789", c) })
  case command != "" && { letters || numeric } {
    True -> Ok(Nil)
    False -> Error("invalid IRC command")
  }
}

fn parse_prefix(text: String) -> Prefix {
  let host = case string.split_once(text, "@") {
    Ok(pair) -> pair
    Error(_) -> #(text, "")
  }
  let user = case string.split_once(host.0, "!") {
    Ok(pair) -> pair
    Error(_) -> #(host.0, "")
  }
  Prefix(user.0, user.1, host.1)
}

fn prefix_string(prefix: Prefix) -> String {
  prefix.nick
  <> {
    case prefix.user {
      "" -> ""
      user -> "!" <> user
    }
  }
  <> {
    case prefix.host {
      "" -> ""
      host -> "@" <> host
    }
  }
}

fn parse_tag(text: String) -> Result(#(String, String), String) {
  let pair = case string.split_once(text, "=") {
    Ok(pair) -> pair
    Error(_) -> #(text, "")
  }
  case pair.0 == "" {
    True -> Error("empty tag key")
    False -> Ok(#(pair.0, unescape(string.to_graphemes(pair.1))))
  }
}

fn unescape(chars: List(String)) -> String {
  case chars {
    [] -> ""
    ["\\"] -> ""
    ["\\", next, ..rest] ->
      {
        case next {
          ":" -> ";"
          "s" -> " "
          "r" -> "\r"
          "n" -> "\n"
          other -> other
        }
      }
      <> unescape(rest)
    [char, ..rest] -> char <> unescape(rest)
  }
}

fn escape(text: String) -> String {
  text
  |> string.to_graphemes
  |> list.map(fn(char) {
    case char {
      ";" -> "\\:"
      " " -> "\\s"
      "\\" -> "\\\\"
      "\r" -> "\\r"
      "\n" -> "\\n"
      other -> other
    }
  })
  |> string.concat
}

pub fn format(message: Message) -> Result(String, String) {
  use _ <- result.try(valid_command(message.command))
  let tags = case message.tags {
    [] -> ""
    tags ->
      "@"
      <> {
        tags
        |> list.map(fn(pair) { pair.0 <> "=" <> escape(pair.1) })
        |> string.join(";")
      }
      <> " "
  }
  let source = case message.prefix {
    None -> ""
    Some(prefix) -> ":" <> prefix_string(prefix) <> " "
  }
  let params = format_params(message.params)
  let raw = tags <> source <> message.command <> params
  use parsed <- result.try(parse(raw))
  case
    parsed == Message(..message, command: string.uppercase(message.command))
  {
    True -> Ok(raw <> "\r\n")
    False -> Error("message contains ambiguous or invalid tokens")
  }
}

fn format_params(params: List(String)) -> String {
  case params {
    [] -> ""
    [last] ->
      " "
      <> {
        case
          last == ""
          || string.contains(last, " ")
          || string.starts_with(last, ":")
        {
          True -> ":"
          False -> ""
        }
      }
      <> last
    [first, ..rest] -> " " <> first <> format_params(rest)
  }
}

pub fn casefold(text: String) -> String {
  text
  |> string.lowercase
  |> string.replace("[", "{")
  |> string.replace("]", "}")
  |> string.replace("\\", "|")
  |> string.replace("^", "~")
}

pub fn ctcp(command: String, argument: String) -> Result(String, String) {
  case
    forbidden(command <> argument)
    || string.contains(command <> argument, "\u{1}")
    || string.contains(command, " ")
    || command == ""
  {
    True -> Error("invalid CTCP body")
    False ->
      Ok(
        "\u{1}"
        <> command
        <> {
          case argument {
            "" -> ""
            other -> " " <> other
          }
        }
        <> "\u{1}",
      )
  }
}

pub fn parse_ctcp(text: String) -> Result(#(String, String), String) {
  case
    string.starts_with(text, "\u{1}")
    && string.ends_with(text, "\u{1}")
    && string.length(text) > 2
  {
    True -> Ok(token(text |> string.drop_start(1) |> string.drop_end(1)))
    False -> Error("not CTCP")
  }
}
