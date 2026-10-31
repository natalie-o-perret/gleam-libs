# gleam_sftp

SFTP v3 codecs, sequential clients, virtual and durable filesystem backends,
and OTP SSH adapters. Erlang target, Gleam 1.19+, OTP 29 with `ssh`, `crypto`
and `public_key` installed. MIT licensed, including the upstream notice.

## Parity

| Go source | Gleam module | Status and differences |
| --- | --- | --- |
| `sftp/packet.go`, `init.go`, `sftp.go` | `gleam_sftp` | Bounded framing, exact reads, byte strings, uint32/uint64 and v3 handshake. Typed requests and responses replace numeric catalogues |
| `sftp/attr.go` | `attrs`, `response` | Zero-preserving optional size, owner, mode, paired timestamps, extensions and STATUS. Correct v3 timestamp flags and NAME counts, rather than the upstream wire bugs |
| `client/client.go` | `client`, `request`, `response` | Open, create, append, sequential file offsets, bounded read/write, close, stat/lstat/fstat, mkdir, remove, rmdir, rename, realpath and collecting directory listings. Adds setstat/fsetstat. No concurrent pending requests, Go contexts or automatic retry |
| `server/server.go` | `backend`, `server` | Generic state/dispatch/release contract and bounded virtual backend. Both support directory renames. Virtual metadata remains synthetic and virtual setstat/fsetstat are unsupported |
| `server/backend/osfs` | `osfs`, `sftp_osfs.erl` | Real OS files, sparse writes, append, exclusive creation, permissions, uid/gid, timestamps, attributes, batched directory reads and directory renames. Safer than upstream: no traversal, symlink traversal, hard-linked files, overwrite-on-rename or recursive rmdir |
| `cmd/sftpd` | `ssh`, `cli`, Erlang adapters | OTP public-key-only listener, explicit host keys and authorised keys, user allowlist, strict client known_hosts verification and authenticated subsystem channel adapter. No SSH connection or OpenSSH interoperability test has been run. These adapters are not production-validated |

Not a complete general-purpose SFTP implementation. No symlink/readlink requests,
extensions, password authentication, encrypted-key passphrase interface,
per-user roots, request pipelining or resumable transfers. INIT accepts the exact
version-only v3 body, not client extension pairs.

## Streams and backends

`gleam_sftp.Channel(read, write)` wraps an already authenticated subsystem stream.
Reads must return exactly the requested number of whole bytes or an error.
`Error("closed")` means clean EOF between packets. Arbitrary channel callers own
timeouts, cancellation, SSH host verification and close. Frames and byte-string
codecs reject fractional bytes. `gleam_sftp.string` returns a `Result`.

```gleam
import gleam/result
import gleam_sftp/backend
import gleam_sftp/osfs

pub fn serve(channel, root) {
  use filesystem <- result.try(osfs.backend(root))
  backend.serve(channel, filesystem)
}
```

`backend.Backend(state, dispatch, release)` accepts any custom implementation.
Dispatch returns the updated state and a typed response. The backend owns path
validation, authorisation, handle limits and filesystem semantics. Release must
be safe after errors and close all session resources. `backend.serve` calls it on
normal completion and protocol/transport errors, not arbitrary application
panics. The OTP subsystem creates a separate OS backend per channel and releases
it when the channel terminates.

`server.serve(channel, server.new())` retains the original in-memory API and
returns virtual filesystem state on clean EOF. `server.handle` is pure dispatch.
Virtual state is not durable. Its OPEN/MKDIR attributes are advisory only.

## Durable filesystem security

The configured root must already exist, be absolute and have no symlink
components. Paths are normalised beneath it and reject escape, NUL and backslash.
Each operation checks every existing component with lstat. Symlinks, special
files and regular files with multiple hard links are rejected. A directory
listing containing a rejected entry fails rather than following or hiding it.
Rmdir only removes empty directories. Rename never replaces an existing target
when operations go through the same backend root in one Erlang VM.

