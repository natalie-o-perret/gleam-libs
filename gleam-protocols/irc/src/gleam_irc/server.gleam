import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam_irc.{type Message, Message, Prefix}
import gleam_irc/auth.{type Credential}
import gleam_irc/client
import gleam_irc/history
import gleam_irc/transport.{type Socket}

pub type User {
  User(nick: String, name: String, registered: Bool, channels: List(String))
}

type Session {
  Session(
    user: User,
    realname: String,
    authorised: Bool,
    secure: Bool,
    negotiating: Bool,
    caps: List(String),
    account: String,
    sasl: Bool,
    payload: String,
    failures: Int,
    away: String,
    joined: Dict(String, Int),
    oper: Bool,
    monitor: List(String),
  )
}

type Channel {
  Channel(
    topic: String,
    flags: List(String),
    key: String,
    limit: Int,
    operators: List(Int),
    voiced: List(Int),
    invited: List(Int),
    bans: List(String),
  )
}

pub opaque type Server {
  Server(
    name: String,
    sessions: Dict(Int, Session),
    channels: Dict(String, Channel),
    password: OptionCredential,
    accounts: Dict(String, Credential),
    history: history.History,
    sequence: Int,
    whowas: List(#(User, String)),
    operators: Dict(String, Credential),
    started: Int,
  )
}

type OptionCredential {
  Public
  Private(Credential)
}

pub type Delivery {
  Delivery(client: Int, message: Message)
}

/// Explicitly unauthenticated embedding state. The daemon requires private state.
pub fn new(name: String) -> Server {
  let assert Ok(store) = history.new(2000)
  Server(
    name,
    dict.new(),
    dict.new(),
    Public,
    dict.new(),
    store,
    0,
    [],
    dict.new(),
    now_ms(),
  )
}

pub fn private(name: String, password: Credential) -> Server {
  Server(..new(name), password: Private(password))
}

pub fn add_account(
  server: Server,
  name: String,
  password: Credential,
) -> Server {
  Server(..server, accounts: dict.insert(server.accounts, name, password))
}

pub fn is_private(server: Server) -> Bool {
  case server.password {
    Private(_) -> True
    Public -> False
  }
}

pub fn add_operator(
  server: Server,
  name: String,
  password: Credential,
) -> Server {
  Server(..server, operators: dict.insert(server.operators, name, password))
}

pub fn attach(server: Server, id: Int) -> Server {
  attach_secure(server, id, False)
}

/// Set secure only after transport encryption or a trusted local transport check.
pub fn attach_secure(server: Server, id: Int, secure: Bool) -> Server {
  case dict.has_key(server.sessions, id) || dict.size(server.sessions) >= 256 {
    True -> server
    False -> {
      let authorised = case server.password {
        Public -> True
        _ -> False
      }
      put(
        server,
        id,
        Session(
          User("", "", False, []),
          "",
          authorised,
          secure,
          False,
          [],
          "",
          False,
          "",
          0,
          "",
          dict.new(),
          False,
          [],
        ),
      )
    }
  }
}

pub fn connected(server: Server, id: Int) -> Bool {
  dict.has_key(server.sessions, id)
}

pub fn is_registered(server: Server, id: Int) -> Bool {
  case dict.get(server.sessions, id) {
    Ok(s) -> s.user.registered
    _ -> False
  }
}

pub fn detach(server: Server, id: Int) -> Server {
  case dict.get(server.sessions, id) {
    Error(_) -> server
    Ok(s) -> {
      let server =
        Server(
          ..server,
          sessions: dict.delete(server.sessions, id),
          whowas: case s.user.registered {
            True -> list.take([#(s.user, s.realname), ..server.whowas], 100)
            False -> server.whowas
          },
        )
      let channels =
        dict.to_list(server.channels)
        |> list.filter_map(fn(pair) {
          case members(server, pair.0) {
            [] -> Error(Nil)
            _ ->
              Ok(#(
                pair.0,
                Channel(
                  ..pair.1,
                  operators: without(pair.1.operators, id),
                  voiced: without(pair.1.voiced, id),
                  invited: without(pair.1.invited, id),
                ),
              ))
          }
        })
        |> dict.from_list
      Server(..server, channels: channels)
    }
  }
}

pub fn disconnect(
  server: Server,
  id: Int,
  reason: String,
) -> #(Server, List(Delivery)) {
  case dict.get(server.sessions, id) {
    Error(_) -> #(server, [])
    Ok(s) -> {
      let state = detach(server, id)
      let rows =
        list.append(
          monitor_notify(server, id, s.user, False),
          peers(server, id, s.user)
            |> list.filter(fn(peer) { peer != id })
            |> list.map(fn(peer) {
              Delivery(peer, sourced(s.user, "QUIT", [reason]))
            }),
        )
      #(state, prepare(state, rows))
    }
  }
}

pub fn handle(
  server: Server,
  id: Int,
  message: Message,
) -> Result(#(Server, List(Delivery)), String) {
  use s <- result.try(
    dict.get(server.sessions, id)
    |> result.map_error(fn(_) { "unknown connection" }),
  )
  use _ <- result.try(gleam_irc.format(message))
  let output = dispatch(server, id, s, Message(..message, prefix: None))
  Ok(#(output.0, prepare(output.0, output.1)))
}

fn prepare(server: Server, deliveries: List(Delivery)) -> List(Delivery) {
  list.map(deliveries, fn(d) {
    let original_time =
      d.message.tags
      |> list.find(fn(tag) { tag.0 == "time" })
      |> result.map(fn(tag) { tag.1 })
      |> result.unwrap(timestamp())
    let other =
      list.filter(d.message.tags, fn(tag) {
        tag.0 != "time"
        && {
          !string.starts_with(tag.0, "+")
          || has_cap(server, d.client, "message-tags")
        }
      })
    let tags = case has_cap(server, d.client, "server-time") {
      True -> [#("time", original_time), ..other]
      False -> other
    }
    Delivery(d.client, fit_output(Message(..d.message, tags: tags)))
  })
}

fn dispatch(
  server: Server,
  id: Int,
  s: Session,
  message: Message,
) -> #(Server, List(Delivery)) {
  let u = s.user
  let reply = fn(code, params) {
    #(server, [numeric(server, id, u, code, params)])
  }
  case message.command, message.params {
    "PING", [token, ..] -> #(server, [
      Delivery(id, gleam_irc.message("PONG", [token])),
    ])
    "PONG", _ -> #(server, [])
    "QUIT", params ->
      disconnect(server, id, list.first(params) |> result.unwrap("Client quit"))
    "CAP", params -> capability(server, id, s, params)
    "PASS", [_] if !u.registered && s.failures >= 3 ->
      reply("464", ["Authentication attempt limit reached"])
    "PASS", [password] if !u.registered && s.failures < 3 -> {
      let valid = case server.password {
        Public -> True
        Private(c) -> auth.verify(c, password)
      }
      let s =
        Session(..s, authorised: valid, failures: case valid {
          True -> s.failures
          False -> s.failures + 1
        })
      case valid {
        True -> register(server, id, s)
        False -> #(put(server, id, s), [
          numeric(server, id, u, "464", ["Password incorrect"]),
        ])
      }
    }
    "AUTHENTICATE", [_] if !u.registered && s.account != "" ->
      reply("907", ["Already authenticated"])
    "AUTHENTICATE", [payload] if !u.registered ->
      authenticate(server, id, s, payload)
    "NICK", [nick] -> {
      case valid_nick(nick) {
        False -> reply("432", [nick, "Erroneous nickname"])
        True ->
          case find_nick(server, nick) {
            Ok(#(other, _)) if other != id ->
              reply("433", [nick, "Nickname in use"])
            _ -> {
              let notices = case u.registered {
                True ->
                  peers(server, id, u)
                  |> list.map(fn(peer) {
                    Delivery(peer, sourced(u, "NICK", [nick]))
                  })
                False -> []
              }
              let server = case u.registered {
                True ->
                  Server(
                    ..server,
                    whowas: list.take([#(u, s.realname), ..server.whowas], 100),
                  )
                False -> server
              }
              let output =
                register(server, id, Session(..s, user: User(..u, nick: nick)))
              let monitor = case
                u.registered
                && gleam_irc.casefold(u.nick) != gleam_irc.casefold(nick)
              {
                True ->
                  list.append(
                    monitor_notify(server, id, u, False),
                    monitor_notify(output.0, id, User(..u, nick: nick), True),
                  )
                False -> []
              }
              #(output.0, list.append(notices, list.append(monitor, output.1)))
            }
          }
      }
    }
    "USER", [name, _, _, realname] if !u.registered -> {
      case valid_user(name) {
        True ->
          register(
            server,
            id,
            Session(..s, user: User(..u, name: name), realname: realname),
          )
        False -> reply("461", ["USER", "Invalid username"])
      }
    }
    _, _ if !u.registered -> reply("451", ["Register first"])
    "PASS", _ | "USER", _ -> reply("462", ["Already registered"])
    "JOIN", ["0"] ->
      list.fold(u.channels, #(server, []), fn(acc, channel) {
        let assert Ok(current) = dict.get(acc.0.sessions, id)
        let output =
          part(acc.0, id, current, channel, [channel, "Leaving all channels"])
        #(output.0, list.append(acc.1, output.1))
      })
    "JOIN", [targets, ..] ->
      list.fold(
        string.split(targets, ",")
          |> list.index_map(fn(target, index) { #(target, index) }),
        #(server, []),
        fn(acc, pair) {
          let keys = case message.params {
            [_, keys, ..] -> string.split(keys, ",")
            _ -> []
          }
          let key = list.drop(keys, pair.1) |> list.first |> result.unwrap("")
          let output = join(acc.0, id, pair.0, key)
          #(output.0, list.append(acc.1, output.1))
        },
      )
    "PART", [targets, ..] ->
      list.fold(string.split(targets, ","), #(server, []), fn(acc, target) {
        let assert Ok(current) = dict.get(acc.0.sessions, id)
        let output =
          part(acc.0, id, current, target, [
            target,
            ..list.drop(message.params, 1)
          ])
        #(output.0, list.append(acc.1, output.1))
      })
    "PRIVMSG", [target, text] | "NOTICE", [target, text] ->
      list.fold(string.split(target, ","), #(server, []), fn(acc, target) {
        let output =
          send_message(
            acc.0,
            id,
            s,
            message.command,
            target,
            text,
            message.tags,
          )
        #(output.0, list.append(acc.1, output.1))
      })
    "NOTICE", _ -> #(server, [])
    "TAGMSG", [target] ->
      case
        has_cap(server, id, "message-tags")
        && list.any(message.tags, fn(tag) { string.starts_with(tag.0, "+") })
      {
        False -> #(server, [])
        True -> send_message(server, id, s, "TAGMSG", target, "", message.tags)
      }
    "MODE", [target, ..] ->
      channel_mode(server, id, s, target, list.drop(message.params, 1))
    "TOPIC", [target, ..] ->
      topic(server, id, s, target, list.drop(message.params, 1))
    "NAMES", [target] -> #(
      server,
      names(server, id, u, gleam_irc.casefold(target)),
    )
    "LIST", _ -> {
      let rows =
        dict.to_list(server.channels)
        |> list.filter(fn(pair) {
          !list.contains(pair.1.flags, "s") || list.contains(u.channels, pair.0)
        })
        |> list.map(fn(pair) {
          numeric(server, id, u, "322", [
            pair.0,
            int.to_string(list.length(members(server, pair.0))),
            pair.1.topic,
          ])
        })
      #(server, [
        numeric(server, id, u, "321", ["Channel", "Users Name"]),
        ..list.append(rows, [numeric(server, id, u, "323", ["End of LIST"])])
      ])
    }
    "KICK", [target, nick, ..] ->
      kick(server, id, s, target, nick, message.params)
    "INVITE", [nick, target] -> invite(server, id, s, nick, target)
    "WHOIS", [nick] -> whois(server, id, s, nick)
    "WHOWAS", [nick] -> whowas(server, id, s, nick, 100)
    "WHOWAS", [nick, count] ->
      case int.parse(count) {
        Ok(n) if n > 0 && n <= 100 -> whowas(server, id, s, nick, n)
        _ -> reply("461", ["WHOWAS", "Count must be 1..100"])
      }
    "WHO", [target] -> who(server, id, s, target)
    "AWAY", params -> {
      let away = list.first(params) |> result.unwrap("")
      let server = put(server, id, Session(..s, away: away))
      let notices =
        peers(server, id, u)
        |> list.filter(fn(peer) {
          peer != id && has_cap(server, peer, "away-notify")
        })
        |> list.map(fn(peer) {
          Delivery(
            peer,
            sourced(u, "AWAY", case away {
              "" -> []
              _ -> [away]
            }),
          )
        })
      #(server, [
        numeric(
          server,
          id,
          u,
          case away {
            "" -> "305"
            _ -> "306"
          },
          ["Away state updated"],
        ),
        ..notices
      ])
    }
    "ISON", nicks ->
      reply("303", [
        nicks
        |> list.filter(fn(nick) { registered_nick(server, nick) })
        |> string.join(" "),
      ])
    "USERHOST", nicks ->
      reply("302", [
        nicks
        |> list.take(5)
        |> list.filter(fn(nick) { registered_nick(server, nick) })
        |> list.filter_map(fn(nick) {
          use pair <- result.map(find_nick(server, nick))
          pair.1.user.nick
          <> case pair.1.oper {
            True -> "*"
            False -> ""
          }
          <> "="
          <> case pair.1.away {
            "" -> "+"
            _ -> "-"
          }
          <> pair.1.user.name
          <> "@localhost"
        })
        |> string.join(" "),
      ])
    "CHATHISTORY", params -> chat_history(server, id, s, params)
    "MONITOR", params -> monitor(server, id, s, params)
    "OPER", [name, password] -> oper(server, id, s, name, password)
    "KILL", [nick, reason] ->
      case s.oper, find_nick(server, nick) {
        False, _ -> reply("481", ["Operator privileges required"])
        True, Ok(#(peer, victim)) if victim.user.registered -> {
          let output = disconnect(server, peer, "Killed: " <> reason)
          #(output.0, [
            Delivery(peer, sourced(u, "KILL", [nick, reason])),
            ..output.1
          ])
        }
        _, _ -> reply("401", [nick, "No such nick"])
      }
    "WALLOPS", [text] ->
      case s.oper {
        False -> reply("481", ["Operator privileges required"])
        True -> #(
          server,
          dict.to_list(server.sessions)
            |> list.filter(fn(pair) { pair.1.oper })
            |> list.map(fn(pair) {
              Delivery(pair.0, sourced(u, "WALLOPS", [text]))
            }),
        )
      }
    "ADMIN", _ -> reply("423", [server.name, "No admin information configured"])
    "INFO", _ -> #(server, [
      numeric(server, id, u, "371", ["gleam_irc 0.1.0, MIT licensed"]),
      numeric(server, id, u, "374", ["End of INFO"]),
    ])
    "STATS", ["u"] ->
      case s.oper {
        False -> reply("481", ["Operator privileges required"])
        True -> #(server, [
          numeric(server, id, u, "242", [
            "Server Up "
            <> int.to_string(int.max(0, { now_ms() - server.started } / 1000))
            <> " seconds",
          ]),
          numeric(server, id, u, "219", ["u", "End of STATS"]),
        ])
      }
    "MOTD", _ -> reply("422", ["No MOTD configured"])
    "STATS", _ -> reply("421", ["STATS", "Only the u selector is supported"])
    "LUSERS", _ -> {
      let users =
        dict.values(server.sessions)
        |> list.filter(fn(session) { session.user.registered })
        |> list.length
      let operators =
        dict.values(server.sessions)
        |> list.filter(fn(session) { session.oper })
        |> list.length
      #(server, [
        numeric(server, id, u, "251", [
          "There are " <> int.to_string(users) <> " users on 1 server",
        ]),
        numeric(server, id, u, "252", [
          int.to_string(operators),
          "Operators online",
        ]),
        numeric(server, id, u, "253", [
          int.to_string(dict.size(server.sessions) - users),
          "Unknown connections",
        ]),
        numeric(server, id, u, "254", [
          int.to_string(dict.size(server.channels)),
          "Channels formed",
        ]),
        numeric(server, id, u, "255", [
          "I have " <> int.to_string(users) <> " clients and 0 peer servers",
        ]),
      ])
    }
    "VERSION", _ -> reply("351", ["gleam_irc-0.1.0", server.name, "IRC server"])
    "TIME", _ -> reply("391", [server.name, timestamp()])
    _, _ ->
      reply("421", [message.command, "Unknown command or invalid parameters"])
  }
}

