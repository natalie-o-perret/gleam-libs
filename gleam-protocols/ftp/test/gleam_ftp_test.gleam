import gleam/bit_array
import gleam/result
import gleam_ftp.{Command, Reply}
import gleam_ftp/client
import gleam_ftp/server
import gleam_ftp/transport.{type Socket}
import gleeunit
import gleeunit/should

pub fn main() {
  gleeunit.main()
}

@external(erlang, "ftp_test_ffi", "loopback")
fn loopback(
  server: fn(Socket) -> Result(Nil, String),
  client: fn(Int) -> Result(Nil, String),
) -> Result(Nil, String)

pub fn command_codec_test() {
  gleam_ftp.parse("user test\r\n") |> should.equal(Ok(Command("USER", "test")))
  gleam_ftp.format(Command("PASS", "secret\r\nQUIT"))
  |> result.is_error
  |> should.be_true
  gleam_ftp.reply_line("220-Ready\r\n")
  |> should.equal(Ok(#(220, False, "Ready")))
  gleam_ftp.epsv_port(Reply(229, ["EPSV (|||65000|)"]))
  |> should.equal(Ok(65_000))
  gleam_ftp.epsv_port(Reply(229, ["EPSV (!!!1234!)"])) |> should.equal(Ok(1234))
  gleam_ftp.epsv_port(Reply(229, ["EPSV (|||65536|)"]))
  |> result.is_error
  |> should.be_true
  gleam_ftp.pasv_address(Reply(227, ["PASV (127,0,0,1,26,225)"]))
  |> should.equal(Ok(#("127.0.0.1", 6881)))
  gleam_ftp.pasv_address(Reply(227, ["PASV (999,0,0,1,26,225)"]))
  |> result.is_error
  |> should.be_true
}

pub fn path_confinement_test() {
  gleam_ftp.resolve("/a", "../file") |> should.equal(Ok("/file"))
  gleam_ftp.resolve("/", "../escape") |> result.is_error |> should.be_true
  gleam_ftp.resolve("/", "a/../../escape") |> result.is_error |> should.be_true
  gleam_ftp.resolve("/", "a\\escape") |> result.is_error |> should.be_true
}

pub fn multiline_reply_loopback_test() {
  let reply = Reply(211, ["Features", "EPSV", "End"])
  loopback(
    fn(socket) {
      use wire <- result.try(gleam_ftp.format_reply(reply))
      transport.send(socket, bit_array.from_string(wire))
    },
    fn(port) {
      use socket <- result.try(transport.connect("127.0.0.1", port, True))
      let result = client.receive_reply(client.from_socket(socket, "127.0.0.1"))
      transport.close(socket)
      use received <- result.try(result)
      case received == reply {
        True -> Ok(Nil)
        False -> Error("multiline reply differs")
      }
    },
  )
  |> should.equal(Ok(Nil))
}

pub fn transfer_loopback_test() {
  loopback(
    fn(socket) {
      let session =
        server.new(fn(user, password) { user == "user" && password == "pass" })
      use session <- result.try(server.serve(socket, session))
      use bytes <- result.try(server.get(session, "/renamed"))
      case bytes {
        <<"hello world":utf8>> -> Ok(Nil)
        _ -> Error("server file differs")
      }
    },
    fn(port) {
      use connection <- result.try(client.connect("127.0.0.1", port, False))
      let result = {
        use reply <- result.try(client.command(connection, "PWD", ""))
        use _ <- result.try(case reply.code {
          530 -> Ok(Nil)
          _ -> Error("unauthenticated access")
        })
        use _ <- result.try(
          client.login(connection, "user", "wrong")
          |> result.map_error(fn(_) { "expected failure" })
          |> fn(result) {
            case result {
              Error(_) -> Ok(Nil)
              Ok(_) -> Error("bad password accepted")
            }
          },
        )
        use _ <- result.try(client.login(connection, "user", "pass"))
        use _ <- result.try(client.upload(
          connection,
          "/file",
          <<"hello":utf8>>,
          False,
        ))
        use _ <- result.try(client.upload(
          connection,
          "/file",
          <<" world":utf8>>,
          True,
        ))
        use bytes <- result.try(client.download(
          connection,
          "RETR",
          "/file",
          100,
        ))
        use _ <- result.try(case bytes {
          <<"hello world":utf8>> -> Ok(Nil)
          _ -> Error("download differs")
        })
        use _ <- result.try(
          client.command(connection, "RNFR", "/file")
          |> result.try(client.expect(_, 350)),
        )
        use _ <- result.try(
          client.command(connection, "RNTO", "/renamed")
          |> result.try(client.expect(_, 250)),
        )
        use listing <- result.try(client.download(connection, "NLST", "/", 1000))
        use _ <- result.try(case listing {
          <<"renamed\r\n":utf8>> -> Ok(Nil)
          _ -> Error("listing differs")
        })
        use reply <- result.try(client.command(
          connection,
          "RETR",
          "../../escape",
        ))
        use _ <- result.try(case reply.code {
          550 -> Ok(Nil)
          _ -> Error("path escape accepted")
        })
        client.command(connection, "QUIT", "")
        |> result.try(client.expect(_, 221))
        |> result.map(fn(_) { Nil })
      }
      client.close(connection)
      result
    },
  )
  |> should.equal(Ok(Nil))
}
