import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam_irc
import gleam_irc/auth
import gleam_irc/config
import gleam_irc/daemon
import gleam_irc/dcc
import gleam_irc/sasl
import gleam_irc/server
import gleam_irc/transport.{type Socket}
import gleeunit/should

@external(erlang, "irc_daemon_test_ffi", "exercise")
fn exercise(state: server.Server) -> Result(Nil, String)

@external(erlang, "irc_daemon_test_ffi", "fractional_write")
fn fractional_write() -> Result(Nil, String)

@external(erlang, "irc_bouncer_test_ffi", "exercise")
fn bouncer_exercise(password: auth.Credential) -> Result(Nil, String)

pub fn continuous_authenticated_bouncer_test() {
  let assert Ok(password) = auth.credential("secret")
  bouncer_exercise(password) |> should.equal(Ok(Nil))
}

pub fn concurrent_daemon_test() {
  let assert Ok(password) = auth.credential("secret")
  server.private("test", password)
  |> server.add_account("user", password)
  |> server.add_operator("admin", password)
  |> exercise
  |> should.equal(Ok(Nil))
}

pub fn private_defaults_and_binary_boundary_test() {
  daemon.start(server.new("test"), 0) |> result.is_error |> should.be_true
  fractional_write() |> result.is_error |> should.be_true
  dcc.send_data(unused_socket(), <<1:1>>, 0)
  |> result.is_error
  |> should.be_true
  auth.credential("") |> result.is_error |> should.be_true
  let assert Ok(password) = auth.credential("secret")
  auth.verify(password, "secret") |> should.be_true
  auth.verify(password, "SECRET") |> should.be_false
  let state = server.private("test", password) |> server.attach(1)
  let assert Ok(#(state, _)) =
    server.handle(state, 1, gleam_irc.message("NICK", ["alice"]))
  let assert Ok(#(state, output)) =
    server.handle(
      state,
      1,
      gleam_irc.message("USER", ["alice", "0", "*", "Alice"]),
    )
  list.map(output, fn(d) { d.message.command }) |> should.equal(["464"])
  server.is_registered(state, 1) |> should.be_false
  let assert Ok(#(_, output)) =
    server.handle(state, 1, gleam_irc.message("CAP", ["REQ", "sasl"]))
  list.first(output)
  |> result.map(fn(d) { d.message.params })
  |> should.equal(Ok(["alice", "NAK", "sasl"]))
  let forged =
    gleam_irc.Message(
      [],
      Some(gleam_irc.Prefix("admin", "root", "host")),
      "PING",
      ["ok"],
    )
  server.handle(state, 1, forged) |> result.is_ok |> should.be_true
}

@external(erlang, "irc_daemon_test_ffi", "unused_socket")
fn unused_socket() -> Socket

pub fn config_validation_test() {
  config.parse("name = 'test'\nport = 6667")
  |> result.is_error
  |> should.be_true
  config.parse(
    "name = 'test'\nport = 6667\npassword_env = 'UNSET_IRC_TEST_PASSWORD'\nunknown = true",
  )
  |> should.equal(Error("unknown config key"))
  config.parse(
    "name = 'bad name'\nport = 6667\npassword_env = 'UNSET_IRC_TEST_PASSWORD'",
  )
  |> should.equal(Error("invalid server name"))
  config.parse(
    "name = 'test'\nport = 65536\npassword_env = 'UNSET_IRC_TEST_PASSWORD'",
  )
  |> should.equal(Error("invalid port"))
}

fn send(
  state: server.Server,
  id: Int,
  command: String,
  params: List(String),
) -> #(server.Server, List(server.Delivery)) {
  let assert Ok(output) =
    server.handle(state, id, gleam_irc.message(command, params))
  output
}

fn registered(state: server.Server, id: Int, nick: String) -> server.Server {
  let state = server.attach(state, id)
  let #(state, _) = send(state, id, "PASS", ["secret"])
  let #(state, _) = send(state, id, "NICK", [nick])
  let #(state, _) = send(state, id, "USER", [nick, "0", "*", nick])
  state
}

fn commands(rows: List(server.Delivery), id: Int) -> List(String) {
  rows
  |> list.filter(fn(d) { d.client == id })
  |> list.map(fn(d) { d.message.command })
}

pub fn operator_and_monitor_test() {
  let assert Ok(password) = auth.credential("secret")
  let state =
    server.private("test", password)
    |> server.add_operator("admin", password)
    |> registered(1, "alice")
    |> registered(2, "bob")
    |> registered(3, "outsider")
  let #(state, rows) = send(state, 1, "MONITOR", ["+", "bob,charlie"])
  commands(rows, 1) |> should.equal(["730", "731"])
  let #(state, rows) = send(state, 2, "NICK", ["charlie"])
  commands(rows, 1) |> should.equal(["731", "730"])
  let #(state, rows) = send(state, 3, "KILL", ["charlie", "no"])
  commands(rows, 3) |> should.equal(["481"])
  let #(state, rows) = send(state, 3, "OPER", ["admin", "wrong"])
  commands(rows, 3) |> should.equal(["464"])
  let #(state, rows) = send(state, 3, "OPER", ["admin", "secret"])
  commands(rows, 3) |> should.equal(["381"])
  let #(state, rows) = send(state, 3, "STATS", ["u"])
  commands(rows, 3) |> should.equal(["242", "219"])
  let #(state, rows) = send(state, 1, "WHOWAS", ["bob", "1"])
  commands(rows, 1) |> should.equal(["314", "312", "369"])
  let #(state, rows) = send(state, 1, "WHOWAS", ["absent"])
  commands(rows, 1) |> should.equal(["406", "369"])
  let #(state, rows) = send(state, 3, "KILL", ["charlie", "bye"])
  commands(rows, 2) |> should.equal(["KILL"])
  commands(rows, 1) |> should.equal(["731"])
  server.connected(state, 2) |> should.be_false
  let #(state, rows) = send(state, 1, "MONITOR", ["L"])
  commands(rows, 1) |> should.equal(["732", "732", "733"])
  let #(state, _) = send(state, 1, "MONITOR", ["C"])
  let #(_, rows) = send(state, 1, "MONITOR", ["S"])
  rows |> should.equal([])
}

pub fn capability_isolation_and_long_output_test() {
  let state =
    server.new("test")
    |> registered(1, "alice")
    |> registered(2, "bob")
    |> registered(3, "carol")
  let #(state, _) =
    send(state, 1, "CAP", [
      "REQ",
      "message-tags echo-message server-time away-notify multi-prefix",
    ])
  let #(state, _) = send(state, 3, "CAP", ["REQ", "message-tags away-notify"])
  let #(state, _) = send(state, 1, "JOIN", ["#chat,#other"])
  let #(state, _) = send(state, 2, "JOIN", ["#chat,#other"])
  let #(state, _) = send(state, 3, "JOIN", ["#chat,#other"])
  let #(state, rows) = send(state, 2, "AWAY", ["out"])
  commands(rows, 1) |> should.equal(["AWAY"])
  commands(rows, 3) |> should.equal(["AWAY"])
  let #(state, _) = send(state, 3, "PART", ["#chat"])
  let #(state, rows) = send(state, 3, "JOIN", ["#chat"])
  list.any(rows, fn(d) {
    d.client == 3 && d.message.command == "AWAY" && d.message.params == ["out"]
  })
  |> should.be_true
  let tagged =
    gleam_irc.Message(
      [#("+typing", "active"), #("account", "forged")],
      Some(gleam_irc.Prefix("forged", "u", "h")),
      "TAGMSG",
      ["#chat"],
    )
  let assert Ok(#(state, rows)) = server.handle(state, 1, tagged)
  commands(rows, 2) |> should.equal([])
  commands(rows, 3) |> should.equal(["TAGMSG"])
  let assert Ok(recipient) = list.find(rows, fn(d) { d.client == 3 })
  recipient.message.tags |> should.equal([#("+typing", "active")])
  recipient.message.prefix
  |> should.equal(Some(gleam_irc.Prefix("alice", "alice", "localhost")))
  let oversized =
    gleam_irc.Message(
      [#("+test", string.concat(list.repeat("x", 4000)))],
      None,
      "PRIVMSG",
      ["bob", "too many tags"],
    )
  let assert Ok(#(state, rows)) = server.handle(state, 1, oversized)
  commands(rows, 1) |> should.equal(["417"])
  commands(rows, 2) |> should.equal([])
  let #(state, rows) =
    send(state, 1, "JOIN", ["#" <> string.concat(list.repeat("é", 25))])
  commands(rows, 1) |> should.equal(["403"])
  let #(state, _) = send(state, 1, "MODE", ["#chat", "+v", "alice"])
  let #(state, rows) = send(state, 1, "NAMES", ["#chat"])
  list.any(rows, fn(d) {
    d.message.params == ["alice", "=", "#chat", "@+alice"]
  })
  |> should.be_true
  let #(state, rows) = send(state, 2, "NAMES", ["#chat"])
  list.any(rows, fn(d) { d.message.params == ["bob", "=", "#chat", "@alice"] })
  |> should.be_true
  let #(state, rows) = send(state, 1, "WHO", ["#chat"])
  list.any(rows, fn(d) {
    d.message.command == "352" && list.contains(d.message.params, "H@+")
  })
  |> should.be_true
  let #(state, rows) =
    send(state, 1, "PRIVMSG", ["bob", string.concat(list.repeat("x", 490))])
  list.all(rows, fn(d) { result.is_ok(gleam_irc.format(d.message)) })
  |> should.be_true
  server.connected(state, 2) |> should.be_true
  let #(state, rows) = send(state, 2, "NICK", ["robert"])
  commands(rows, 1) |> should.equal(["NICK"])
  let #(state, rows) = server.disconnect(state, 2, "socket lost")
  commands(rows, 1) |> should.equal(["QUIT"])
  let assert Ok(quit) = list.find(rows, fn(d) { d.client == 1 })
  list.any(quit.message.tags, fn(tag) { tag.0 == "time" }) |> should.be_true
  let #(_, rows) = send(state, 1, "JOIN", ["0"])
  commands(rows, 1) |> should.equal(["PART", "PART"])
}

pub fn history_wire_queries_and_join_boundary_test() {
  let state =
    server.new("test") |> registered(1, "alice") |> registered(2, "bob")
  let #(state, _) = send(state, 1, "CAP", ["REQ", "batch server-time"])
  let #(state, _) = send(state, 1, "JOIN", ["#chat"])
  let #(state, _) = send(state, 2, "JOIN", ["#chat"])
  let #(state, _) = send(state, 2, "PRIVMSG", ["#chat", "one"])
  let #(state, _) = send(state, 2, "PRIVMSG", ["#chat", "two"])
  let #(state, _) = send(state, 2, "PRIVMSG", ["#chat", "three"])
  list.each(
    [
      #(["BEFORE", "#chat", "msgid=3", "10"], ["one", "two"]),
      #(["AFTER", "#chat", "msgid=1", "10"], ["two", "three"]),
      #(["AROUND", "#chat", "msgid=2", "10"], ["one", "three"]),
      #(["BETWEEN", "#chat", "msgid=1", "msgid=3", "10"], ["two"]),
      #(["LATEST", "#chat", "timestamp=2000-01-01T00:00:00Z", "10"], [
        "one",
        "two",
        "three",
      ]),
    ],
    fn(pair) {
      let #(_, rows) = send(state, 1, "CHATHISTORY", pair.0)
      commands(rows, 1) |> list.first |> should.equal(Ok("BATCH"))
      rows
      |> list.filter(fn(d) { d.message.command == "PRIVMSG" })
      |> list.map(fn(d) { list.last(d.message.params) |> result.unwrap("") })
      |> should.equal(pair.1)
    },
  )
  let #(_, rows) =
    send(state, 1, "CHATHISTORY", ["BEFORE", "#chat", "timestamp=bad", "10"])
  commands(rows, 1) |> should.equal(["FAIL"])
  let #(state, _) = send(state, 1, "PART", ["#chat"])
  let #(_, rows) = send(state, 1, "MODE", ["#chat", "+b"])
  commands(rows, 1) |> should.equal(["442"])
  let #(state, _) = send(state, 1, "JOIN", ["#chat"])
  let #(_, rows) = send(state, 1, "CHATHISTORY", ["LATEST", "#chat", "*", "10"])
  commands(rows, 1) |> should.equal(["BATCH", "BATCH"])
}

pub fn history_after_limit_applies_to_visible_messages_test() {
  let state =
    server.new("test") |> registered(1, "alice") |> registered(2, "bob")
  let #(state, _) = send(state, 1, "JOIN", ["#chat"])
  let #(state, _) = send(state, 1, "PRIVMSG", ["#chat", "before-bob-joined"])
  let #(state, _) = send(state, 2, "JOIN", ["#chat"])
  let #(state, _) = send(state, 2, "CAP", ["REQ", "batch"])
  let #(state, _) = send(state, 1, "PRIVMSG", ["#chat", "visible-to-bob"])
  list.each(
    [
      ["AFTER", "#chat", "timestamp=2000-01-01T00:00:00Z", "1"],
      ["LATEST", "#chat", "*", "1"],
    ],
    fn(params) {
      let #(_, rows) = send(state, 2, "CHATHISTORY", params)
      commands(rows, 2) |> should.equal(["BATCH", "PRIVMSG", "BATCH"])
      rows
      |> list.filter(fn(d) { d.message.command == "PRIVMSG" })
      |> list.map(fn(d) { d.message.params })
      |> should.equal([["#chat", "visible-to-bob"]])
    },
  )
}

pub fn history_references_resolve_only_visible_entries_test() {
  let state =
    server.new("test") |> registered(1, "alice") |> registered(2, "bob")
  let #(state, _) = send(state, 1, "JOIN", ["#chat"])
  let #(state, _) = send(state, 1, "PRIVMSG", ["#chat", "hidden"])
  let #(state, _) = send(state, 2, "JOIN", ["#chat"])
  let #(state, _) = send(state, 2, "CAP", ["REQ", "batch"])
  let #(state, _) = send(state, 1, "PRIVMSG", ["#chat", "visible-first"])
  let #(state, _) = send(state, 1, "PRIVMSG", ["#chat", "visible-second"])
  list.each(
    [
      ["AFTER", "#chat", "msgid=1", "1"],
      ["BEFORE", "#chat", "msgid=1", "1"],
      ["AROUND", "#chat", "msgid=1", "1"],
      ["LATEST", "#chat", "msgid=1", "1"],
      ["BETWEEN", "#chat", "msgid=1", "msgid=3", "1"],
      ["BETWEEN", "#chat", "msgid=2", "msgid=1", "1"],
      ["AFTER", "#chat", "msgid=absent", "1"],
    ],
    fn(params) {
      let #(_, rows) = send(state, 2, "CHATHISTORY", params)
      commands(rows, 2) |> should.equal(["FAIL"])
      list.map(rows, fn(d) { d.message.params })
      |> should.equal([["CHATHISTORY", "INVALID_PARAMS", "unknown message id"]])
    },
  )
  list.each(
    [
      #(["AFTER", "#chat", "msgid=2", "1"], "visible-second"),
      #(["BEFORE", "#chat", "msgid=3", "1"], "visible-first"),
      #(["AROUND", "#chat", "msgid=2", "1"], "visible-second"),
      #(
        ["BETWEEN", "#chat", "timestamp=2000-01-01T00:00:00Z", "msgid=3", "1"],
        "visible-first",
      ),
    ],
    fn(pair) {
      let #(_, rows) = send(state, 2, "CHATHISTORY", pair.0)
      commands(rows, 2) |> should.equal(["BATCH", "PRIVMSG", "BATCH"])
      rows
      |> list.filter(fn(d) { d.message.command == "PRIVMSG" })
      |> list.map(fn(d) { d.message.params })
      |> should.equal([["#chat", pair.1]])
    },
  )
  let #(state, _) = send(state, 2, "PART", ["#chat"])
  let #(state, _) = send(state, 2, "JOIN", ["#chat"])
  let #(_, rows) =
    send(state, 2, "CHATHISTORY", ["AFTER", "#chat", "msgid=2", "1"])
  commands(rows, 2) |> should.equal(["FAIL"])
}

pub fn registration_and_auth_failure_bounds_test() {
  let assert Ok(password) = auth.credential("secret")
  let state =
    server.private("test", password)
    |> server.add_account("user", password)
    |> server.attach_secure(1, True)
  let #(state, _) = send(state, 1, "CAP", ["REQ", "sasl"])
  let #(state, _) = send(state, 1, "NICK", ["alice"])
  let #(state, rows) = send(state, 1, "USER", ["alice", "0", "*", "Alice"])
  rows |> should.equal([])
  server.is_registered(state, 1) |> should.be_false
  let #(state, _) = send(state, 1, "AUTHENTICATE", ["PLAIN"])
  let #(state, rows) = send(state, 1, "AUTHENTICATE", ["*"])
  commands(rows, 1) |> should.equal(["906"])
  let #(state, _) = send(state, 1, "AUTHENTICATE", ["PLAIN"])
  let assert Ok([payload]) = sasl.plain("other", "user", "secret", True)
  let #(state, rows) = send(state, 1, "AUTHENTICATE", [payload])
  commands(rows, 1) |> should.equal(["904"])
  let #(state, _) = send(state, 1, "AUTHENTICATE", ["PLAIN"])
  let #(state, rows) = send(state, 1, "AUTHENTICATE", ["!"])
  commands(rows, 1) |> should.equal(["904"])
  let #(state, _) = send(state, 1, "AUTHENTICATE", ["PLAIN"])
  let assert Ok([payload]) = sasl.plain("", "absent", "secret", True)
  let #(state, rows) = send(state, 1, "AUTHENTICATE", [payload])
  commands(rows, 1) |> should.equal(["904"])
  let #(state, rows) = send(state, 1, "PASS", ["secret"])
  commands(rows, 1) |> should.equal(["464"])
  server.is_registered(state, 1) |> should.be_false
}

pub fn client_bounds_and_unregistered_privacy_test() {
  let state =
    list.repeat(Nil, 257)
    |> list.index_map(fn(_, index) { index })
    |> list.fold(server.new("test"), fn(state, id) { server.attach(state, id) })
  server.connected(state, 255) |> should.be_true
  server.connected(state, 256) |> should.be_false
  let state = server.new("test") |> registered(1, "alice") |> server.attach(2)
  let #(state, _) = send(state, 2, "NICK", ["pending"])
  let #(state, rows) = send(state, 1, "WHOIS", ["pending"])
  commands(rows, 1) |> should.equal(["401", "318"])
  let #(state, rows) = send(state, 1, "USERHOST", ["pending"])
  list.map(rows, fn(d) { d.message.params }) |> should.equal([["alice", ""]])
  let state = server.detach(state, 2)
  let #(_, rows) = send(state, 1, "WHOWAS", ["pending"])
  commands(rows, 1) |> should.equal(["406", "369"])
}
