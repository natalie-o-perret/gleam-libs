import gleam/bit_array
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_ftp.{type Reply, Command, Reply}
import gleam_ftp/transport.{type Listener, type Socket}

pub type Security {
  TrustedLocalPlaintext
  ExplicitTls
  ImplicitTls
}

pub type DataMode {
  Passive
  ActivePort
  ActiveEprt
}

pub opaque type Client {
  Client(
    socket: Socket,
    host: String,
    tls: Bool,
    roots: List(BitArray),
    mode: DataMode,
  )
}

pub fn connect(host: String, port: Int, tls: Bool) -> Result(Client, String) {
  connect_with_options(
    host,
    port,
    case tls {
      True -> ExplicitTls
      False -> TrustedLocalPlaintext
    },
    [],
  )
}

/// Roots are DER certificates. An empty list uses the system trust store.
/// Plaintext requires an explicitly trusted loopback peer.
pub fn connect_with_options(
  host: String,
  port: Int,
  security: Security,
  roots: List(BitArray),
) -> Result(Client, String) {
  use socket <- result.try(transport.connect(host, port, True))
  let initial = Client(socket, host, False, roots, Passive)
  let setup = {
    case security {
      TrustedLocalPlaintext -> {
        use _ <- result.try(case transport.trusted_local(socket) {
          True -> Ok(Nil)
          False ->
            Error("plaintext FTP requires an explicitly trusted loopback peer")
        })
        use _ <- result.try(
          receive_reply(initial) |> result.try(expect(_, 220)),
        )
        Ok(initial)
      }
      ExplicitTls | ImplicitTls -> {
        use _ <- result.try(case security {
          ExplicitTls -> {
            use _ <- result.try(
              receive_reply(initial) |> result.try(expect(_, 220)),
            )
            command(initial, "AUTH", "TLS")
            |> result.try(expect(_, 234))
            |> result.map(fn(_) { Nil })
          }
          _ -> Ok(Nil)
        })
        use socket <- result.try(transport.upgrade_with_roots(
          socket,
          host,
          roots,
        ))
        let secured = Client(socket, host, True, roots, Passive)
        let setup = {
          use _ <- result.try(case security {
            ImplicitTls ->
              receive_reply(secured)
              |> result.try(expect(_, 220))
              |> result.map(fn(_) { Nil })
            _ -> Ok(Nil)
          })
          use _ <- result.try(
            command(secured, "PBSZ", "0") |> result.try(expect(_, 200)),
          )
          use _ <- result.try(
            command(secured, "PROT", "P") |> result.try(expect(_, 200)),
          )
          Ok(secured)
        }
        case setup {
          Ok(_) -> setup
          Error(_) -> {
            transport.close(socket)
            setup
          }
        }
      }
    }
  }
  case setup {
    Ok(_) -> setup
    Error(_) -> {
      transport.close(socket)
      setup
    }
  }
}

pub fn from_socket(socket: Socket, host: String) -> Client {
  Client(socket, host, False, [], Passive)
}

pub fn with_data_mode(client: Client, mode: DataMode) -> Client {
  Client(..client, mode: mode)
}

pub fn close(client: Client) -> Nil {
  transport.close(client.socket)
}

pub fn receive_reply(client: Client) -> Result(Reply, String) {
  use line <- result.try(transport.receive_line(client.socket))
  use first <- result.try(gleam_ftp.reply_line(line))
  case first.1 {
    True -> Ok(Reply(first.0, [first.2]))
    False -> multiline(client.socket, first.0, [first.2], 127)
  }
}

