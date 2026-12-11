# gleam-libs

Protocol, SQL, and structured-data libraries for Gleam on Erlang.

Ports of [go-libs/protocols](https://github.com/natalie-o-perret/go-libs/tree/main/protocols),
[go-libs/sql](https://github.com/natalie-o-perret/go-libs/tree/main/sql), and
[go-libs/data](https://github.com/natalie-o-perret/go-libs/tree/main/data).
Gleam's native `Result`, `Option`, and collection functions replace the relevant
parts of `go-libs/functionalish`.

## Packages

| Directory | Package | Scope |
| --- | --- | --- |
| [`gleam-protocols/irc`](gleam-protocols/irc) | `gleam_irc` | IRC protocol, client, server, and related tools |
| [`gleam-protocols/ftp`](gleam-protocols/ftp) | `gleam_ftp` | FTP and FTPS |
| [`gleam-protocols/sftp`](gleam-protocols/sftp) | `gleam_sftp` | SFTP |
| [`gleam-protocols/torrent`](gleam-protocols/torrent) | `gleam_torrent` | BitTorrent primitives |
| [`gleam-sql`](gleam-sql) | `gleam_sql` | Typed SQL decoding, queries, and transactions |
| [`gleam-data`](gleam-data) | `gleam_data` | Codecs, traversal, transformations, and rendering |

Each package has its own `gleam.toml`, dependency lockfile, tests, and README.
Directory names use hyphens. Gleam package and module names use underscores.

## Status

Work in progress. These are new ports, not production-ready replacements for
the Go libraries. Package READMEs track implemented features and remaining
parity gaps. A working protocol codec does not imply a complete client or server.

The runtime target is Erlang. JavaScript is not currently supported.

## Use from another project

These packages have not been published to Hex. Clone this repository beside
your application and add only the packages you need to its `gleam.toml`:

```toml
[dependencies]
gleam_sql = { path = "../gleam-libs/gleam-sql" }
gleam_data = { path = "../gleam-libs/gleam-data" }
gleam_irc = { path = "../gleam-libs/gleam-protocols/irc" }
```

## Development

Install Gleam 1.19.0, Erlang/OTP 29, rebar3 3.27.0, and Python 3, then run:

```sh
make check
```

This runs the formatter check, type check, and tests for all six packages,
including the IRC command-line loopback test.
Individual checks are available as `make lint`, `make typecheck`, and `make test`.
The IRC CLI test uses Linux process cleanup. On other systems, run the individual
package checks instead. SQL cancellation tests need at least two dirty I/O
schedulers, as provided by OTP's default configuration.
Dependencies are downloaded by Gleam. Some Erlang dependencies require a C
compiler and build tools, as documented by the packages that use them.

To work on one package:

```sh
cd gleam-protocols/irc
gleam test
```

## Source snapshots

The initial port uses these upstream commits. These references describe the
source baseline, not a claim of complete feature parity.

| Source | Commit |
| --- | --- |
| `go-libs/protocols` | [`41c7a9b`](https://github.com/natalie-o-perret/go-libs/tree/41c7a9bc59e52d78828d9c532d6ac5f2df86b33c/protocols) |
| `go-libs/sql` | [`aa5ce6d`](https://github.com/natalie-o-perret/go-libs/tree/aa5ce6dff1679c0557fa73eead310e2667cfade4/sql) |
| `go-libs/data` | [`844b68b`](https://github.com/natalie-o-perret/go-libs/tree/844b68bfa78148c1d03ec8c675293295c2f46977/data) |

## Licence

Our code is MIT licensed. Upstream copyright notices are retained in the package
directories. Adapted barcode routines also carry MIT/Apache-2.0 notices in
[`gleam-data/NOTICE`](gleam-data/NOTICE). Dependencies keep their own licences.