fn put(server: Server, id: Int, session: Session) -> Server {
  Server(..server, sessions: dict.insert(server.sessions, id, session))
}

fn numeric(
  server: Server,
  id: Int,
  user: User,
  code: String,
  params: List(String),
) -> Delivery {
  Delivery(
    id,
    Message([], Some(Prefix(server.name, "", "")), code, [
      case user.nick {
        "" -> "*"
        _ -> user.nick
      },
      ..params
    ]),
  )
}

fn register(server: Server, id: Int, s: Session) -> #(Server, List(Delivery)) {
  let ready =
    !s.user.registered
    && s.user.nick != ""
    && s.user.name != ""
    && !s.negotiating
  let welcome = ready && s.authorised
  let s =
    Session(..s, user: User(..s.user, registered: s.user.registered || welcome))
  let server = put(server, id, s)
  #(server, case ready, welcome {
    True, True -> [
      numeric(server, id, s.user, "001", ["Welcome to " <> server.name]),
      ..monitor_notify(server, id, s.user, True)
    ]
    True, False -> [
      numeric(server, id, s.user, "464", ["Authentication required"]),
    ]
    _, _ -> []
  })
}

fn capabilities(server: Server, s: Session) -> List(String) {
  let base = [
    "message-tags",
    "echo-message",
    "multi-prefix",
    "away-notify",
    "server-time",
    "batch",
  ]
  case s.secure && dict.size(server.accounts) > 0 {
    True -> ["sasl", ..base]
    False -> base
  }
}

