# gleam-libs

Protocol, SQL, and structured-data libraries for Gleam on Erlang.

Ports of [go-protocols](https://github.com/natalie-o-perret/go-protocols),
[go-sql](https://github.com/natalie-o-perret/go-sql), and
[go-data](https://github.com/natalie-o-perret/go-data).
Gleam's native `Result`, `Option`, and collection functions replace the relevant
parts of `go-functionalish`.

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
| `go-protocols` | [`b62485a`](https://github.com/natalie-o-perret/go-protocols/tree/b62485a284d568913ce4249df82a35f43687d8b4) |
| `go-sql` | [`2d2052d`](https://github.com/natalie-o-perret/go-sql/tree/2d2052d55b2f71a4297e2119e51f9385375e22ff) |
| `go-data` | [`592ff63`](https://github.com/natalie-o-perret/go-data/tree/592ff63ac029a23b191f46b43b43c255527c5178) |

## Licence

Our code is MIT licensed. Upstream copyright notices are retained in the package
directories. Adapted barcode routines also carry MIT/Apache-2.0 notices in
[`gleam-data/NOTICE`](gleam-data/NOTICE). Dependencies keep their own licences.
