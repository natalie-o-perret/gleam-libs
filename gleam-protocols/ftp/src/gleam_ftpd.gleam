import gleam/int
import gleam/io
import gleam/result
import gleam_ftp/config
import gleam_ftp/daemon

pub fn main() {
  let started = {
    use path <- result.try(case arguments() {
      [path] -> Ok(path)
      _ -> Error("usage: gleam run -m gleam_ftpd -- CONFIG.toml")
    })
    use text <- result.try(config.read(path))
    use configuration <- result.try(config.parse(text))
    use session <- result.try(config.session(configuration))
    daemon.start(session, configuration.port)
  }
  case started {
    Ok(server) -> {
      io.println(
        "FTP listening on 127.0.0.1:" <> int.to_string(daemon.port(server)),
      )
      daemon.wait(server)
    }
    Error(message) -> fail(message)
  }
}

@external(erlang, "ftp_daemon_ffi", "arguments")
fn arguments() -> List(String)

@external(erlang, "ftp_daemon_ffi", "fail")
fn fail(message: String) -> Nil
