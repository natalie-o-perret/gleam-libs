import gleam/dynamic/decode
import gleam/option.{None, Some}
import gleam/result
import gleam_sql as sql
import gleam_sql/scan
import gleeunit
import gleeunit/should

pub fn main() {
  gleeunit.main()
}

pub type Product {
  Product(id: Int, label: String, price: Float)
}

fn product() -> decode.Decoder(Product) {
  use id <- scan.column("id", decode.int)
  use label <- scan.column("label", decode.string)
  use price <- scan.column("price", decode.float)
  decode.success(Product(id, label, price))
}

fn integer() -> decode.Decoder(Int) {
  use n <- scan.column("n", decode.int)
  decode.success(n)
}

fn database(
  run: fn(sql.Connection) -> Result(a, sql.Error),
) -> Result(a, sql.Error) {
  use db <- sql.with_connection(":memory:")
  use _ <- result.try(
    sql.execute(
      db,
      "CREATE TABLE products (id INTEGER PRIMARY KEY, label TEXT, price REAL)",
      [],
    ),
  )
  run(db)
}

fn seed(db: sql.Connection) -> Result(sql.Execution, sql.Error) {
  sql.execute(
    db,
    "INSERT INTO products VALUES (1, 'Apple', 0.99), (2, 'Banana', 0.49), (3, 'Cherry', 2.99)",
    [],
  )
}

pub fn query_all_test() {
  database(fn(db) {
    use _ <- result.try(seed(db))
    sql.query_all(
      db,
      "SELECT price, 123 AS ignored, label, id FROM products ORDER BY id",
      [],
      product(),
    )
  })
  |> should.equal(
    Ok([
      Product(1, "Apple", 0.99),
      Product(2, "Banana", 0.49),
      Product(3, "Cherry", 2.99),
    ]),
  )
}

pub fn empty_and_one_test() {
  database(fn(db) {
    sql.query_all(db, "SELECT * FROM products", [], product())
    |> should.equal(Ok([]))
    sql.query_one(db, "SELECT * FROM products", [], product())
    |> should.equal(Ok(None))
    use _ <- result.try(seed(db))
    sql.query_one(
      db,
      "SELECT * FROM products WHERE id = ?",
      [sql.Integer(2)],
      product(),
    )
  })
  |> should.equal(Ok(Some(Product(2, "Banana", 0.49))))
}

pub fn execution_and_parameter_safety_test() {
  database(fn(db) {
    let label = "'); DROP TABLE products; --"
    sql.execute(db, "INSERT INTO products VALUES (?, ?, ?)", [
      sql.Integer(10),
      sql.Text(label),
      sql.Real(1.5),
    ])
    |> should.equal(Ok(sql.Execution(1, 10)))
    sql.query_one(
      db,
      "SELECT * FROM products WHERE label = ?",
      [sql.Text(label)],
      product(),
    )
  })
  |> should.equal(Ok(Some(Product(10, "'); DROP TABLE products; --", 1.5))))
}