This is **not an OS sandbox**. OTP file APIs do not provide an openat-style
directory capability with atomic no-follow traversal. The root, its contents
and every ancestor must be controlled by trusted local users. Untrusted local
processes must not be able to replace components between check and use. Use one
canonical root in one VM. Do not expose overlapping roots, aliases, or the same
storage through another writer or VM. Operations on the same root are locked
within the VM, with bounded lock retries. Remote sessions do not get snapshot
isolation. Directory names are captured at opendir and metadata is read later.

Open OS descriptors belong to the calling Erlang process. Thread the latest
filesystem state sequentially in that process and call `osfs.close_all` when
using `osfs.handle` directly. Do not copy states between processes. Writes and
size changes call file sync, and data survives closing and reopening sessions.
Directory metadata is not fsynced, so power-loss-safe rename/create transactions
are not promised. Multi-field attribute changes can partially succeed if an
OS operation fails. Ownership changes require OS permission. Modes apply only
the ordinary nine permission bits, never setuid/setgid/sticky bits. New files
default to at most 0644 and directories to at most 0755, respecting the process
umask. Existing-file OPEN ignores creation
attributes. Unknown attribute extensions fail before filesystem mutation.

Limits: 16 MiB frames, 32 KiB read/write blocks, 128 handles per session,
4096-character virtual paths, 1024 attribute extension pairs and a 1 TiB OS file
offset/size ceiling. OS directories cap at 10,000 names after enumeration and
return batches of 64. Enumeration itself uses OTP's whole-directory API. Apply
OS disk/inode quotas and resource limits for untrusted authenticated users.
Virtual files instead cap at 1000 entries and 16 MiB total data.

## SSH and CLI

Provision key directories yourself. The listener reads OTP host-key names such
as `ssh_host_ed25519_key` from `host_key_directory`. It never generates keys.
`authorised_key_directory/authorized_keys` is the only user-key source, capped
at 1 MiB. Only the configured username is accepted. Entries with authorised-key
options are rejected because this adapter does not implement their restrictions.
There is no `authorized_keys2`, password or unauthenticated fallback. Shell,
exec and forwarding are disabled. All users share the server process's OS uid.

```sh
gleam run -m gleam_sftp/cli -- /srv/sftp /etc/sftp/host /etc/sftp/users transfer 127.0.0.1 2022
```

Arguments are root, host-key directory, authorised-key directory, username,
numeric bind address and port. All directories must be existing absolute paths
with no symlink components. The CLI uses a 30-second idle/setup/send timeout.
Stop the foreground VM to stop the CLI. Embedded code can use
`ssh.listen(ssh.ServerConfig(...))` and `ssh.stop(listener)`.
The listener caps at 32 SSH sessions and one channel per connection.

For clients, provision `known_hosts` and OTP identity names such as `id_ed25519`
in an explicit key directory. `ssh.connect(ssh.ClientConfig(...))` authenticates
with public keys, verifies the host and requests the SFTP subsystem.
Unknown and changed hosts fail without prompts or trust-on-first-use.
Pass `ssh.channel(connection)` to `client.connect`, then call
`ssh.close(connection)` when done. Timeout values must be 100..600000 ms.

Client calls return the next client state. Always thread it into the next call.
File wrappers also return the next file offset. `client.read` returns `None` at
EOF. Directory collection caps at 10,000 names and closes the handle on server
errors. After any client error, close the transport instead of reusing an old
client state. Request ids and transport ordering cannot safely be retried.

## Verification

```sh
gleam format --check src test
gleam check
gleam test
```

Tests cover the original v3 wire fixes and loopback protocol fixture, fractional
bytes, real temporary-directory persistence, permissions and times, sparse and
append writes, attributes, directory rename, symlink/hardlink confinement,
handle limits before truncation, concurrent no-overwrite rename, stale-handle
replacement protection, backend cleanup, directory draining and client wrappers.
OTP subsystem fragmentation and client data/EOF/timeout handling use raw event
fixtures. Local key fixtures test authorised users, unknown keys, restricted-key
rejection and known/changed/unknown hosts without making SSH connections.
The loopback stream fixture is raw TCP, not SSH. Listener startup, full SSH
authentication and interoperability with real SSH clients remain unverified.
