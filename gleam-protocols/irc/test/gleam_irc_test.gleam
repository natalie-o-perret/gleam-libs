import gleam/bit_array
import gleam/list
import gleam/option.{Some}
import gleam/result
import gleam/string
import gleam_irc
import gleam_irc/client
import gleam_irc/dcc
import gleam_irc/history
import gleam_irc/mode
import gleam_irc/sasl
import gleam_irc/server
import gleam_irc/transport.{type Socket}
import gleam_irc/xdcc
import gleeunit
import gleeunit/should

pub fn main() {
  gleeunit.main()
}

@external(erlang, "dcc_test_ffi", "loopback")
fn dcc_loopback(
  server: fn(Socket) -> Result(Nil, String),
  client: fn(Socket) -> Result(Nil, String),
) -> Result(Nil, String)

pub fn dcc_transfer_loopback_test() {
  let bytes = bit_array.concat(list.repeat(<<0, 1, 255>>, 10_000))
  dcc_loopback(fn(socket) { dcc.send_data(socket, bytes, 100) }, fn(socket) {
    use received <- result.try(dcc.receive_data(socket, 30_000, 100))
    let assert <<_:bytes-size(100), expected:bits>> = bytes
    case received == expected {
      True -> Ok(Nil)
      False -> Error("DCC transfer differs")
    }
  })
  |> should.equal(Ok(Nil))
}