pub fn null_and_blob_test() {
  sql.with_connection(":memory:", fn(db) {
    let decoder = {
      use text <- scan.column("text", scan.nullable(decode.string))
      use bytes <- scan.column("bytes", decode.bit_array)
      decode.success(#(text, bytes))
    }
    sql.query_one(
      db,
      "SELECT ? AS text, ? AS bytes",
      [sql.Null, sql.Blob(<<0, 255, 1>>)],
      decoder,
    )
  })
  |> should.equal(Ok(Some(#(None, <<0, 255, 1>>))))
}

pub fn missing_wrong_type_and_bad_sql_test() {
  database(fn(db) {
    sql.query_all(db, "SELECT 1 AS id", [], product()) |> should.be_error
    sql.query_all(db, "SELECT 'bad' AS n", [], integer()) |> should.be_error
    sql.query_one(db, "SELECT * FROM absent", [], product()) |> should.be_error
    sql.execute(db, "bad sql", []) |> should.be_error
    sql.execute(db, "SELECT 1", []) |> should.equal(Error(sql.UnexpectedRows))
    sql.execute(db, "INSERT INTO products VALUES (1, 'x', 1.0)", [
      sql.Integer(1),
    ])
    |> should.be_error
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn streaming_and_early_stop_test() {
  database(fn(db) {
    use _ <- result.try(seed(db))
    sql.query(
      db,
      "SELECT * FROM products ORDER BY id",
      [],
      product(),
      [],
      fn(acc, row) { Ok(sql.Continue([row.label, ..acc])) },
    )
    |> should.equal(Ok(["Cherry", "Banana", "Apple"]))
    sql.query(
      db,
      "SELECT CASE WHEN id = 3 THEN abs(-9223372036854775808) ELSE id END AS n FROM products",
      [],
      integer(),
      0,
      fn(_, n) { Ok(sql.Stop(n)) },
    )
    |> should.equal(Ok(1))
    // A write succeeds after stopping, proving the live read statement was released.
    sql.execute(db, "DROP TABLE products", []) |> should.be_ok
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn streaming_errors_test() {
  database(fn(db) {
    use _ <- result.try(seed(db))
    sql.query(
      db,
      "SELECT CASE WHEN id = 2 THEN 'bad' ELSE id END AS n FROM products",
      [],
      integer(),
      0,
      fn(acc, n) { Ok(sql.Continue(acc + n)) },
    )
    |> should.be_error
    let bad_rows =
      "SELECT CASE WHEN id = 3 THEN abs(-9223372036854775808) ELSE id END AS n FROM products"
    sql.query_all(db, bad_rows, [], integer()) |> should.be_error
    sql.query(db, bad_rows, [], integer(), 0, fn(acc, n) {
      Ok(sql.Continue(acc + n))
    })
    |> should.be_error
    sql.query(db, "SELECT id AS n FROM products", [], integer(), 0, fn(_, _) {
      Error(sql.Database("consumer", "abort"))
    })
    |> should.equal(Error(sql.Database("consumer", "abort")))
    sql.execute(db, "DROP TABLE products", []) |> should.be_ok
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn cursor_scope_and_exhaustion_test() {
  sql.with_connection(":memory:", fn(db) {
    let assert Ok(cursor) =
      sql.with_cursor(db, "SELECT 1 AS n", [], fn(cursor) {
        sql.next(cursor, integer()) |> should.equal(Ok(Some(1)))
        sql.next(cursor, integer()) |> should.equal(Ok(None))
        sql.next(cursor, integer()) |> should.equal(Ok(None))
        Ok(cursor)
      })
    sql.next(cursor, integer()) |> should.equal(Error(sql.Closed))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn cursor_failure_is_terminal_test() {
  sql.with_connection(":memory:", fn(db) {
    use cursor <- sql.with_cursor(
      db,
      "SELECT abs(-9223372036854775808) AS n",
      [],
    )
    let first = sql.next(cursor, integer())
    first |> should.be_error
    sql.next(cursor, integer()) |> should.equal(first)
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn transaction_commit_rollback_and_constraint_test() {
  database(fn(db) {
    sql.with_transaction(db, fn(tx) { seed(tx) }) |> should.be_ok
    sql.with_transaction(db, fn(tx) {
      use _ <- result.try(sql.execute(tx, "DELETE FROM products", []))
      Error(sql.Database("callback", "abort"))
    })
    |> should.equal(Error(sql.Database("callback", "abort")))
    sql.with_transaction(db, fn(tx) {
      use _ <- result.try(
        sql.execute(tx, "INSERT INTO products VALUES (4, 'four', 4.0)", []),
      )
      sql.execute(tx, "INSERT INTO products VALUES (1, 'duplicate', 1.0)", [])
    })
    |> should.be_error
    sql.query_all(db, "SELECT id AS n FROM products ORDER BY id", [], integer())
    |> should.equal(Ok([1, 2, 3]))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn deferred_commit_failure_test() {
  sql.with_connection(":memory:", fn(db) {
    let assert Ok(_) = sql.execute(db, "PRAGMA foreign_keys = ON", [])
    let assert Ok(_) =
      sql.execute(db, "CREATE TABLE parent (id INTEGER PRIMARY KEY)", [])
    let assert Ok(_) =
      sql.execute(
        db,
        "CREATE TABLE child (id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)",
        [],
      )
    let failure =
      sql.with_transaction(db, fn(tx) {
        sql.execute(tx, "INSERT INTO child VALUES (999)", [])
      })
    let assert Error(sql.Database("COMMIT", _)) = failure
    sql.query_one(db, "SELECT count(*) AS n FROM child", [], integer())
    |> should.equal(Ok(Some(0)))
    // A new transaction succeeds after failed commit and automatic rollback.
    sql.with_transaction(db, fn(tx) {
      sql.execute(tx, "INSERT INTO parent VALUES (999)", [])
    })
    |> should.be_ok
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn rollback_failure_preserves_primary_test() {
  sql.with_connection(":memory:", fn(db) {
    let primary = sql.Database("callback", "abort")
    let failure =
      sql.with_transaction(db, fn(tx) {
        // Deliberately break ownership to exercise a real SQLite rollback failure.
        let assert Ok(_) = sql.execute(tx, "ROLLBACK", [])
        Error(primary)
      })
    let assert Error(sql.Cleanup(original, sql.Database("ROLLBACK", _))) =
      failure
    original |> should.equal(primary)
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn begin_failure_and_scoped_transaction_test() {
  sql.with_connection(":memory:", fn(db) {
    let assert Ok(_) = sql.execute(db, "BEGIN", [])
    let assert Error(sql.Database("BEGIN", _)) =
      sql.with_transaction(db, fn(_) { Ok(Nil) })
    let assert Ok(_) = sql.execute(db, "ROLLBACK", [])
    let assert Ok(expired) =
      sql.with_transaction(db, fn(tx) {
        sql.execute(db, "CREATE TABLE forbidden (n)", [])
        |> should.equal(Error(sql.InvalidTransaction))
        sql.with_transaction(tx, fn(_) { Ok(Nil) })
        |> should.equal(Error(sql.InvalidTransaction))
        sql.close(tx) |> should.equal(Error(sql.InvalidTransaction))
        sql.interrupt(tx) |> should.equal(Error(sql.InvalidTransaction))
        Ok(tx)
      })
    sql.execute(expired, "CREATE TABLE forbidden (n)", [])
    |> should.equal(Error(sql.InvalidTransaction))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn connection_lifecycle_test() {
  let assert Ok(db) = sql.open(":memory:")
  sql.close(db) |> should.equal(Ok(Nil))
  sql.close(db) |> should.equal(Error(sql.Closed))
  sql.interrupt(db) |> should.equal(Error(sql.Closed))
  sql.execute(db, "CREATE TABLE x (n)", []) |> should.equal(Error(sql.Closed))
  let assert Ok(expired) = sql.with_connection(":memory:", fn(db) { Ok(db) })
  sql.execute(expired, "CREATE TABLE x (n)", [])
  |> should.equal(Error(sql.Closed))
  sql.open("/nonexistent/gleam-sql/invalid.sqlite") |> should.be_error
}

pub fn invalid_parameters_and_empty_sql_test() {
  sql.with_connection(":memory:", fn(db) {
    sql.query_one(
      db,
      "SELECT ? AS n",
      [sql.Integer(9_223_372_036_854_775_808)],
      integer(),
    )
    |> should.be_error
    sql.query_one(
      db,
      "SELECT ? AS n",
      [sql.Integer(-9_223_372_036_854_775_809)],
      integer(),
    )
    |> should.be_error
    sql.query_one(db, "SELECT ? AS n", [sql.Blob(<<1:size(1)>>)], integer())
    |> should.be_error
    sql.execute(db, "", []) |> should.be_error
    sql.execute(db, "-- comment only", []) |> should.be_error
    sql.query_one(
      db,
      "SELECT ? AS n",
      [sql.Integer(-9_223_372_036_854_775_808)],
      integer(),
    )
    |> should.equal(Ok(Some(-9_223_372_036_854_775_808)))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn returning_does_not_mutate_when_used_with_execute_test() {
  database(fn(db) {
    sql.execute(
      db,
      "INSERT INTO products VALUES (1, 'x', 1.0) RETURNING id",
      [],
    )
    |> should.equal(Error(sql.UnexpectedRows))
    sql.query_one(db, "SELECT count(*) AS n FROM products", [], integer())
    |> should.equal(Ok(Some(0)))
    sql.query_one(
      db,
      "INSERT INTO products VALUES (1, 'x', 1.0) RETURNING id AS n",
      [],
      integer(),
    )
    |> should.equal(Ok(Some(1)))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

@external(erlang, "gleam_sql_test_ffi", "catch_exception")
fn catch_exception(run: fn() -> Result(a, sql.Error)) -> Bool

@external(erlang, "gleam_sql_test_ffi", "raise_exception")
fn raise_exception() -> Result(a, sql.Error)

pub fn exceptions_release_connection_and_transaction_test() {
  let assert Ok(db) = sql.open(":memory:")
  catch_exception(fn() {
    sql.with_transaction(db, fn(tx) {
      let assert Ok(_) = sql.execute(tx, "CREATE TABLE rolled_back (n)", [])
      raise_exception()
    })
  })
  |> should.be_true
  sql.execute(db, "INSERT INTO rolled_back VALUES (1)", []) |> should.be_error
  sql.with_transaction(db, fn(_) { Ok(Nil) }) |> should.equal(Ok(Nil))
  sql.close(db) |> should.equal(Ok(Nil))
  let assert Ok(expired) =
    sql.with_connection(":memory:", fn(db) {
      catch_exception(fn() {
        sql.with_cursor(db, "SELECT 1", [], fn(_) { raise_exception() })
      })
      |> should.be_true
      sql.execute(db, "CREATE TABLE still_usable (n)", []) |> should.be_ok
      Ok(db)
    })
  sql.close(expired) |> should.equal(Error(sql.Closed))
  let assert Ok(expired) = sql.open(":memory:")
  catch_exception(fn() { scope_connection_exception(expired) })
  |> should.be_true
  sql.close(expired) |> should.equal(Error(sql.Closed))
}

@external(erlang, "gleam_sql_test_ffi", "scope_connection_exception")
fn scope_connection_exception(db: sql.Connection) -> Result(Nil, sql.Error)

pub fn connection_close_failure_is_explicit_test() {
  sql.with_connection(":memory:", fn(db) { sql.close(db) })
  |> should.equal(Error(sql.Closed))
  let primary = sql.Database("callback", "abort")
  sql.with_connection(":memory:", fn(db) {
    let assert Ok(_) = sql.close(db)
    Error(primary)
  })
  |> should.equal(Error(sql.Cleanup(primary, sql.Closed)))
}

@external(erlang, "gleam_sql_test_ffi", "with_interrupter")
fn with_interrupter(
  db: sql.Connection,
  run: fn() -> Result(a, sql.Error),
) -> Result(a, sql.Error)

@external(erlang, "gleam_sql_test_ffi", "interrupter_owner_death")
fn interrupter_owner_death(db: sql.Connection) -> Bool

@external(erlang, "gleam_sql_test_ffi", "other_process")
fn other_process(run: fn() -> Result(a, sql.Error)) -> Result(a, sql.Error)

@external(erlang, "gleam_sql_test_ffi", "require_cancellation_schedulers")
fn require_cancellation_schedulers() -> Nil

pub fn process_ownership_and_cancellation_test() {
  require_cancellation_schedulers()
  sql.with_connection(":memory:", fn(db) {
    other_process(fn() { sql.execute(db, "CREATE TABLE forbidden (n)", []) })
    |> should.equal(Error(sql.WrongOwner))
    sql.with_cursor(db, "SELECT 1 AS n", [], fn(cursor) {
      other_process(fn() { sql.next(cursor, integer()) })
      |> should.equal(Error(sql.WrongOwner))
      Ok(Nil)
    })
    |> should.equal(Ok(Nil))
    with_interrupter(db, fn() {
      sql.query_one(
        db,
        "WITH RECURSIVE numbers(n) AS (VALUES(0) UNION ALL SELECT n + 1 FROM numbers WHERE n < 1000000000) SELECT sum(n) AS n FROM numbers",
        [],
        integer(),
      )
    })
    |> should.equal(Error(sql.Database("step", "9")))
    sql.query_one(db, "SELECT 42 AS n", [], integer())
    |> should.equal(Ok(Some(42)))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn interrupter_cleanup_test() {
  sql.with_connection(":memory:", fn(db) {
    catch_exception(fn() { with_interrupter(db, fn() { raise_exception() }) })
    |> should.be_true
    interrupter_owner_death(db) |> should.be_true
    sql.query_one(db, "SELECT 42 AS n", [], integer())
    |> should.equal(Ok(Some(42)))
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}
