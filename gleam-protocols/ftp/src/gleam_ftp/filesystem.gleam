import gleam/result
import gleam_ftp

pub type Metadata {
  Metadata(name: String, directory: Bool, size: Int, modified: String)
}

/// Callbacks receive normalised absolute virtual paths, never host paths.
/// Implementations must provide their own confinement and mutation locking.
pub type Filesystem {
  Filesystem(
    read: fn(String) -> Result(BitArray, String),
    write: fn(String, BitArray) -> Result(Nil, String),
    stat: fn(String) -> Result(Metadata, String),
    list: fn(String) -> Result(List(Metadata), String),
    mkdir: fn(String) -> Result(Nil, String),
    remove: fn(String, Bool) -> Result(Nil, String),
    rename: fn(String, String) -> Result(Nil, String),
    append: fn(String, BitArray) -> Result(Nil, String),
  )
}

/// Root and its ancestors must not be writable by untrusted local processes.
/// Symlinks and multiply-linked regular files are rejected. Uploads are atomic.
pub fn os(root: String) -> Result(Filesystem, String) {
  use root <- result.try(open_root(root))
  Ok(
    Filesystem(
      fn(p) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        read(root, p)
      },
      fn(p, b) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        write(root, p, b)
      },
      fn(p) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        stat(root, p)
      },
      fn(p) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        list(root, p)
      },
      fn(p) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        mkdir(root, p)
      },
      fn(p, d) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        remove(root, p, d)
      },
      fn(a, b) {
        use a <- result.try(gleam_ftp.resolve("/", a))
        use b <- result.try(gleam_ftp.resolve("/", b))
        rename(root, a, b)
      },
      fn(p, b) {
        use p <- result.try(gleam_ftp.resolve("/", p))
        append(root, p, b)
      },
    ),
  )
}

@external(erlang, "ftp_filesystem_ffi", "root")
fn open_root(root: String) -> Result(String, String)

@external(erlang, "ftp_filesystem_ffi", "read")
fn read(root: String, path: String) -> Result(BitArray, String)

@external(erlang, "ftp_filesystem_ffi", "write")
fn write(root: String, path: String, data: BitArray) -> Result(Nil, String)

@external(erlang, "ftp_filesystem_ffi", "append")
fn append(root: String, path: String, data: BitArray) -> Result(Nil, String)

@external(erlang, "ftp_filesystem_ffi", "stat")
fn stat(root: String, path: String) -> Result(Metadata, String)

@external(erlang, "ftp_filesystem_ffi", "list")
fn list(root: String, path: String) -> Result(List(Metadata), String)

@external(erlang, "ftp_filesystem_ffi", "mkdir")
fn mkdir(root: String, path: String) -> Result(Nil, String)

@external(erlang, "ftp_filesystem_ffi", "remove")
fn remove(root: String, path: String, directory: Bool) -> Result(Nil, String)

@external(erlang, "ftp_filesystem_ffi", "rename")
fn rename(root: String, from: String, to: String) -> Result(Nil, String)
