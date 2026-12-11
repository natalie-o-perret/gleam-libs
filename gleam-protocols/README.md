# Gleam protocols

Four independent Erlang-target Gleam packages, ported from the actual source and
tests in [go-libs/protocols](https://github.com/natalie-o-perret/go-libs/tree/main/protocols) at
`41c7a9bc59e52d78828d9c532d6ac5f2df86b33c`. Each retains its upstream MIT notice.

This is a partial port, not a production-ready replacement. There are working
codecs, clients, server sessions and filesystem backends, not placeholder APIs.
Coverage and operational limits differ by package. See each package's parity
table before choosing it.

| Directory | Package | Working surface | Main gaps |
| --- | --- | --- | --- |
| [irc](irc/README.md) | `gleam_irc` | IRCv3 codec, TCP/TLS client, authenticated concurrent local daemon, channel privileges, operators, SASL mechanisms, history, relay CLI, DCC transfer and XDCC notice parsing | Inbound TLS, always-on persistent bouncer, automatic client CAP/SASL negotiation, additional IRCv3 features and XDCC serving |
| [ftp](ftp/README.md) | `gleam_ftp` | FTP codec, verified explicit/implicit FTPS client, active/passive transfers, durable filesystem, authenticated concurrent local daemon and TOML config | Server TLS, streaming, per-user homes and graceful transfer draining |
| [sftp](sftp/README.md) | `gleam_sftp` | SFTP v3 codecs, client wrappers, virtual/durable filesystems, generic backend and OTP SSH adapters/CLI | SSH adapters have not been exercised against actual SSH connections, no per-user roots or pipelining |
| [torrent](torrent/README.md) | `gleam_torrent` | Bencode, metadata, bitfields, peer codec and TCP client, piece verification, HTTP(S) tracker client, `info` CLI | No exhaustive interoperability or load testing, stricter piece-block and metadata validation |

## Build and test

Requires Gleam 1.19 and OTP 29. Protocol logic is Gleam. Erlang FFI is limited to
network/file I/O, cryptography, OTP SSH adapters, runtime arguments and local test
fixtures. Each package declares its own dependencies. Commit the per-package
manifests for repeatable builds.

Run these in each package directory:

```sh
gleam format --check src test
gleam check
gleam test
```

Tests use isolated loopback sockets and no public services. After dependencies
are downloaded, the suites run offline. The tests cover real IRC registration
and ping, resumed DCC transfers, authenticated FTP upload/download/rename/list,
SFTP subsystem operations over a raw test channel, torrent peer exchange and a
local HTTP tracker. A raw SFTP test channel is not SSH or a secure deployment.

## Security and ownership

- TLS clients verify trust roots and peer hostnames. There is no insecure TLS
  option or fallback to plaintext. FTP tests exercise verified encrypted control
  and data connections, untrusted roots and hostname rejection.
- FTP and SFTP use virtual paths beneath a configured root. Their OS backends
  reject traversal, symlinks and multiply-linked files. The root and its ancestors
  must remain under trusted local ownership. These are not OS sandboxes against
  hostile local writers. Use one canonical root and avoid independent writers.
- In-memory filesystem data remains session-local. Choose the OS backend for
  durable files and read the package-specific locking and durability limits.
- SFTP accepts an already-authenticated channel or its OTP public-key-only SSH
  adapter. The SSH adapter's full authentication exchange and listener startup
  remain unverified. There is no password or trust-on-first-use fallback.
- Socket operations have finite timeouts. Protocol-specific framing, allocation,
  handle and storage limits are documented in each package.
- Callers own connections and must close them after success or failure. A failed
  request can leave a protocol stream unsynchronised. Close it rather than retry
  arbitrary requests on that stream.
- No fuzzing campaign, production deployment or broad third-party server matrix
  has been completed.