pub fn mode_test() {
  let changes = mode.parse("+ov-k", ["alice", "bob", "secret"])
  mode.format(changes) |> should.equal(#("+ov-k", ["alice", "bob", "secret"]))
  let #(state, applied) =
    mode.apply(
      mode.new(),
      [
        mode.Change(True, "b", Some("*!*@host")),
        mode.Change(True, "b", Some("*!*@host")),
      ],
      fn(_) { mode.ListMode },
      fn(change) {
        case change.argument {
          Some(arg) -> Ok(arg)
          _ -> Error("missing argument")
        }
      },
    )
  list.length(applied) |> should.equal(1)
  mode.entries(state, "b") |> should.equal(["*!*@host"])
}

@external(erlang, "irc_test_ffi", "loopback")
fn loopback(
  server: fn(Socket) -> Result(Nil, String),
  client: fn(Socket) -> Result(Nil, String),
) -> Result(Nil, String)

pub fn parser_test() {
  let assert Ok(message) =
    gleam_irc.parse(
      "@time=t;label=hello\\sworld :nick!user@host PRIVMSG #test :hello world\r\n",
    )
  message.command |> should.equal("PRIVMSG")
  message.params |> should.equal(["#test", "hello world"])
  let assert Ok(wire) = gleam_irc.format(message)
  gleam_irc.parse(wire) |> should.equal(Ok(message))
  gleam_irc.parse("PRIVMSG #test :x\r\nQUIT")
  |> result.is_error
  |> should.be_true
  gleam_irc.parse("PING :" <> string_repeat("x", 511))
  |> result.is_error
  |> should.be_true
  gleam_irc.format(gleam_irc.message("PRIVMSG", ["#test\r\nQUIT", "hello"]))
  |> result.is_error
  |> should.be_true
  gleam_irc.casefold("[HELLO]^") |> should.equal("{hello}~")
}

fn string_repeat(text: String, n: Int) -> String {
  list.repeat(text, n) |> gleam_string_concat
}

fn gleam_string_concat(parts: List(String)) -> String {
  case parts {
    [] -> ""
    [a, ..rest] -> a <> gleam_string_concat(rest)
  }
}

pub fn sasl_test() {
  sasl.plain("", "user", "pass", True) |> should.equal(Ok(["AHVzZXIAcGFzcw=="]))
  sasl.plain("", "user", "pass", False) |> result.is_error |> should.be_true
  sasl.external("") |> should.equal(["+"])
  sasl.chunks(string_repeat("A", 400)) |> list.length |> should.equal(2)
  let #(state, first) = sasl.scram(sasl.Sha256, "user", "pencil")
  let nonce = first |> gleam_string_drop_nonce
  sasl.next(state, "r=" <> nonce <> ",s=c2FsdA==,i=4096")
  |> result.is_error
  |> should.be_true
  let assert Ok(#(state, _)) =
    sasl.next(state, "r=" <> nonce <> "server,s=c2FsdA==,i=4096")
  sasl.next(state, "v=ZmFrZQ==") |> result.is_error |> should.be_true
}

fn gleam_string_drop_nonce(text: String) -> String {
  case string.split_once(text, ",r=") {
    Ok(pair) -> pair.1
    _ -> ""
  }
}

pub fn dcc_and_xdcc_test() {
  let assert Ok(offer) = dcc.parse_send("file.bin 2130706433 1234 99")
  dcc.format_send(offer) |> should.equal(Ok("SEND file.bin 2130706433 1234 99"))
  dcc.parse_send("../escape 2130706433 1234 99")
  |> result.is_error
  |> should.be_true
  dcc.parse_send("file 1 65536 99") |> result.is_error |> should.be_true
  dcc.acknowledgement(4_294_967_297) |> should.equal(Ok(<<1:32>>))
  let assert Ok(pack) = xdcc.parse_notice("#1 10x [12.5M] file.bin")
  pack.size |> should.equal(13_107_200)
}

pub fn history_test() {
  let assert Ok(store) = history.new(2)
  let m = gleam_irc.message("PRIVMSG", ["#test", "hello"])
  let store =
    store
    |> history.append(history.Entry(1, "1", "#test", m))
    |> history.append(history.Entry(2, "2", "#test", m))
    |> history.append(history.Entry(3, "3", "#test", m))
  let assert Ok(#(entries, complete)) =
    history.select(store, "#TEST", history.Latest, 1)
  complete |> should.be_false
  list.map(entries, fn(e) { e.id }) |> should.equal(["3"])
}

pub fn history_equal_timestamp_test() {
  let assert Ok(store) = history.new(10)
  let message = gleam_irc.message("PRIVMSG", ["#test", "hello"])
  let store =
    store
    |> history.append(history.Entry(1, "a", "#test", message))
    |> history.append(history.Entry(1, "b", "#test", message))
    |> history.append(history.Entry(1, "c", "#test", message))
  let assert Ok(#(entries, _)) =
    history.select(store, "#test", history.After(history.MessageId("a")), 10)
  list.map(entries, fn(e) { e.id }) |> should.equal(["b", "c"])
  let assert Ok(#(entries, _)) =
    history.select(
      store,
      "#test",
      history.Between(history.MessageId("c"), history.MessageId("a")),
      10,
    )
  list.map(entries, fn(e) { e.id }) |> should.equal(["b"])
}

pub fn routing_test() {
  let state = server.new("test") |> server.attach(1) |> server.attach(2)
  let assert Ok(#(state, _)) =
    server.handle(state, 1, gleam_irc.message("NICK", ["alice"]))
  let assert Ok(#(state, _)) =
    server.handle(state, 1, gleam_irc.message("USER", ["a", "0", "*", "Alice"]))
  let assert Ok(#(state, _)) =
    server.handle(state, 2, gleam_irc.message("NICK", ["bob"]))
  let assert Ok(#(state, _)) =
    server.handle(state, 2, gleam_irc.message("USER", ["b", "0", "*", "Bob"]))
  let assert Ok(#(_, deliveries)) =
    server.handle(state, 1, gleam_irc.message("PRIVMSG", ["bob", "hello"]))
  list.map(deliveries, fn(d) { d.client }) |> should.equal([2])
}

pub fn loopback_test() {
  loopback(fn(socket) { server.serve(socket, "test") }, fn(socket) {
    use _ <- result.try(client.register(socket, "alice", "alice", "Alice"))
    use welcome <- result.try(client.receive(socket))
    use _ <- result.try(case welcome.command {
      "001" -> Ok(Nil)
      _ -> Error("missing welcome")
    })
    use _ <- result.try(client.send(
      socket,
      gleam_irc.message("PING", ["token"]),
    ))
    use pong <- result.try(client.receive(socket))
    use _ <- result.try(case pong.params {
      ["token"] -> Ok(Nil)
      _ -> Error("bad PONG")
    })
    client.send(socket, gleam_irc.message("QUIT", []))
  })
  |> should.equal(Ok(Nil))
}
