import gleam_sftp.{type Channel}

pub type Listener

pub type Connection

pub type ServerConfig {
  ServerConfig(
    bind: String,
    port: Int,
    root: String,
    host_key_directory: String,
    authorised_key_directory: String,
    user: String,
    timeout_ms: Int,
  )
}

pub type ClientConfig {
  ClientConfig(
    host: String,
    port: Int,
    user: String,
    key_directory: String,
    timeout_ms: Int,
  )
}

/// OTP SSH public-key authentication only. No shell, exec or forwarding.
/// Key directories must be explicitly provisioned and trusted by the operator.
@external(erlang, "sftp_ssh", "listen")
pub fn listen(config: ServerConfig) -> Result(Listener, String)

/// Stops this daemon, including established sessions.
@external(erlang, "sftp_ssh", "stop")
pub fn stop(listener: Listener) -> Result(Nil, String)

/// Requires a pre-provisioned known_hosts and private key in key_directory.
/// Unknown or changed host keys are never accepted interactively or saved.
@external(erlang, "sftp_ssh", "connect")
pub fn connect(config: ClientConfig) -> Result(Connection, String)

@external(erlang, "sftp_ssh", "channel")
pub fn channel(connection: Connection) -> Channel

@external(erlang, "sftp_ssh", "close")
pub fn close(connection: Connection) -> Result(Nil, String)
