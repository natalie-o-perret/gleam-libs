import gleam_irc/server.{type Server}

pub type Daemon

/// Concurrent loopback listener. Public embedding state is rejected.
pub fn start(state: Server, port: Int) -> Result(#(Daemon, Int), String) {
  case server.is_private(state) {
    False -> Error("daemon requires a password")
    True -> start_listener(state, port)
  }
}

@external(erlang, "irc_daemon_ffi", "start")
fn start_listener(state: Server, port: Int) -> Result(#(Daemon, Int), String)

@external(erlang, "irc_daemon_ffi", "stop")
pub fn stop(daemon: Daemon) -> Nil

@external(erlang, "irc_daemon_ffi", "wait")
pub fn wait(daemon: Daemon) -> Nil