fn capability(
  server: Server,
  id: Int,
  s: Session,
  params: List(String),
) -> #(Server, List(Delivery)) {
  let respond = fn(subcommand, text) {
    Delivery(
      id,
      gleam_irc.message("CAP", [
        case s.user.nick {
          "" -> "*"
          _ -> s.user.nick
        },
        subcommand,
        text,
      ]),
    )
  }
  case params {
    ["LS", ..] -> #(
      put(server, id, Session(..s, negotiating: !s.user.registered)),
      [respond("LS", string.join(capabilities(server, s), " "))],
    )
    ["LIST"] -> #(server, [respond("LIST", string.join(s.caps, " "))])
    ["REQ", text] -> {
      let requested = string.split(text, " ")
      let valid =
        list.all(requested, fn(cap) {
          let name = case cap {
            "-" <> name -> name
            _ -> cap
          }
          list.contains(capabilities(server, s), name)
        })
      case valid {
        False -> #(server, [respond("NAK", text)])
        True -> {
          let caps =
            list.fold(requested, s.caps, fn(caps, cap) {
              case cap {
                "-" <> name -> without(caps, name)
                _ -> list.unique([cap, ..caps])
              }
            })
          #(
            put(
              server,
              id,
              Session(..s, caps: caps, negotiating: !s.user.registered),
            ),
            [respond("ACK", text)],
          )
        }
      }
    }
    ["END"] -> register(server, id, Session(..s, negotiating: False))
    _ -> #(server, [numeric(server, id, s.user, "410", ["Invalid CAP command"])])
  }
}

