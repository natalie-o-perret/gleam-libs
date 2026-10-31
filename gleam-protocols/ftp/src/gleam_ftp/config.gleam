import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_ftp
import gleam_ftp/filesystem
import gleam_ftp/server.{type Session}
import tom.{type Toml}

pub type User {
  User(name: String, password: String)
}

pub type Config {
  Config(
    root: String,
    port: Int,
    name: String,
    banner: String,
    welcome: String,
    passive_start: Int,
    passive_end: Int,
    users: List(User),
  )
}

fn optional(value: Result(a, tom.GetError), default: a) -> Result(a, String) {
  case value {
    Ok(v) -> Ok(v)
    Error(tom.NotFound(_)) -> Ok(default)
    Error(_) -> Error("wrong configuration value type")
  }
}

fn known(table: Dict(String, Toml), keys: List(String)) -> Result(Nil, String) {
  case list.all(dict.keys(table), fn(k) { list.contains(keys, k) }) {
    True -> Ok(Nil)
    False -> Error("unknown configuration key")
  }
}

pub fn parse(text: String) -> Result(Config, String) {
  use values <- result.try(
    tom.parse(text) |> result.map_error(fn(_) { "invalid TOML" }),
  )
  use _ <- result.try(known(values, ["root", "server", "users"]))
  use _ <- result.try(case dict.get(values, "server") {
    Ok(tom.Table(table)) ->
      known(table, [
        "name",
        "listen",
        "banner",
        "welcome_message",
        "passive_port_start",
        "passive_port_end",
      ])
    Error(_) -> Ok(Nil)
    _ -> Error("server must be a table")
  })
  use root <- result.try(optional(tom.get_string(values, ["root"]), "."))
  use address <- result.try(optional(
    tom.get_string(values, ["server", "listen"]),
    "127.0.0.1:2121",
  ))
  use port <- result.try(case string.split(address, ":") {
    ["127.0.0.1", p] | ["localhost", p] ->
      int.parse(p) |> result.map_error(fn(_) { "invalid listen port" })
    _ -> Error("plaintext daemon must listen on 127.0.0.1")
  })
  use name <- result.try(optional(
    tom.get_string(values, ["server", "name"]),
    "gleam-ftp",
  ))
  use banner <- result.try(optional(
    tom.get_string(values, ["server", "banner"]),
    "Welcome to " <> name,
  ))
  use welcome <- result.try(optional(
    tom.get_string(values, ["server", "welcome_message"]),
    "Logged in",
  ))
  use start <- result.try(optional(
    tom.get_int(values, ["server", "passive_port_start"]),
    0,
  ))
  use end <- result.try(optional(
    tom.get_int(values, ["server", "passive_port_end"]),
    0,
  ))
  use users <- result.try(case tom.get(values, ["users"]) {
    Ok(tom.ArrayOfTables(tables)) -> list.try_map(tables, parse_user)
    _ -> Error("configure at least one explicit user")
  })
  use _ <- result.try(gleam_ftp.format_reply(gleam_ftp.Reply(220, [banner])))
  use _ <- result.try(gleam_ftp.format_reply(gleam_ftp.Reply(230, [welcome])))
  let unique =
    users |> list.map(fn(u) { #(u.name, Nil) }) |> dict.from_list |> dict.size
  case
    port >= 0
    && port <= 65_535
    && root != ""
    && users != []
    && unique == list.length(users)
    && {
      #(start, end) == #(0, 0)
      || { start >= 1024 && end >= start && end <= 65_535 }
    }
  {
    True -> Ok(Config(root, port, name, banner, welcome, start, end, users))
    False -> Error("invalid port, passive range, root or duplicate users")
  }
}

fn parse_user(table: Dict(String, Toml)) -> Result(User, String) {
  use _ <- result.try(known(table, ["name", "password"]))
  use name <- result.try(
    tom.get_string(table, ["name"])
    |> result.map_error(fn(_) { "user name required" }),
  )
  use password <- result.try(
    tom.get_string(table, ["password"])
    |> result.map_error(fn(_) { "user password required" }),
  )
  use _ <- result.try(gleam_ftp.safe_line(name))
  use _ <- result.try(gleam_ftp.safe_line(password))
  case name != "" && password != "" {
    True -> Ok(User(name, password))
    False -> Error("empty credentials are disabled")
  }
}

pub fn session(config: Config) -> Result(Session, String) {
  use fs <- result.try(filesystem.os(config.root))
  server.new(fn(name, password) {
    list.fold(config.users, False, fn(matched, user) {
      let correct = secure_equal(user.password, password)
      matched || { user.name == name && correct }
    })
  })
  |> server.with_filesystem(fs)
  |> server.configure(
    config.banner,
    config.welcome,
    config.passive_start,
    config.passive_end,
  )
}

@external(erlang, "ftp_daemon_ffi", "equal")
fn secure_equal(a: String, b: String) -> Bool

@external(erlang, "ftp_daemon_ffi", "read_config")
pub fn read(path: String) -> Result(String, String)