fn multiline(
  socket: Socket,
  code: Int,
  acc: List(String),
  left: Int,
) -> Result(Reply, String) {
  case left <= 0 {
    True -> Error("too many FTP reply lines")
    False -> {
      use line <- result.try(transport.receive_line(socket))
      use _ <- result.try(gleam_ftp.safe_line(gleam_ftp.strip_end(line)))
      case gleam_ftp.reply_line(line) {
        Ok(#(end, True, text)) if end == code ->
          Ok(Reply(code, list.reverse([text, ..acc])))
        Ok(#(continued, False, text)) if continued == code ->
          multiline(socket, code, [text, ..acc], left - 1)
        _ ->
          multiline(socket, code, [gleam_ftp.strip_end(line), ..acc], left - 1)
      }
    }
  }
}

pub fn command(
  client: Client,
  name: String,
  argument: String,
) -> Result(Reply, String) {
  use _ <- result.try(case string.uppercase(name) {
    "USER" | "PASS" | "ACCT" ->
      case client.tls || transport.trusted_local(client.socket) {
        True -> Ok(Nil)
        False -> Error("refusing plaintext credentials to a non-loopback peer")
      }
    _ -> Ok(Nil)
  })
  use line <- result.try(gleam_ftp.format(Command(name, argument)))
  use _ <- result.try(transport.send(client.socket, bit_array.from_string(line)))
  receive_reply(client)
}

pub fn expect(reply: Reply, code: Int) -> Result(Reply, String) {
  case reply.code == code {
    True -> Ok(reply)
    False ->
      Error(
        "expected "
        <> int.to_string(code)
        <> ", got "
        <> int.to_string(reply.code)
        <> ": "
        <> string.join(reply.lines, " "),
      )
  }
}

pub fn login(
  client: Client,
  user: String,
  password: String,
) -> Result(Nil, String) {
  use _ <- result.try(
    case client.tls || transport.trusted_local(client.socket) {
      True -> Ok(Nil)
      False -> Error("refusing plaintext credentials to a non-loopback peer")
    },
  )
  use reply <- result.try(command(client, "USER", user))
  case reply.code {
    230 -> Ok(Nil)
    331 ->
      command(client, "PASS", password)
      |> result.try(expect(_, 230))
      |> result.map(fn(_) { Nil })
    _ -> Error("USER rejected")
  }
}

fn passive(client: Client) -> Result(Socket, String) {
  use reply <- result.try(command(client, "EPSV", ""))
  use port <- result.try(case reply.code {
    500 | 502 | 522 -> {
      use reply <- result.try(command(client, "PASV", ""))
      gleam_ftp.pasv_address(reply) |> result.map(fn(address) { address.1 })
    }
    _ -> gleam_ftp.epsv_port(reply)
  })
  transport.connect_passive(client.socket, port)
}

type Pending {
  Connected(Socket)
  Waiting(Listener)
}

fn prepare(client: Client) -> Result(Pending, String) {
  case client.mode {
    Passive -> passive(client) |> result.map(Connected)
    ActivePort | ActiveEprt -> {
      use listener <- result.try(transport.active_listener(
        client.socket,
        client.mode == ActiveEprt,
      ))
      let negotiated =
        command(
          client,
          case client.mode {
            ActivePort -> "PORT"
            _ -> "EPRT"
          },
          listener.1,
        )
        |> result.try(expect(_, 200))
      case negotiated {
        Ok(_) -> Ok(Waiting(listener.0))
        Error(e) -> {
          transport.close_listener(listener.0)
          Error(e)
        }
      }
    }
  }
}

fn dispose(pending: Pending) {
  case pending {
    Connected(socket) -> transport.close(socket)
    Waiting(listener) -> transport.close_listener(listener)
  }
}

fn start(
  client: Client,
  name: String,
  path: String,
  pending: Pending,
) -> Result(Socket, String) {
  let opened = {
    use reply <- result.try(command(client, name, path))
    use _ <- result.try(case reply.code {
      125 | 150 -> Ok(Nil)
      _ -> Error("transfer command rejected")
    })
    use socket <- result.try(case pending {
      Connected(socket) -> Ok(socket)
      Waiting(listener) -> {
        let accepted = transport.accept_peer(listener, client.socket)
        transport.close_listener(listener)
        accepted
      }
    })
    case client.tls {
      True -> transport.upgrade_with_roots(socket, client.host, client.roots)
      False -> Ok(socket)
    }
  }
  case opened {
    Ok(_) -> opened
    Error(_) -> {
      dispose(pending)
      close(client)
      opened
    }
  }
}

pub fn download(
  client: Client,
  name: String,
  path: String,
  limit: Int,
) -> Result(BitArray, String) {
  use _ <- result.try(case limit >= 0 {
    True -> Ok(Nil)
    False -> Error("negative transfer limit")
  })
  use pending <- result.try(prepare(client))
  use data <- result.try(start(client, name, path, pending))
  let transfer = {
    let bytes = transport.read_all(data, limit)
    transport.close(data)
    use bytes <- result.try(bytes)
    use _ <- result.try(receive_reply(client) |> result.try(expect(_, 226)))
    Ok(bytes)
  }
  transport.close(data)
  case transfer {
    Error(_) -> close(client)
    _ -> Nil
  }
  transfer
}

pub fn upload(
  client: Client,
  path: String,
  bytes: BitArray,
  append: Bool,
) -> Result(Nil, String) {
  use _ <- result.try(case bit_array.bit_size(bytes) % 8 {
    0 -> Ok(Nil)
    _ -> Error("data must contain whole bytes")
  })
  use pending <- result.try(prepare(client))
  use data <- result.try(start(
    client,
    case append {
      True -> "APPE"
      False -> "STOR"
    },
    path,
    pending,
  ))
  let transfer = {
    let sent = transport.send(data, bytes)
    transport.close(data)
    use _ <- result.try(sent)
    receive_reply(client)
    |> result.try(expect(_, 226))
    |> result.map(fn(_) { Nil })
  }
  transport.close(data)
  case transfer {
    Error(_) -> close(client)
    _ -> Nil
  }
  transfer
}

fn operation(
  client: Client,
  name: String,
  path: String,
  code: Int,
) -> Result(Nil, String) {
  command(client, name, path)
  |> result.try(expect(_, code))
  |> result.map(fn(_) { Nil })
}

pub fn cwd(client: Client, path: String) -> Result(Nil, String) {
  operation(client, "CWD", path, 250)
}

pub fn cdup(client: Client) -> Result(Nil, String) {
  cwd(client, "..")
}

pub fn mkdir(client: Client, path: String) -> Result(Nil, String) {
  operation(client, "MKD", path, 257)
}

pub fn rmdir(client: Client, path: String) -> Result(Nil, String) {
  operation(client, "RMD", path, 250)
}

pub fn delete(client: Client, path: String) -> Result(Nil, String) {
  operation(client, "DELE", path, 250)
}

pub fn rename(client: Client, from: String, to: String) -> Result(Nil, String) {
  use _ <- result.try(operation(client, "RNFR", from, 350))
  operation(client, "RNTO", to, 250)
}

pub fn size(client: Client, path: String) -> Result(Int, String) {
  use reply <- result.try(
    command(client, "SIZE", path) |> result.try(expect(_, 213)),
  )
  string.join(reply.lines, "")
  |> int.parse
  |> result.map_error(fn(_) { "invalid SIZE reply" })
}

pub fn mdtm(client: Client, path: String) -> Result(String, String) {
  use reply <- result.try(
    command(client, "MDTM", path) |> result.try(expect(_, 213)),
  )
  Ok(string.join(reply.lines, ""))
}

pub fn pwd(client: Client) -> Result(String, String) {
  use reply <- result.try(
    command(client, "PWD", "") |> result.try(expect(_, 257)),
  )
  let text = string.join(reply.lines, "")
  case string.to_graphemes(text) {
    ["\"", ..rest] -> quoted_path(rest, [])
    _ -> Error("invalid PWD reply")
  }
}

fn quoted_path(
  chars: List(String),
  acc: List(String),
) -> Result(String, String) {
  case chars {
    ["\"", "\"", ..rest] -> quoted_path(rest, ["\"", ..acc])
    ["\"", ..] -> Ok(list.reverse(acc) |> string.join(""))
    [char, ..rest] -> quoted_path(rest, [char, ..acc])
    [] -> Error("unterminated PWD path")
  }
}

pub fn rest(client: Client, offset: Int) -> Result(Nil, String) {
  case offset >= 0 {
    True -> operation(client, "REST", int.to_string(offset), 350)
    False -> Error("negative restart offset")
  }
}

pub fn representation(client: Client, ascii: Bool) -> Result(Nil, String) {
  operation(
    client,
    "TYPE",
    case ascii {
      True -> "A"
      False -> "I"
    },
    200,
  )
}

pub fn retrieve(
  client: Client,
  path: String,
  limit: Int,
) -> Result(BitArray, String) {
  download(client, "RETR", path, limit)
}

pub fn list(
  client: Client,
  path: String,
  limit: Int,
) -> Result(BitArray, String) {
  download(client, "LIST", path, limit)
}

pub fn names(
  client: Client,
  path: String,
  limit: Int,
) -> Result(BitArray, String) {
  download(client, "NLST", path, limit)
}

pub fn mlsd(
  client: Client,
  path: String,
  limit: Int,
) -> Result(BitArray, String) {
  download(client, "MLSD", path, limit)
}

pub fn noop(client: Client) -> Result(Nil, String) {
  operation(client, "NOOP", "", 200)
}

pub fn quit(client: Client) -> Result(Nil, String) {
  let reply = operation(client, "QUIT", "", 221)
  close(client)
  reply
}