fn authenticate(
  server: Server,
  id: Int,
  s: Session,
  payload: String,
) -> #(Server, List(Delivery)) {
  let fail = fn(text) {
    #(
      put(
        server,
        id,
        Session(..s, sasl: False, payload: "", failures: s.failures + 1),
      ),
      [numeric(server, id, s.user, "904", [text])],
    )
  }
  case s.secure && has_cap(server, id, "sasl") && s.failures < 3 {
    False -> fail("SASL unavailable")
    True ->
      case payload, s.sasl {
        "*", _ -> #(put(server, id, Session(..s, sasl: False, payload: "")), [
          numeric(server, id, s.user, "906", ["SASL aborted"]),
        ])
        "PLAIN", False -> #(
          put(server, id, Session(..s, sasl: True, payload: "")),
          [Delivery(id, gleam_irc.message("AUTHENTICATE", ["+"]))],
        )
        _, False -> fail("Unsupported SASL mechanism")
        _, True -> {
          let chunk = case payload {
            "+" -> ""
            _ -> payload
          }
          let accumulated = s.payload <> chunk
          case string.length(chunk) > 400 || string.length(accumulated) > 2048 {
            True -> fail("SASL payload too large")
            False ->
              case string.length(chunk) == 400 {
                True -> #(
                  put(server, id, Session(..s, payload: accumulated)),
                  [],
                )
                False ->
                  case decode_plain(accumulated) {
                    Ok(#(authz, name, password)) -> {
                      let valid = case dict.get(server.accounts, name) {
                        Ok(c) ->
                          auth.verify(c, password)
                          && { authz == "" || authz == name }
                        Error(_) -> {
                          // Unknown users do the same password work as known users.
                          case server.password {
                            Private(c) -> {
                              let _ = auth.verify(c, password)
                              False
                            }
                            Public -> {
                              let assert Ok(dummy) =
                                list.first(dict.values(server.accounts))
                              let _ = auth.verify(dummy, password)
                              False
                            }
                          }
                        }
                      }
                      case valid {
                        False -> fail("Invalid credentials")
                        True -> #(
                          put(
                            server,
                            id,
                            Session(
                              ..s,
                              authorised: True,
                              account: name,
                              sasl: False,
                              payload: "",
                            ),
                          ),
                          [
                            numeric(server, id, s.user, "900", [
                              s.user.nick <> "!" <> s.user.name <> "@localhost",
                              name,
                              "Logged in",
                            ]),
                            numeric(server, id, s.user, "903", [
                              "SASL authentication successful",
                            ]),
                          ],
                        )
                      }
                    }
                    Error(_) -> fail("Invalid SASL payload")
                  }
              }
          }
        }
      }
  }
}

fn join(
  server: Server,
  id: Int,
  target: String,
  key: String,
) -> #(Server, List(Delivery)) {
  let assert Ok(s) = dict.get(server.sessions, id)
  let channel = gleam_irc.casefold(target)
  let ch =
    result.unwrap(
      dict.get(server.channels, channel),
      Channel("", ["n", "t"], "", 0, [id], [], [], []),
    )
  let error = case
    valid_channel(channel),
    list.length(s.user.channels) >= 100,
    ch.key != "" && ch.key != key,
    ch.limit > 0 && list.length(members(server, channel)) >= ch.limit
  {
    False, _, _, _ -> Some(#("403", "Invalid channel"))
    _, True, _, _ -> Some(#("405", "Too many channels"))
    _, _, True, _ -> Some(#("475", "Bad channel key"))
    _, _, _, True -> Some(#("471", "Channel full"))
    _, _, _, _ -> None
  }
  let error = case error {
    Some(_) -> error
    None ->
      case
        list.any(ch.bans, fn(mask) {
          mask_matches(mask, s.user.nick <> "!" <> s.user.name <> "@localhost")
        })
      {
        True -> Some(#("474", "Banned from channel"))
        False ->
          case list.contains(ch.flags, "i") && !list.contains(ch.invited, id) {
            True -> Some(#("473", "Invite only"))
            False -> None
          }
      }
  }
  case list.contains(s.user.channels, channel), error {
    True, _ -> #(server, [])
    _, Some(#(code, text)) -> #(server, [
      numeric(server, id, s.user, code, [channel, text]),
    ])
    _, None -> {
      let user = User(..s.user, channels: [channel, ..s.user.channels])
      let server =
        put(
          server,
          id,
          Session(
            ..s,
            user: user,
            joined: dict.insert(s.joined, channel, server.sequence),
          ),
        )
      let server =
        Server(
          ..server,
          channels: dict.insert(
            server.channels,
            channel,
            Channel(..ch, invited: without(ch.invited, id)),
          ),
        )
      #(
        server,
        list.append(
          broadcast(server, channel, sourced(user, "JOIN", [channel])),
          list.append(
            case ch.topic {
              "" -> []
              _ -> [numeric(server, id, user, "332", [channel, ch.topic])]
            },
            list.append(
              names(server, id, user, channel),
              join_away(server, id, s, channel),
            ),
          ),
        ),
      )
    }
  }
}

fn join_away(
  server: Server,
  id: Int,
  s: Session,
  channel: String,
) -> List(Delivery) {
  members(server, channel)
  |> list.filter(fn(pair) { pair.0 != id })
  |> list.flat_map(fn(pair) {
    let existing = case
      has_cap(server, id, "away-notify") && pair.1.away != ""
    {
      True -> [Delivery(id, sourced(pair.1.user, "AWAY", [pair.1.away]))]
      False -> []
    }
    case s.away != "" && has_cap(server, pair.0, "away-notify") {
      True -> [Delivery(pair.0, sourced(s.user, "AWAY", [s.away])), ..existing]
      False -> existing
    }
  })
}

fn channel_prefix(
  server: Server,
  channel: String,
  id: Int,
  multi: Bool,
) -> String {
  case dict.get(server.channels, channel) {
    Error(_) -> ""
    Ok(ch) ->
      case
        list.contains(ch.operators, id),
        list.contains(ch.voiced, id),
        multi
      {
        True, True, True -> "@+"
        True, _, _ -> "@"
        _, True, _ -> "+"
        _, _, _ -> ""
      }
  }
}

fn part(
  server: Server,
  id: Int,
  s: Session,
  target: String,
  params: List(String),
) -> #(Server, List(Delivery)) {
  let channel = gleam_irc.casefold(target)
  case list.contains(s.user.channels, channel) {
    False -> #(server, [
      numeric(server, id, s.user, "442", [channel, "Not on channel"]),
    ])
    True -> #(
      remove_member(server, id, s, channel),
      broadcast(server, channel, sourced(s.user, "PART", params)),
    )
  }
}

fn remove_member(
  server: Server,
  id: Int,
  s: Session,
  channel: String,
) -> Server {
  let server =
    put(
      server,
      id,
      Session(
        ..s,
        user: User(..s.user, channels: without(s.user.channels, channel)),
        joined: dict.delete(s.joined, channel),
      ),
    )
  case dict.get(server.channels, channel) {
    Error(_) -> server
    Ok(ch) ->
      Server(..server, channels: case members(server, channel) {
        [] -> dict.delete(server.channels, channel)
        _ ->
          dict.insert(
            server.channels,
            channel,
            Channel(
              ..ch,
              operators: without(ch.operators, id),
              voiced: without(ch.voiced, id),
            ),
          )
      })
  }
}

