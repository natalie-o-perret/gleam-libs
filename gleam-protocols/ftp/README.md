# gleam_ftp

FTP codec, client, filesystem server and concurrent local daemon for Erlang/OTP.
Ported from the upstream Go `ftp` module. Version 0.1.0, MIT licensed.

## Source coverage

| Go source | Gleam module | Coverage |
| --- | --- | --- |
| `ftp/ftp.go`, `commands.go`, `reply.go`, `parse.go` | `gleam_ftp` | Commands, single/multiline replies, EPSV/PASV parsing, bounded control lines, virtual path resolution. Numeric constant catalogue is not copied |
| `client/client.go`, `session.go`, `data.go` | `gleam_ftp/client` | Login, generic commands, PWD/CWD/CDUP, directory/file operations, rename, SIZE/MDTM, REST, TYPE, LIST/NLST/MLSD, bounded RETR/STOR/APPE, EPSV with PASV fallback, PORT/EPRT active transfers |
| `client/ftps` | `client`, `transport` | Explicit AUTH TLS and implicit FTPS, system or custom DER CA roots, chain and hostname verification, PBSZ 0, PROT P, verified encrypted data channels. No insecure verification switch or downgrade |
| `server/server.go`, `session.go`, `auth` | `server`, `daemon` | Authentication callbacks, USER/PASS reset, QUIT/NOOP/SYST/FEAT/HELP, PWD/CWD/CDUP, TYPE I/A, EPSV/PASV, PORT/EPRT, RETR/STOR/APPE, LIST/NLST/MLSD, MKD/RMD/DELE, RNFR/RNTO, REST/SIZE/MDTM, configured banners and passive ranges |
| `server/fs` | `filesystem`, `server` | Callback filesystem interface, durable OS backend, original bounded session-local memory backend. OS metadata supplies UTC MDTM/MLSD facts. Symlinks, hardlinks and special files are rejected |
| `config`, `cmd/ftpd` | `config`, `gleam_ftpd` | TOML root, named users, greeting/welcome text, listen port and passive range. Concurrent loopback-only daemon with a 64-session limit and no anonymous default |

## Client

`client.connect(host, port, True)` selects explicit FTPS with system CA roots.
Use `client.connect_with_options(host, port, client.ImplicitTls, roots)` for
implicit FTPS or custom roots. Roots are DER certificate bytes, not PEM strings.
An empty root list selects the system trust store.

`client.connect(host, port, False)` is an explicit trusted-local plaintext choice.
It rejects non-loopback peers, including hostnames resolving to a remote address.
Never send valuable credentials to a local service you do not trust.
Generic credential commands have the same plaintext restriction.

Call `login`, then `representation(connection, False)` for binary transfers
against third-party servers, which may default to ASCII. Use `retrieve`, `upload`,
`list`, `names`, `mlsd`, or the generic bounded `download`. Listing helpers return
raw listing bytes, not parsed entries. `with_data_mode` selects `Passive`,
`ActivePort` or `ActiveEprt`. Passive connections always use the actual control
peer address, never the address in PASV or a fresh hostname lookup.

Close every client, including after failed requests. A failed transfer closes
the client rather than leaving unread completion replies on a reusable channel.
Clients are single-session values, not safe for concurrent command calls.

`representation(connection, True)` issues TYPE A. Transfers still expose wire
bytes. Use `gleam_ftp.encode_ascii` before upload and `decode_ascii` after download
when local LF text is wanted. These helpers preserve arbitrary non-text bytes
and handle CRLF and CR NUL. Upload, filesystem-write and socket-send boundaries
reject fractional-byte bit arrays with a Result error.

## Local daemon

Create an existing dedicated data directory and copy `ftpd.example.toml`.
Set its top-level `root` to that directory and replace the example credentials.
Protect the configuration file with mode 0600 because it contains passwords.

```sh
gleam run -m gleam_ftpd -- ftpd.toml
```

The default address is `127.0.0.1:2121`. Port 0 selects an available port and
prints it. Remote/wildcard listen addresses, unknown keys, invalid types, empty
credentials, duplicate users and invalid passive ranges are rejected. There is
no default anonymous account. All configured users share the configured root.
Password comparison uses fixed-size cryptographic hashes and constant-time
comparison. Credentials are not logged.

