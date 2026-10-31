import gleam/result
import gleam_sftp/backend.{type Backend, Backend}
import gleam_sftp/request.{type Request}
import gleam_sftp/response.{type Response}

pub type Filesystem

/// Root must be an existing absolute directory with no symlink ancestors.
/// The root and its ancestors must not be writable by untrusted local actors.
/// Use one state per session and do not reuse old states after dispatch.
@external(erlang, "sftp_osfs", "new")
pub fn new(root: String) -> Result(Filesystem, String)

@external(erlang, "sftp_osfs", "handle")
pub fn handle(fs: Filesystem, request: Request) -> #(Filesystem, Response)

@external(erlang, "sftp_osfs", "close_all")
pub fn close_all(fs: Filesystem) -> Nil

pub fn backend(root: String) -> Result(Backend(Filesystem), String) {
  use fs <- result.try(new(root))
  Ok(Backend(fs, handle, close_all))
}