fn send_message(
  server: Server,
  id: Int,
  s: Session,
  command: String,
  target: String,
  text: String,
  tags: List(#(String, String)),
) -> #(Server, List(Delivery)) {
  let target = gleam_irc.casefold(target)
  let message =
    sourced(s.user, command, case command {
      "TAGMSG" -> [target]
      _ -> [target, text]
    })
  let tags = case has_cap(server, id, "message-tags") {
    True -> list.filter(tags, fn(tag) { string.starts_with(tag.0, "+") })
    False -> []
  }
  let message = Message(..message, tags: [#("time", timestamp()), ..tags])
  let tags_fit = case gleam_irc.format(Message(tags, None, "PING", [])) {
    Ok(wire) -> bit_array.byte_size(bit_array.from_string(wire)) <= 4000
    Error(_) -> False
  }
  let outcome = case tags_fit, is_channel(target) {
    False, _ -> Error(#("417", "Client tags exceed forwarding limit"))
    True, True ->
      case dict.get(server.channels, target) {
        Error(_) -> Error(#("403", "No such channel"))
        Ok(ch) -> {
          let member = list.contains(s.user.channels, target)
          let privileged =
            list.contains(ch.operators, id) || list.contains(ch.voiced, id)
          case
            { list.contains(ch.flags, "n") && !member }
            || { list.contains(ch.flags, "m") && !privileged }
            || list.any(ch.bans, fn(mask) {
              mask_matches(
                mask,
                s.user.nick <> "!" <> s.user.name <> "@localhost",
              )
            })
          {
            True -> Error(#("404", "Cannot send to channel"))
            False ->
              Ok(
                broadcast(server, target, message)
                |> list.filter(fn(d) { d.client != id }),
              )
          }
        }
      }
    True, False ->
      case find_nick(server, target) {
        Ok(#(peer, recipient)) if recipient.user.registered ->
          Ok([Delivery(peer, message)])
        _ -> Error(#("401", "No such nick"))
      }
  }
  case outcome {
    Error(#(code, text)) -> #(server, case command {
      "NOTICE" -> []
      _ -> [numeric(server, id, s.user, code, [target, text])]
    })
    Ok(deliveries) -> {
      let deliveries = case command {
        "TAGMSG" ->
          list.filter(deliveries, fn(d) {
            has_cap(server, d.client, "message-tags")
          })
        _ -> deliveries
      }
      let deliveries = case
        has_cap(server, id, "echo-message")
        && !list.any(deliveries, fn(d) { d.client == id })
      {
        True -> [Delivery(id, message), ..deliveries]
        False -> deliveries
      }
      let deliveries = case command, find_nick(server, target) {
        "PRIVMSG", Ok(#(_, peer)) if peer.away != "" -> [
          numeric(server, id, s.user, "301", [peer.user.nick, peer.away]),
          ..deliveries
        ]
        _, _ -> deliveries
      }
      let sequence = server.sequence + 1
      let store = case is_channel(target) && command == "PRIVMSG" {
        True ->
          history.append(
            server.history,
            history.Entry(now_ms(), int.to_string(sequence), target, message),
          )
        False -> server.history
      }
      #(Server(..server, sequence: sequence, history: store), deliveries)
    }
  }
}

fn topic(
  server: Server,
  id: Int,
  s: Session,
  target: String,
  params: List(String),
) -> #(Server, List(Delivery)) {
  let channel = gleam_irc.casefold(target)
  case
    dict.get(server.channels, channel),
    list.contains(s.user.channels, channel)
  {
    _, False -> #(server, [
      numeric(server, id, s.user, "442", [channel, "Not on channel"]),
    ])
    Ok(ch), True ->
      case params {
        [] -> #(server, [
          numeric(
            server,
            id,
            s.user,
            case ch.topic {
              "" -> "331"
              _ -> "332"
            },
            [channel, ch.topic],
          ),
        ])
        [text] ->
          case
            list.contains(ch.flags, "t") && !list.contains(ch.operators, id)
          {
            True -> #(server, [
              numeric(server, id, s.user, "482", [
                channel,
                "Channel operator required",
              ]),
            ])
            False -> {
              let server =
                Server(
                  ..server,
                  channels: dict.insert(
                    server.channels,
                    channel,
                    Channel(..ch, topic: text),
                  ),
                )
              #(
                server,
                broadcast(
                  server,
                  channel,
                  sourced(s.user, "TOPIC", [channel, text]),
                ),
              )
            }
          }
        _ -> #(server, [
          numeric(server, id, s.user, "461", ["TOPIC", "Invalid parameters"]),
        ])
      }
    _, _ -> #(server, [])
  }
}

fn names(
  server: Server,
  id: Int,
  user: User,
  channel: String,
) -> List(Delivery) {
  let end = numeric(server, id, user, "366", [channel, "End of NAMES"])
  case dict.get(server.channels, channel) {
    Error(_) -> [end]
    Ok(ch) ->
      case
        list.contains(ch.flags, "s") && !list.contains(user.channels, channel)
      {
        True -> [end]
        False -> {
          // One name per numeric keeps a full channel within IRC line limits.
          let rows =
            members(server, channel)
            |> list.map(fn(pair) {
              let prefix =
                channel_prefix(
                  server,
                  channel,
                  pair.0,
                  has_cap(server, id, "multi-prefix"),
                )
              numeric(server, id, user, "353", [
                "=",
                channel,
                prefix <> pair.1.user.nick,
              ])
            })
          list.append(rows, [end])
        }
      }
  }
}

fn channel_mode(
  server: Server,
  id: Int,
  s: Session,
  target: String,
  params: List(String),
) -> #(Server, List(Delivery)) {
  let channel = gleam_irc.casefold(target)
  case dict.get(server.channels, channel) {
    Error(_) -> #(server, [
      numeric(server, id, s.user, "403", [channel, "No such channel"]),
    ])
    Ok(ch) ->
      case params, list.contains(s.user.channels, channel) {
        _, False -> #(server, [
          numeric(server, id, s.user, "442", [channel, "Not on channel"]),
        ])
        [], True -> {
          let key = case ch.key {
            "" -> []
            _ -> [ch.key]
          }
          let limit = case ch.limit {
            0 -> []
            _ -> [int.to_string(ch.limit)]
          }
          let flags =
            "+"
            <> string.join(ch.flags, "")
            <> case key {
              [] -> ""
              _ -> "k"
            }
            <> case limit {
              [] -> ""
              _ -> "l"
            }
          #(server, [
            numeric(server, id, s.user, "324", [
              channel,
              flags,
              ..list.append(key, limit)
            ]),
          ])
        }
        ["+b"], True | ["b"], True -> {
          let rows =
            ch.bans
            |> list.map(fn(mask) {
              numeric(server, id, s.user, "367", [channel, mask])
            })
          #(
            server,
            list.append(rows, [
              numeric(server, id, s.user, "368", [channel, "End of ban list"]),
            ]),
          )
        }
        [changes, ..args], True ->
          case
            list.contains(ch.operators, id)
            && list.contains(s.user.channels, channel)
          {
            False -> #(server, [
              numeric(server, id, s.user, "482", [
                channel,
                "Channel operator required",
              ]),
            ])
            True ->
              apply_modes(
                server,
                id,
                s,
                channel,
                string.to_graphemes(changes),
                args,
                True,
                [],
              )
          }
      }
  }
}

