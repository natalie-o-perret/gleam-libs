import gleam/bit_array
import gleam/result
import gleam_irc.{type Message}
import gleam_irc/transport.{type Socket}

pub fn send(socket: Socket, message: Message) -> Result(Nil, String) {
  use wire <- result.try(gleam_irc.format(message))
  transport.send(socket, bit_array.from_string(wire))
}

pub fn receive(socket: Socket) -> Result(Message, String) {
  use line <- result.try(transport.receive_line(socket))
  use message <- result.try(gleam_irc.parse(line))
  case message.command {
    "PING" -> {
      use _ <- result.try(send(
        socket,
        gleam_irc.message("PONG", message.params),
      ))
      Ok(message)
    }
    _ -> Ok(message)
  }
}

pub fn register(
  socket: Socket,
  nick: String,
  user: String,
  real_name: String,
) -> Result(Nil, String) {
  use _ <- result.try(send(socket, gleam_irc.message("NICK", [nick])))
  send(socket, gleam_irc.message("USER", [user, "0", "*", real_name]))
}
