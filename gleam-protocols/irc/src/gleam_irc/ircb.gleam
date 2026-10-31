import gleam/int
import gleam/io
import gleam/result
import gleam_irc/auth
import gleam_irc/bouncer
import gleam_irc/config
import gleam_irc/transport

/// Single-session authenticated loopback relay, with verified TLS upstream.
pub fn main() -> Nil {
  let startup = {
    use password <- result.try(config.environment("IRC_PASSWORD"))
    use credential <- result.try(auth.credential(password))
    use host <- result.try(config.environment("IRC_UPSTREAM_HOST"))
    use upstream_port <- result.try(port("IRC_UPSTREAM_PORT"))
    use listen_port <- result.try(port("IRC_LISTEN_PORT"))
    use listener <- result.try(transport.listen_loopback(listen_port))
    io.println("IRC loopback relay started")
    accept(listener.0, credential, host, upstream_port)
  }
  case startup {
    Ok(_) -> Nil
    Error(reason) -> fail(reason)
  }
}

fn port(variable: String) -> Result(Int, String) {
  use text <- result.try(config.environment(variable))
  use port <- result.try(
    int.parse(text) |> result.map_error(fn(_) { "port must be an integer" }),
  )
  case port > 0 && port <= 65_535 {
    True -> Ok(port)
    False -> Error("invalid port")
  }
}

fn accept(
  listener: transport.Listener,
  credential: auth.Credential,
  host: String,
  port: Int,
) -> Result(Nil, String) {
  case transport.accept(listener) {
    Ok(socket) -> {
      let _ = bouncer.connect_and_serve(socket, credential, host, port, True)
      accept(listener, credential, host, port)
    }
    Error("timeout") -> accept(listener, credential, host, port)
    Error(reason) -> Error(reason)
  }
}

@external(erlang, "irc_config_ffi", "fail")
fn fail(message: String) -> Nil
