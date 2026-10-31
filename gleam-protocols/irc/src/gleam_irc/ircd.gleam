import gleam/int
import gleam/io
import gleam/result
import gleam_irc/config
import gleam_irc/daemon

/// Run with IRC_CONFIG pointing to a TOML configuration file.
pub fn main() -> Nil {
  let started = {
    use path <- result.try(config.environment("IRC_CONFIG"))
    use config <- result.try(config.load(path))
    daemon.start(config.state, config.port)
  }
  case started {
    Ok(#(listener, port)) -> {
      io.println(
        "IRC loopback listener started on 127.0.0.1:" <> int.to_string(port),
      )
      daemon.wait(listener)
    }
    Error(reason) -> fail(reason)
  }
}

@external(erlang, "irc_config_ffi", "fail")
fn fail(message: String) -> Nil
