import gleam/int
import gleam/result
import gleam_irc
import gleam_irc/client
import gleam_irc/config
import gleam_irc/transport.{type Socket}

/// A raw-line interactive IRC client. TLS is enabled unless explicitly disabled.
pub fn main() -> Nil {
  let output = {
    use host <- result.try(config.environment("IRC_HOST"))
    use port_text <- result.try(config.environment("IRC_PORT"))
    use port <- result.try(
      int.parse(port_text) |> result.map_error(fn(_) { "invalid IRC_PORT" }),
    )
    use nick <- result.try(config.environment("IRC_NICK"))
    use tls <- result.try(case config.environment("IRC_TLS") {
      Ok("false") -> Ok(False)
      Ok("true") | Error(_) -> Ok(True)
      _ -> Error("IRC_TLS must be true or false")
    })
    use socket <- result.try(transport.connect(host, port, tls))
    let output = {
      use _ <- result.try(case config.environment("IRC_PASSWORD") {
        Ok(password) ->
          client.send(socket, gleam_irc.message("PASS", [password]))
        Error(_) -> Ok(Nil)
      })
      use _ <- result.try(client.register(socket, nick, nick, nick))
      interactive(socket)
    }
    transport.close(socket)
    output
  }
  case output {
    Ok(_) -> Nil
    Error(reason) -> fail(reason)
  }
}

@external(erlang, "irc_interactive_ffi", "interactive")
fn interactive(socket: Socket) -> Result(Nil, String)

@external(erlang, "irc_config_ffi", "fail")
fn fail(message: String) -> Nil