fn apply_modes(
  server: Server,
  id: Int,
  s: Session,
  channel: String,
  modes: List(String),
  args: List(String),
  adding: Bool,
  output: List(Delivery),
) -> #(Server, List(Delivery)) {
  case modes {
    [] -> #(server, output)
    ["+", ..rest] ->
      apply_modes(server, id, s, channel, rest, args, True, output)
    ["-", ..rest] ->
      apply_modes(server, id, s, channel, rest, args, False, output)
    [flag, ..rest] -> {
      let assert Ok(ch) = dict.get(server.channels, channel)
      let needs_arg =
        list.contains(["o", "v", "b", "k"], flag) || { flag == "l" && adding }
      let arg = list.first(args) |> result.unwrap("")
      let arg_bytes = bit_array.byte_size(bit_array.from_string(arg))
      let valid_key =
        arg != ""
        && arg_bytes <= 64
        && !list.any([" ", ",", ":", "\u{7}"], fn(c) { string.contains(arg, c) })
      let next_args = case needs_arg {
        True -> list.drop(args, 1)
        False -> args
      }
      let update = case flag {
        "n" | "t" | "i" | "m" | "s" ->
          Ok(Channel(..ch, flags: toggle(ch.flags, flag, adding)))
        "k" if valid_key ->
          Ok(
            Channel(..ch, key: case adding {
              True -> arg
              False -> ""
            }),
          )
        "l" ->
          case adding, int.parse(arg) {
            False, _ -> Ok(Channel(..ch, limit: 0))
            True, Ok(n) if n > 0 && n <= 256 -> Ok(Channel(..ch, limit: n))
            _, _ -> Error(#("696", "Invalid channel limit"))
          }
        "b" if arg != "" && arg_bytes <= 128 ->
          case list.length(ch.bans) < 100 || !adding {
            True -> Ok(Channel(..ch, bans: toggle(ch.bans, arg, adding)))
            False -> Error(#("478", "Ban list full"))
          }
        "o" | "v" ->
          case find_nick(server, arg) {
            Ok(#(peer, member)) ->
              case list.contains(member.user.channels, channel) {
                False -> Error(#("441", "User not on channel"))
                True ->
                  case flag {
                    "o" ->
                      Ok(
                        Channel(
                          ..ch,
                          operators: toggle(ch.operators, peer, adding),
                        ),
                      )
                    _ ->
                      Ok(Channel(..ch, voiced: toggle(ch.voiced, peer, adding)))
                  }
              }
            Error(_) -> Error(#("401", "No such nick"))
          }
        _ -> Error(#("472", "Unknown mode or missing parameter"))
      }
      let #(server, rows) = case update {
        Error(#(code, text)) -> #(server, [
          numeric(server, id, s.user, code, [channel, flag, text]),
        ])
        Ok(ch) -> {
          let server =
            Server(
              ..server,
              channels: dict.insert(server.channels, channel, ch),
            )
          let params = [
            channel,
            case adding {
              True -> "+"
              False -> "-"
            }
              <> flag,
          ]
          let params = case needs_arg {
            True -> list.append(params, [arg])
            False -> params
          }
          #(server, broadcast(server, channel, sourced(s.user, "MODE", params)))
        }
      }
      apply_modes(
        server,
        id,
        s,
        channel,
        rest,
        next_args,
        adding,
        list.append(output, rows),
      )
    }
  }
}

fn kick(
  server: Server,
  id: Int,
  s: Session,
  target: String,
  nick: String,
  params: List(String),
) -> #(Server, List(Delivery)) {
  let channel = gleam_irc.casefold(target)
  case dict.get(server.channels, channel), find_nick(server, nick) {
    Ok(ch), Ok(#(peer, member)) ->
      case
        list.contains(ch.operators, id)
        && list.contains(s.user.channels, channel)
      {
        False -> #(server, [
          numeric(server, id, s.user, "482", [
            channel,
            "Channel operator required",
          ]),
        ])
        True ->
          case list.contains(member.user.channels, channel) {
            False -> #(server, [
              numeric(server, id, s.user, "441", [
                nick,
                channel,
                "User not on channel",
              ]),
            ])
            True -> #(
              remove_member(server, peer, member, channel),
              broadcast(server, channel, sourced(s.user, "KICK", params)),
            )
          }
      }
    _, _ -> #(server, [
      numeric(server, id, s.user, "401", [nick, "No such nick or channel"]),
    ])
  }
}

fn invite(
  server: Server,
  id: Int,
  s: Session,
  nick: String,
  target: String,
) -> #(Server, List(Delivery)) {
  let channel = gleam_irc.casefold(target)
  case dict.get(server.channels, channel), find_nick(server, nick) {
    Ok(ch), Ok(#(peer, member)) ->
      case
        list.contains(s.user.channels, channel)
        && list.contains(ch.operators, id)
      {
        False -> #(server, [
          numeric(server, id, s.user, "482", [
            channel,
            "Channel operator required",
          ]),
        ])
        True ->
          case list.contains(member.user.channels, channel) {
            True -> #(server, [
              numeric(server, id, s.user, "443", [
                nick,
                channel,
                "Already on channel",
              ]),
            ])
            False -> {
              let server =
                Server(
                  ..server,
                  channels: dict.insert(
                    server.channels,
                    channel,
                    Channel(..ch, invited: list.unique([peer, ..ch.invited])),
                  ),
                )
              #(server, [
                numeric(server, id, s.user, "341", [nick, channel]),
                Delivery(peer, sourced(s.user, "INVITE", [nick, channel])),
              ])
            }
          }
      }
    _, _ -> #(server, [
      numeric(server, id, s.user, "401", [nick, "No such nick or channel"]),
    ])
  }
}

fn whowas(
  server: Server,
  id: Int,
  s: Session,
  nick: String,
  limit: Int,
) -> #(Server, List(Delivery)) {
  let rows =
    server.whowas
    |> list.filter(fn(old) {
      gleam_irc.casefold(old.0.nick) == gleam_irc.casefold(nick)
    })
    |> list.take(limit)
    |> list.flat_map(fn(old) {
      [
        numeric(server, id, s.user, "314", [
          old.0.nick,
          old.0.name,
          "localhost",
          "*",
          old.1,
        ]),
        numeric(server, id, s.user, "312", [
          old.0.nick,
          server.name,
          "IRC server",
        ]),
      ]
    })
  let rows = case rows {
    [] -> [
      numeric(server, id, s.user, "406", [nick, "No such historical nick"]),
    ]
    _ -> rows
  }
  #(
    server,
    list.append(rows, [
      numeric(server, id, s.user, "369", [nick, "End of WHOWAS"]),
    ]),
  )
}

