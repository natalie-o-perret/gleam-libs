# gleam_sql

A Go-to-Gleam port of [go-libs/sql](https://github.com/natalie-o-perret/go-libs/tree/main/sql),
using native `Result`, `Option` and named column decoders. Erlang target,
Gleam 1.19 or newer. SQLite is the supported backend, through `esqlite` 0.10.0
(Apache-2.0). Building its bundled SQLite NIF needs a C compiler, make, rebar3
and Erlang development headers. No database server is needed.

## Typed queries

```gleam
import gleam/dynamic/decode
import gleam/result
import gleam_sql as sql
import gleam_sql/scan

pub type User {
  User(id: Int, name: String)
}

fn user() -> decode.Decoder(User) {
  use id <- scan.column("id", decode.int)
  use name <- scan.column("name", decode.string)
  decode.success(User(id, name))
}

pub fn example() -> Result(List(User), sql.Error) {
  use db <- sql.with_connection(":memory:")
  use _ <- result.try(sql.execute(
    db, "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)", [],
  ))
  use _ <- result.try(sql.with_transaction(db, fn(tx) {
    sql.execute(tx, "INSERT INTO users VALUES (?, ?)", [
      sql.Integer(1), sql.Text("Alice"),
    ])
  }))
  sql.query_all(db, "SELECT name, id FROM users WHERE id >= ?", [
    sql.Integer(1),
  ], user())
}
```

`query_one` returns `Result(Option(row), Error)`. No rows is `Ok(None)`.
It reads only the 1st row, so it cannot report errors in later rows.
`execute` returns `Execution(rows_affected, last_insert_id)`. A statement
with result columns, including `RETURNING`, is rejected before stepping.
Use a query function for those statements.

Column order does not matter. Unknown columns are ignored. Missing required
columns and wrong types are errors, not silently zero-initialised fields.
Use `scan.nullable(decoder)` for SQL NULL and `decode.optional_field` when
the column itself may be absent. Duplicate column names use the last value.
Alias columns explicitly when joining tables. SQL booleans are integers,
decode them with `decode.int` and map to your domain type.

Parameters are `Integer`, `Real`, `Text`, `Blob` or `Null`. Integers must fit
signed 64 bits and blobs must contain whole bytes. Values are bound through
SQLite, never interpolated. Pass untrusted values only as parameters, not as
SQL strings or identifiers. Positional parameter lists support SQLite's `?`
and numbered placeholders. Unbound parameters follow SQLite semantics and
become NULL. Excess parameters are errors. Supply all intended arguments.
SQLite prepares only the 1st statement in a SQL string, trailing statements
are ignored. Make separate calls rather than passing SQL scripts.
`rows_affected` and `last_insert_id` follow SQLite connection-local semantics.
DDL can retain the previous DML change count and insert id.

## Streaming and ownership

```gleam
sql.query(db, "SELECT id, name FROM users ORDER BY id", [], user(), 0,
  fn(count, row) {
    case row.id > 100 {
      True -> Ok(sql.Stop(count))
      False -> Ok(sql.Continue(count + 1))
    }
  },
)
```

`query` pulls and decodes one row at a time. The consumer returns
`Ok(Continue(accumulator))`, `Ok(Stop(accumulator))` or `Error(error)`.
Step, decode and consumer errors propagate. Early stop does not inspect
unread rows. No lazy error is silently converted to exhaustion.

For manual pulling, `with_cursor(db, sql, arguments, callback)` passes an
opaque cursor. `next(cursor, decoder)` returns `Result(Option(row), Error)`.
It returns `None` repeatedly after exhaustion. A SQLite step failure stays
terminal on that cursor. A decode failure has already consumed its row.
It is explicit and a manual consumer can choose to keep reading.

The statement is finalised before `with_cursor` returns, including early
stops, errors and exceptions. A cursor returned from its callback is expired
and returns `Closed`. Connections and cursors are owned by the process that
opened them. Using them in another process returns `WrongOwner`.
`with_connection` always closes, even on exceptions. Do not close a scoped
connection manually. For manual ownership, use `open` and `close`. A closed
handle returns `Closed`. There is no pool or cross-process query sharing.

The adapter pins esqlite 0.10.0 because deterministic statement finalisation
uses its NIF-level `finalize_query_statement` entry point. Statements never
escape their scope. This is deliberately not left to garbage collection.

## Transactions and cancellation

`with_transaction` begins a SQLite transaction. Its callback gets a scoped
connection accepted by every query function. `Ok` commits and `Error` rolls
back. Commit failure triggers rollback too. `Cleanup(primary, cleanup)`
preserves a rollback or connection-close failure alongside the original
error. Begin and commit errors identify their operation in `Database`.
If rollback fails, the connection may still be inside a transaction. Close it
instead of returning it to normal use.
An exception triggers rollback and is re-raised unchanged. Rollback failure
during exception unwinding cannot be returned and does not replace the
exception. The same applies to close failures while unwinding exceptions.

Parent connection use during the transaction, nested transactions, closing
the transaction handle and use of an expired transaction handle are rejected.
Do not issue BEGIN, COMMIT, ROLLBACK or savepoint SQL inside the callback.
Do not return or reuse scoped handles. SQL cannot be classified safely here,
so transaction-control statements are an ownership contract, not a parser.
As with ordinary SQLite, a commit failure can have an uncertain outcome for
some storage failures. Check errors rather than assuming a failed commit
means nothing was persisted.

`interrupt(connection)` may be called with the original connection from
another Erlang process to cancel active work. The query returns a `Database`
error when interruption takes effect. It is connection-wide, including work
inside a transaction. Scoped
transaction handles are rejected. This is not a persistent cancellation
token, and an idle interrupt does not cancel
the next query. Coordinate with the owner so it does not close the connection
concurrently with an interrupt. There are no context deadlines, automatic
timeouts or busy retries. esqlite marks both statement stepping and interrupt
as dirty I/O NIFs. Interrupt requires an available dirty I/O worker, so dirty
I/O saturation can delay it, indefinitely for a non-terminating query. A single
dirty I/O worker occupied by a query cannot run its interrupt. This API gives
no cancellation or deadline guarantee. Locks return a database error. Callback
exceptions
are cleaned up, but an untrappable process kill cannot run Erlang cleanup.
Do not keep handles owned by a dead process alive in another process.

## Parity

| Upstream behaviour | Status | Gleam equivalent or difference |
| --- | --- | --- |
| Explicit typed column bindings | Implemented | `scan.column` and native `Decoder` |
| Arbitrary record construction | Implemented | Decoder constructs your Gleam type |
| Ignore unknown columns | Implemented | Native named field decoding |
| Missing fields left at zero values | Partial | Explicit optional fields or defaults, required fields fail |
| QueryAll | Implemented | `query_all`, step and decode errors propagate |
| QueryOne | Implemented | `query_one`, first row or `None` |
| Lazy cursor-backed Query | Implemented | Scoped streaming `query` and manual `with_cursor`/`next` |
| Source's dropped lazy errors | Intentionally changed | Explicit `Result` on every pull and consumer |
| Exec and parameterised queries | Implemented | `execute`, typed parameters, execution metadata |
| Same query calls inside transactions | Implemented | Scoped `Connection` argument |
| Commit on success and rollback on error | Implemented | `with_transaction`, real SQLite integration tests |
| Begin, commit and rollback failures | Implemented | Explicit errors, rollback failures retain primary error |
| Context cancellation | Partial | Active SQLite interrupt, no context/deadline API |
| Resource cleanup on early exit | Implemented | Deterministic scoped finalisation and close |
| Raw `database/sql` escape hatch | Missing | No raw NIF resource exposure |
| All Go database drivers and pooling | Missing | SQLite only, one owner process per connection |
| Go Seq combinators | Intentionally changed | Gleam folds, callbacks and native lists |

## Tests

Run from this directory:

```sh
gleam format --check src test
gleam check
gleam test
```

The cancellation test checks that the runtime has at least 2 dirty I/O
schedulers before starting its long query. It fails immediately otherwise.
For a constrained runtime, use
`ERL_FLAGS='+S 2:2 +SDcpu 1 +SDio 2' gleam test`.

Tests use real in-memory SQLite. They cover reordered and extra columns,
NULL/blob decoding, parameter safety, eager/streaming errors, early cleanup,
cursor expiry, commit/rollback, deferred foreign-key commit failure, real
rollback failure, begin failure, callback exceptions and active cancellation.

MIT, retaining the upstream Natalie Perret copyright in `LICENSE`.