For embedding, construct `server.new(authenticate)`, attach a filesystem with
`server.with_filesystem(session, fs)`, and call `daemon.start(session, port)`.
`daemon.port` returns the actual port and `daemon.stop` stops the listener and
connected sessions. The worker limit is 64. An idle connection cannot block other
sessions. `server.serve` also accepts a caller-owned line-mode socket, but rejects
non-loopback peers because the server does not implement TLS.

`filesystem.os(root)` requires an existing directory. The `Filesystem` record
exposes read, write, append, stat, list, mkdir, remove and rename callbacks over
normalised absolute virtual paths. Custom backends must enforce their own
confinement, limits and locking. Without a filesystem, `server.new` retains the
original isolated memory backend. Keep the session returned by `serve` to keep
its changes. Memory state is not shared between daemon sessions.

## Filesystem safety

The server rejects traversal above virtual root, NUL, backslash and CR/LF paths.
The OS backend checks every host path component with OTP `read_link_info` before
each operation. It rejects symlinks, multiply-linked files and special files,
including links in root ancestors. Directory listings omit unsafe entries.
Removal never recurses. Root removal and rename-over-existing-target are refused.

**Root ownership is a security requirement.** OTP has no descriptor-relative
`openat`/`openat2` equivalent. The root, its contents and ancestors must not be
replaceable by untrusted local processes during operation. This is not an OS
sandbox against a hostile local writer. Do not serve a shared writable tree.
FTP clients cannot create links through this API. Operations on the same root
are serialised between sessions. Use the same root spelling for every backend
sharing a tree and do not mutate that tree through another filesystem API.

Writes use an exclusive temporary file in the destination directory, mode 0600,
file sync, and atomic rename. Failed or oversized network uploads leave the old
file intact. Append is a locked read-modify-replace. Directories are mode 0700.
Directory metadata is not fsynced, so sudden power-loss durability is not
guaranteed. Replacing a file changes its inode and does not preserve its old
permissions. OS account ownership follows the daemon process.

Data connections are peer-bound in both directions. Active targets must be
numeric addresses matching the control peer and use ports 1024 through 65535.
PASV listeners and client active listeners reject foreign data peers. This
prevents arbitrary-target FTP bounce attacks, but does not make an untrusted
process on the same host trustworthy.

## Bounds and remaining gaps

- Control frames: 512 bytes, at most 128 reply lines.
- Server idle control timeout: five minutes, configurable with
  `with_control_timeout` from one second through one hour.
- Other network operations: five-second per-operation timeouts, not total
  transfer deadlines. Slow peers can retain a bounded session slot.
- Incoming server uploads: 1 MiB. OS files: 16 MiB per file, listings: 1000 names.
  Memory storage: 16 MiB total and 1000 entries. Downloads take a byte limit.
  Transfers buffer whole files and do not expose streaming callbacks.
- The server is plaintext and IPv4 loopback-only. AUTH/PBSZ/PROT return 502.
  Upstream AUTH also returns unsupported, although upstream has a separate
  implicit-TLS control listener. That server listener is not ported here.
- No TLS client certificates or required data-session reuse support. IPv6 and
  active FTPS interoperability are not covered by the loopback test suite.
- No per-user home roots, configurable worker limit, structured logger, ACCT
  login helper or graceful transfer-draining shutdown. Generic commands remain
  available for server-specific features.
- Memory entries use an epoch modification time and illustrative LIST fields.
  OS MDTM/MLSD metadata is real, but legacy LIST owner/date fields remain
  illustrative. Directory renaming is supported only by callback/OS backends.
- Binary is the local server default for compatibility with the original port.
  REST offsets address stored bytes, including in ASCII mode.

## Verification

```sh
gleam format --check src test
gleam check
gleam test
```

Tests use actual loopback sockets, temporary disk roots and OTP-generated test
certificates. They cover passive/PORT/EPRT upload, append, download and rename,
persistence, REST reset, metadata, ASCII conversion, symlink/hardlink/traversal
rejection, fractional-byte rejection, data-peer restrictions, PASV fallback,
concurrent daemon sessions, explicit/implicit encrypted control and data,
untrusted CA rejection and hostname mismatch. Negative certificate tests emit
expected OTP TLS alerts. No external service or Go executable is used.