fn whois(
  server: Server,
  id: Int,
  s: Session,
  nick: String,
) -> #(Server, List(Delivery)) {
  let rows = case find_nick(server, nick) {
    Ok(#(_, peer)) if !peer.user.registered -> [
      numeric(server, id, s.user, "401", [nick, "No such nick"]),
    ]
    Error(_) -> [numeric(server, id, s.user, "401", [nick, "No such nick"])]
    Ok(#(_, peer)) -> {
      let channels =
        peer.user.channels
        |> list.filter(fn(channel) {
          case dict.get(server.channels, channel) {
            Ok(ch) ->
              !list.contains(ch.flags, "s")
              || list.contains(s.user.channels, channel)
            _ -> False
          }
        })
      let rows = [
        numeric(server, id, s.user, "311", [
          peer.user.nick,
          peer.user.name,
          "localhost",
          "*",
          peer.realname,
        ]),
        numeric(server, id, s.user, "312", [
          peer.user.nick,
          server.name,
          "IRC server",
        ]),
      ]
      let rows =
        list.append(
          rows,
          list.map(channels, fn(channel) {
            numeric(server, id, s.user, "319", [peer.user.nick, channel])
          }),
        )
      let rows = case peer.account {
        "" -> rows
        _ -> [
          numeric(server, id, s.user, "330", [
            peer.user.nick,
            peer.account,
            "Logged in as",
          ]),
          ..rows
        ]
      }
      case peer.away {
        "" -> rows
        _ -> [
          numeric(server, id, s.user, "301", [peer.user.nick, peer.away]),
          ..rows
        ]
      }
    }
  }
  #(
    server,
    list.append(rows, [
      numeric(server, id, s.user, "318", [nick, "End of WHOIS"]),
    ]),
  )
}

fn who(
  server: Server,
  id: Int,
  s: Session,
  target: String,
) -> #(Server, List(Delivery)) {
  let matches = case is_channel(target) {
    True ->
      case dict.get(server.channels, gleam_irc.casefold(target)) {
        Ok(ch) ->
          case
            !list.contains(ch.flags, "s")
            || list.contains(s.user.channels, gleam_irc.casefold(target))
          {
            True -> members(server, gleam_irc.casefold(target))
            False -> []
          }
        _ -> []
      }
    False ->
      case find_nick(server, target) {
        Ok(pair) if pair.1.user.registered -> [pair]
        _ -> []
      }
  }
  let rows =
    list.map(matches, fn(pair) {
      numeric(server, id, s.user, "352", [
        target,
        pair.1.user.name,
        "localhost",
        server.name,
        pair.1.user.nick,
        {
          case pair.1.away {
            "" -> "H"
            _ -> "G"
          }
        }
          <> channel_prefix(
          server,
          gleam_irc.casefold(target),
          pair.0,
          has_cap(server, id, "multi-prefix"),
        ),
        "0 " <> pair.1.realname,
      ])
    })
  #(
    server,
    list.append(rows, [
      numeric(server, id, s.user, "315", [target, "End of WHO"]),
    ]),
  )
}

fn chat_history(
  server: Server,
  id: Int,
  s: Session,
  params: List(String),
) -> #(Server, List(Delivery)) {
  let fail = fn(text) {
    #(server, [
      Delivery(
        id,
        gleam_irc.message("FAIL", ["CHATHISTORY", "INVALID_PARAMS", text]),
      ),
    ])
  }
  let selected = {
    use request <- result.try(history_request(params))
    let #(target, query, limit) = request
    use joined <- result.try(
      dict.get(s.joined, target)
      |> result.map_error(fn(_) { "Join the channel first" }),
    )
    use _ <- result.try(case has_cap(server, id, "batch") {
      True -> Ok(Nil)
      False -> Error("Enable batch first")
    })
    use selection <- result.try(history.select(
      history.filter(server.history, fn(entry) {
        int.parse(entry.id) |> result.unwrap(0) > joined
      }),
      target,
      query,
      limit,
    ))
    Ok(#(target, selection.0))
  }
  case selected {
    Error(text) -> fail(text)
    Ok(#(target, entries)) -> {
      let batch = "h" <> int.to_string(server.sequence)
      let rows =
        list.map(entries, fn(entry) {
          Delivery(
            id,
            Message(..entry.message, tags: [
              #("batch", batch),
              #("msgid", entry.id),
              ..entry.message.tags
            ]),
          )
        })
      #(server, [
        Delivery(
          id,
          gleam_irc.message("BATCH", ["+" <> batch, "chathistory", target]),
        ),
        ..list.append(rows, [
          Delivery(id, gleam_irc.message("BATCH", ["-" <> batch])),
        ])
      ])
    }
  }
}

fn history_request(
  params: List(String),
) -> Result(#(String, history.Query, Int), String) {
  use request <- result.try(case params {
    ["LATEST", target, "*", limit] -> Ok(#(target, history.Latest, limit))
    [command, target, reference, limit] -> {
      use selector <- result.try(history_selector(reference))
      use query <- result.try(case command {
        "LATEST" -> Ok(history.LatestAfter(selector))
        "BEFORE" -> Ok(history.Before(selector))
        "AFTER" -> Ok(history.After(selector))
        "AROUND" -> Ok(history.Around(selector))
        _ -> Error("Unsupported history subcommand")
      })
      Ok(#(target, query, limit))
    }
    ["BETWEEN", target, a, b, limit] -> {
      use a <- result.try(history_selector(a))
      use b <- result.try(history_selector(b))
      Ok(#(target, history.Between(a, b), limit))
    }
    _ -> Error("Unsupported history parameters, TARGETS is not supported")
  })
  use limit <- result.try(
    int.parse(request.2) |> result.map_error(fn(_) { "Invalid history limit" }),
  )
  case limit > 0 && limit <= 100 {
    True -> Ok(#(gleam_irc.casefold(request.0), request.1, limit))
    False -> Error("History limit must be 1..100")
  }
}

fn history_selector(text: String) -> Result(history.Selector, String) {
  case text {
    "msgid=" <> id if id != "" -> Ok(history.MessageId(id))
    "timestamp=" <> timestamp ->
      parse_time(timestamp) |> result.map(history.Timestamp)
    _ -> Error("Expected msgid= or timestamp= reference")
  }
}

// Relayed source prefixes add bytes. Trim only trailing text, never protocol tokens.
fn fit_output(message: Message) -> Message {
  case gleam_irc.format(message) {
    Ok(_) -> message
    Error(_) ->
      case list.reverse(message.params) {
        [last, ..rest] if last != "" ->
          fit_output(
            Message(
              ..message,
              params: list.reverse([string.drop_end(last, 1), ..rest]),
            ),
          )
        _ -> gleam_irc.message("ERROR", ["Invalid server output"])
      }
  }
}

fn monitor(
  server: Server,
  id: Int,
  s: Session,
  params: List(String),
) -> #(Server, List(Delivery)) {
  case params {
    ["+", nicks] -> {
      let raw = string.split(nicks, ",")
      let requested = raw |> list.map(gleam_irc.casefold) |> list.unique
      let watched = list.unique(list.append(s.monitor, requested))
      case list.length(watched) <= 100 && list.all(raw, valid_nick) {
        False -> #(server, [
          numeric(server, id, s.user, "734", [
            "100",
            nicks,
            "Monitor list full or invalid nick",
          ]),
        ])
        True -> {
          let server = put(server, id, Session(..s, monitor: watched))
          #(server, monitor_status(server, id, s.user, requested))
        }
      }
    }
    ["-", nicks] -> {
      let removed = string.split(nicks, ",") |> list.map(gleam_irc.casefold)
      #(
        put(
          server,
          id,
          Session(
            ..s,
            monitor: list.filter(s.monitor, fn(nick) {
              !list.contains(removed, nick)
            }),
          ),
        ),
        [],
      )
    }
    ["C"] -> #(put(server, id, Session(..s, monitor: [])), [])
    ["L"] -> #(
      server,
      list.append(
        list.map(s.monitor, fn(nick) {
          numeric(server, id, s.user, "732", [nick])
        }),
        [numeric(server, id, s.user, "733", ["End of MONITOR list"])],
      ),
    )
    ["S"] -> #(server, monitor_status(server, id, s.user, s.monitor))
    _ -> #(server, [
      numeric(server, id, s.user, "461", ["MONITOR", "Invalid parameters"]),
    ])
  }
}

