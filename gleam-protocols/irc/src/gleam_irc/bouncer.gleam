import gleam/option
import gleam/result
import gleam_irc.{type Message}
import gleam_irc/auth.{type Credential}
import gleam_irc/client
import gleam_irc/transport.{type Socket}

type Login {
  Login(
    authorised: Bool,
    nick: String,
    user: String,
    realname: String,
    cap: Bool,
  )
}

/// Authenticate a local client, register upstream, then relay until either closes.
/// Upstream PASS and SASL are not negotiated by this single-session relay.
/// The caller must own both sockets. Both close on return, including errors.
pub fn serve(
  downstream: Socket,
  upstream: Socket,
  password: Credential,
) -> Result(Nil, String) {
  let output = {
    use identity <- result.try(login(
      downstream,
      password,
      Login(False, "", "", "", False),
      0,
    ))
    use _ <- result.try(client.register(
      upstream,
      identity.0,
      identity.1,
      identity.2,
    ))
    relay(upstream, downstream)
  }
  transport.close(upstream)
  transport.close(downstream)
  output
}

/// Open upstream only after local authentication. Both sockets close on return.
pub fn connect_and_serve(
  downstream: Socket,
  password: Credential,
  host: String,
  port: Int,
  tls: Bool,
) -> Result(Nil, String) {
  let output = {
    use identity <- result.try(login(
      downstream,
      password,
      Login(False, "", "", "", False),
      0,
    ))
    use upstream <- result.try(transport.connect(host, port, tls))
    let output = {
      use _ <- result.try(client.register(
        upstream,
        identity.0,
        identity.1,
        identity.2,
      ))
      relay(upstream, downstream)
    }
    transport.close(upstream)
    output
  }
  transport.close(downstream)
  output
}

fn login(
  socket: Socket,
  password: Credential,
  state: Login,
  count: Int,
) -> Result(#(String, String, String), String) {
  case state.authorised && state.nick != "" && state.user != "" && !state.cap {
    True -> Ok(#(state.nick, state.user, state.realname))
    False ->
      case count >= 16 {
        True -> Error("registration limit exceeded")
        False -> {
          use message <- result.try(client.receive(socket))
          case message.command, message.params {
            "PASS", [supplied] ->
              case auth.verify(password, supplied) {
                True ->
                  login(
                    socket,
                    password,
                    Login(..state, authorised: True),
                    count + 1,
                  )
                False -> Error("invalid local password")
              }
            "NICK", [nick] ->
              login(socket, password, Login(..state, nick: nick), count + 1)
            "USER", [user, _, _, realname] ->
              login(
                socket,
                password,
                Login(..state, user: user, realname: realname),
                count + 1,
              )
            "CAP", ["LS", ..] -> {
              use _ <- result.try(client.send(
                socket,
                gleam_irc.message("CAP", ["*", "LS", ""]),
              ))
              login(socket, password, Login(..state, cap: True), count + 1)
            }
            "CAP", ["REQ", caps] -> {
              use _ <- result.try(client.send(
                socket,
                gleam_irc.message("CAP", ["*", "NAK", caps]),
              ))
              login(socket, password, Login(..state, cap: True), count + 1)
            }
            "CAP", ["END"] ->
              login(socket, password, Login(..state, cap: False), count + 1)
            "PING", _ -> login(socket, password, state, count + 1)
            _, _ -> Error("register with PASS, NICK and USER")
          }
        }
      }
  }
}

@external(erlang, "irc_relay_ffi", "relay")
fn relay(upstream: Socket, downstream: Socket) -> Result(Nil, String)

/// Pure downstream trust boundary, also used by the continuous relay.
pub fn filter(message: Message) -> Result(Message, String) {
  case message.command {
    "PRIVMSG"
    | "NOTICE"
    | "JOIN"
    | "PART"
    | "NICK"
    | "TOPIC"
    | "MODE"
    | "WHO"
    | "WHOIS"
    | "WHOWAS"
    | "NAMES"
    | "LIST"
    | "AWAY"
    | "KICK"
    | "INVITE"
    | "ISON"
    | "USERHOST"
    | "MOTD"
    | "LUSERS"
    | "QUIT" -> Ok(gleam_irc.Message(..message, prefix: option.None, tags: []))
    _ -> Error("command not allowed through relay")
  }
}

/// Forward one upstream event. PING is answered by client.receive, not replayed.
pub fn upstream(
  upstream: Socket,
  downstream: Socket,
) -> Result(Message, String) {
  use message <- result.try(client.receive(upstream))
  case message.command {
    "PING" -> Ok(message)
    _ -> {
      use _ <- result.try(client.send(downstream, message))
      Ok(message)
    }
  }
}

/// Reject downstream source prefixes and server-only commands at the trust boundary.
pub fn downstream(
  downstream: Socket,
  upstream: Socket,
) -> Result(Message, String) {
  use message <- result.try(client.receive(downstream))
  use message <- result.try(filter(message))
  use _ <- result.try(client.send(upstream, message))
  Ok(message)
}
