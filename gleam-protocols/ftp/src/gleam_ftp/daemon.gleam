import gleam/result
import gleam_ftp/server.{type Session}
import gleam_ftp/transport.{type Socket}

pub type Daemon

/// Runs up to 64 independent sessions. Disk-backed sessions share durable files.
/// Listening is deliberately loopback-only because the server has no TLS.
pub fn start(session: Session, port: Int) -> Result(Daemon, String) {
  start_worker(port, fn(socket) {
    server.serve(socket, session) |> result.map(fn(_) { Nil })
  })
}

@external(erlang, "ftp_daemon_ffi", "start")
fn start_worker(
  port: Int,
  serve: fn(Socket) -> Result(Nil, String),
) -> Result(Daemon, String)

@external(erlang, "ftp_daemon_ffi", "stop")
pub fn stop(daemon: Daemon) -> Nil

@external(erlang, "ftp_daemon_ffi", "port")
pub fn port(daemon: Daemon) -> Int

@external(erlang, "ftp_daemon_ffi", "wait")
pub fn wait(daemon: Daemon) -> Nil