fn monitor_status(
  server: Server,
  id: Int,
  user: User,
  nicks: List(String),
) -> List(Delivery) {
  list.map(nicks, fn(nick) {
    case find_nick(server, nick) {
      Ok(#(_, peer)) if peer.user.registered ->
        numeric(server, id, user, "730", [
          peer.user.nick <> "!" <> peer.user.name <> "@localhost",
        ])
      _ -> numeric(server, id, user, "731", [nick])
    }
  })
}

fn monitor_notify(
  server: Server,
  id: Int,
  user: User,
  online: Bool,
) -> List(Delivery) {
  case user.registered {
    False -> []
    True ->
      dict.to_list(server.sessions)
      |> list.filter(fn(pair) {
        pair.0 != id
        && pair.1.user.registered
        && list.contains(pair.1.monitor, gleam_irc.casefold(user.nick))
      })
      |> list.map(fn(pair) {
        numeric(
          server,
          pair.0,
          pair.1.user,
          case online {
            True -> "730"
            False -> "731"
          },
          [
            case online {
              True -> user.nick <> "!" <> user.name <> "@localhost"
              False -> user.nick
            },
          ],
        )
      })
  }
}

fn oper(
  server: Server,
  id: Int,
  s: Session,
  name: String,
  password: String,
) -> #(Server, List(Delivery)) {
  let valid = case dict.get(server.operators, name), s.failures < 3 {
    Ok(credential), True -> auth.verify(credential, password)
    _, True -> {
      let _ = case server.password {
        Private(c) -> auth.verify(c, password)
        _ -> False
      }
      False
    }
    _, False -> False
  }
  let session =
    Session(..s, oper: s.oper || valid, failures: case valid {
      True -> s.failures
      False -> s.failures + 1
    })
  #(put(server, id, session), [
    numeric(
      server,
      id,
      s.user,
      case valid {
        True -> "381"
        False -> "464"
      },
      [
        case valid {
          True -> "You are an IRC operator"
          False -> "Invalid operator credentials"
        },
      ],
    ),
  ])
}

fn sourced(user: User, command: String, params: List(String)) -> Message {
  Message([], Some(Prefix(user.nick, user.name, "localhost")), command, params)
}

fn members(server: Server, channel: String) -> List(#(Int, Session)) {
  dict.to_list(server.sessions)
  |> list.filter(fn(pair) {
    pair.1.user.registered && list.contains(pair.1.user.channels, channel)
  })
}

fn broadcast(
  server: Server,
  channel: String,
  message: Message,
) -> List(Delivery) {
  members(server, channel) |> list.map(fn(pair) { Delivery(pair.0, message) })
}

fn peers(server: Server, id: Int, user: User) -> List(Int) {
  [
    id,
    ..user.channels
    |> list.flat_map(fn(channel) {
      members(server, channel) |> list.map(fn(pair) { pair.0 })
    })
  ]
  |> list.unique
}

fn find_nick(server: Server, nick: String) -> Result(#(Int, Session), Nil) {
  dict.to_list(server.sessions)
  |> list.find(fn(pair) {
    gleam_irc.casefold(pair.1.user.nick) == gleam_irc.casefold(nick)
    && pair.1.user.nick != ""
  })
}

fn registered_nick(server: Server, nick: String) -> Bool {
  case find_nick(server, nick) {
    Ok(#(_, s)) -> s.user.registered
    _ -> False
  }
}

fn has_cap(server: Server, id: Int, cap: String) -> Bool {
  case dict.get(server.sessions, id) {
    Ok(s) -> list.contains(s.caps, cap)
    _ -> False
  }
}

fn without(items: List(a), item: a) -> List(a) {
  list.filter(items, fn(value) { value != item })
}

fn toggle(items: List(a), item: a, adding: Bool) -> List(a) {
  case adding {
    True -> list.unique([item, ..items])
    False -> without(items, item)
  }
}

fn valid_nick(nick: String) -> Bool {
  nick != ""
  && string.length(nick) <= 30
  && list.all(string.to_graphemes(nick), fn(c) {
    string.contains(
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-[]\\`^{}_|",
      c,
    )
  })
  && !string.contains("0123456789-", string.slice(nick, 0, 1))
}

fn valid_user(name: String) -> Bool {
  name != ""
  && string.length(name) <= 30
  && list.all(string.to_graphemes(name), fn(c) {
    string.contains(
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.",
      c,
    )
  })
}

fn valid_channel(channel: String) -> Bool {
  is_channel(channel)
  && string.length(channel) > 1
  && bit_array.byte_size(bit_array.from_string(channel)) <= 50
  && !list.any([" ", ",", ":", "\u{7}"], fn(c) { string.contains(channel, c) })
}

fn is_channel(target: String) -> Bool {
  string.starts_with(target, "#") || string.starts_with(target, "&")
}

@external(erlang, "irc_server_ffi", "timestamp")
fn timestamp() -> String

@external(erlang, "irc_server_ffi", "now_ms")
fn now_ms() -> Int

@external(erlang, "irc_server_ffi", "parse_time")
fn parse_time(text: String) -> Result(Int, String)

@external(erlang, "irc_server_ffi", "decode_plain")
fn decode_plain(payload: String) -> Result(#(String, String, String), Nil)

@external(erlang, "irc_server_ffi", "mask_matches")
fn mask_matches(mask: String, value: String) -> Bool

/// Legacy single-socket embedding runner. Use daemon.start for concurrent clients.
pub fn serve(socket: Socket, name: String) -> Result(Nil, String) {
  serve_loop(socket, attach(new(name), 1))
}

fn serve_loop(socket: Socket, server: Server) -> Result(Nil, String) {
  use line <- result.try(transport.receive_line(socket))
  use message <- result.try(gleam_irc.parse(line))
  use output <- result.try(handle(server, 1, message))
  use _ <- result.try(
    list.try_each(output.1, fn(d) { client.send(socket, d.message) }),
  )
  case connected(output.0, 1) {
    False -> Ok(Nil)
    True -> serve_loop(socket, output.0)
  }
}
