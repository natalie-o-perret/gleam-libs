import gleam/bit_array
import gleam/dict
import gleam/list
import gleam/result
import gleam/string
import gleam_irc/auth
import gleam_irc/server.{type Server}
import tom

pub type Config {
  Config(state: Server, port: Int)
}

/// Secrets are named environment variables, never TOML literals.
pub fn parse(text: String) -> Result(Config, String) {
  use _ <- result.try(
    case bit_array.byte_size(bit_array.from_string(text)) <= 65_536 {
      True -> Ok(Nil)
      False -> Error("config exceeds 64 KiB")
    },
  )
  use doc <- result.try(
    tom.parse(text) |> result.map_error(fn(_) { "invalid TOML config" }),
  )
  use _ <- result.try(
    case
      dict.keys(doc)
      |> list.all(fn(key) {
        list.contains(
          ["name", "port", "password_env", "accounts", "operators"],
          key,
        )
      })
    {
      True -> Ok(Nil)
      False -> Error("unknown config key")
    },
  )
  use name <- result.try(
    tom.get_string(doc, ["name"])
    |> result.map_error(fn(_) { "name must be a hostname" }),
  )
  use _ <- result.try(case valid_name(name) {
    True -> Ok(Nil)
    False -> Error("invalid server name")
  })
  use port <- result.try(
    tom.get_int(doc, ["port"])
    |> result.map_error(fn(_) { "port must be an integer" }),
  )
  use _ <- result.try(case port >= 0 && port <= 65_535 {
    True -> Ok(Nil)
    False -> Error("invalid port")
  })
  use variable <- result.try(
    tom.get_string(doc, ["password_env"])
    |> result.map_error(fn(_) { "password_env is required" }),
  )
  use password <- result.try(environment(variable))
  use credential <- result.try(auth.credential(password))
  let state = server.private(name, credential)
  use state <- result.try(credentials(
    doc,
    "accounts",
    state,
    server.add_account,
  ))
  use state <- result.try(credentials(
    doc,
    "operators",
    state,
    server.add_operator,
  ))
  Ok(Config(state, port))
}

fn credentials(
  doc: dict.Dict(String, tom.Toml),
  section: String,
  state: Server,
  add: fn(Server, String, auth.Credential) -> Server,
) -> Result(Server, String) {
  use accounts <- result.try(case tom.get_table(doc, [section]) {
    Ok(accounts) -> Ok(accounts)
    Error(tom.NotFound(_)) -> Ok(dict.new())
    Error(_) -> Error("credentials must be a table")
  })
  use _ <- result.try(case dict.size(accounts) <= 100 {
    True -> Ok(Nil)
    False -> Error("too many accounts")
  })
  list.try_fold(dict.to_list(accounts), state, fn(state, pair) {
    use variable <- result.try(
      tom.as_string(pair.1)
      |> result.map_error(fn(_) { "account must name an environment variable" }),
    )
    use _ <- result.try(case valid_name(pair.0) {
      True -> Ok(Nil)
      False -> Error("invalid account name")
    })
    use password <- result.try(environment(variable))
    use credential <- result.try(auth.credential(password))
    Ok(add(state, pair.0, credential))
  })
}

fn valid_name(name: String) -> Bool {
  name != ""
  && string.length(name) <= 64
  && list.all(string.to_graphemes(name), fn(c) {
    string.contains(
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_",
      c,
    )
  })
}

pub fn load(path: String) -> Result(Config, String) {
  use text <- result.try(read_file(path))
  parse(text)
}

@external(erlang, "irc_config_ffi", "environment")
pub fn environment(name: String) -> Result(String, String)

@external(erlang, "irc_config_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)
