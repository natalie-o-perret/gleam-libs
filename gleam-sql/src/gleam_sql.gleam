//// Typed SQLite access for the Erlang target.
//// Connections and scoped cursors belong to the process that opened them.

import gleam/dynamic/decode.{type DecodeError, type Decoder, type Dynamic}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

pub type Connection

pub type Cursor

pub type Value {
  Integer(Int)
  Real(Float)
  Text(String)
  Blob(BitArray)
  Null
}

pub type Error {
  Database(operation: String, message: String)
  Decode(errors: List(DecodeError))
  Cleanup(primary: Error, cleanup: Error)
  Closed
  WrongOwner
  InvalidTransaction
  UnexpectedRows
}

pub type Execution {
  Execution(rows_affected: Int, last_insert_id: Int)
}

/// Stop ends a stream successfully without consuming its remaining rows.
pub type Next(accumulator) {
  Continue(accumulator)
  Stop(accumulator)
}

@external(erlang, "gleam_sql_ffi", "open")
pub fn open(path: String) -> Result(Connection, Error)

/// Close explicitly. A second close returns Closed.
@external(erlang, "gleam_sql_ffi", "close")
pub fn close(connection: Connection) -> Result(Nil, Error)

/// Can be called from another process. Interrupts active work on this connection,
/// not a future operation. The querying process receives a Database error.
/// Use the original connection, not a scoped transaction handle.
/// esqlite step and interrupt both use dirty I/O schedulers. Interruption needs
/// a free worker and can be delayed by saturation. No deadline is guaranteed.
@external(erlang, "gleam_sql_ffi", "interrupt")
pub fn interrupt(connection: Connection) -> Result(Nil, Error)

/// Always closes, including when the callback raises an Erlang exception.
pub fn with_connection(
  path: String,
  run: fn(Connection) -> Result(a, Error),
) -> Result(a, Error) {
  use connection <- result.try(open(path))
  scope_connection(connection, fn() { run(connection) })
}

@external(erlang, "gleam_sql_ffi", "scope_connection")
fn scope_connection(
  connection: Connection,
  run: fn() -> Result(a, Error),
) -> Result(a, Error)

/// Execute one parameterised statement that does not return rows.
@external(erlang, "gleam_sql_ffi", "execute")
pub fn execute(
  connection: Connection,
  sql: String,
  arguments: List(Value),
) -> Result(Execution, Error)

/// A cursor is valid only inside this callback. It must not be shared with another
/// process. The statement is finalised on success, error and exception.
@external(erlang, "gleam_sql_ffi", "with_cursor")
pub fn with_cursor(
  connection: Connection,
  sql: String,
  arguments: List(Value),
  run: fn(Cursor) -> Result(a, Error),
) -> Result(a, Error)

@external(erlang, "gleam_sql_ffi", "next")
fn next_row(cursor: Cursor) -> Result(Option(Dynamic), Error)

/// Read one row. None means exhaustion. Decode and database failures stay errors.
pub fn next(cursor: Cursor, decoder: Decoder(a)) -> Result(Option(a), Error) {
  use row <- result.try(next_row(cursor))
  case row {
    None -> Ok(None)
    Some(row) ->
      decode.run(row, decoder) |> result.map(Some) |> result.map_error(Decode)
  }
}

pub fn query_all(
  connection: Connection,
  sql: String,
  arguments: List(Value),
  decoder: Decoder(a),
) -> Result(List(a), Error) {
  query(connection, sql, arguments, decoder, [], fn(rows, row) {
    Ok(Continue([row, ..rows]))
  })
  |> result.map(list.reverse)
}

/// Read only the first row. Does not inspect later rows for errors.
pub fn query_one(
  connection: Connection,
  sql: String,
  arguments: List(Value),
  decoder: Decoder(a),
) -> Result(Option(a), Error) {
  use cursor <- with_cursor(connection, sql, arguments)
  next(cursor, decoder)
}

/// Stream a row at a time with explicit errors and early termination.
pub fn query(
  connection: Connection,
  sql: String,
  arguments: List(Value),
  decoder: Decoder(row),
  initial: accumulator,
  yield: fn(accumulator, row) -> Result(Next(accumulator), Error),
) -> Result(accumulator, Error) {
  use cursor <- with_cursor(connection, sql, arguments)
  consume(cursor, decoder, initial, yield)
}

fn consume(
  cursor: Cursor,
  decoder: Decoder(row),
  accumulator: accumulator,
  yield: fn(accumulator, row) -> Result(Next(accumulator), Error),
) -> Result(accumulator, Error) {
  use row <- result.try(next(cursor, decoder))
  case row {
    None -> Ok(accumulator)
    Some(row) -> {
      use step <- result.try(yield(accumulator, row))
      case step {
        Stop(value) -> Ok(value)
        Continue(value) -> consume(cursor, decoder, value, yield)
      }
    }
  }
}

/// Begin, commit on Ok, rollback on Error or exception. A failed commit also
/// triggers rollback. If rollback fails, Cleanup preserves both failures.
/// The callback receives a scoped connection usable by every query function.
/// Nested transactions and use of the parent connection inside a transaction
/// are rejected. Do not issue transaction-control SQL in the callback.
@external(erlang, "gleam_sql_ffi", "with_transaction")
pub fn with_transaction(
  connection: Connection,
  run: fn(Connection) -> Result(a, Error),
) -> Result(a, Error)
