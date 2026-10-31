import gleam/bit_array
import gleam/list
import gleam/result
import gleam/string
import gleam_ftp
import gleam_ftp/client.{type DataMode, ActiveEprt, ActivePort, Passive}
import gleam_ftp/config
import gleam_ftp/daemon
import gleam_ftp/filesystem
import gleam_ftp/server
import gleam_ftp/transport.{type Socket}
import gleeunit/should

@external(erlang, "ftp_test_ffi", "pasv_fixture")
fn pasv_fixture(run: fn(Int) -> Result(Nil, String)) -> Result(Nil, String)

@external(erlang, "ftp_test_ffi", "foreign_passive")
fn foreign_passive(control: Socket) -> Result(Nil, String)

pub fn pasv_fallback_test() {
  pasv_fixture(fn(port) {
    use connection <- result.try(client.connect("127.0.0.1", port, False))
    let outcome = {
      use _ <- result.try(client.login(connection, "u", "p"))
      use bytes <- result.try(client.retrieve(connection, "/file", 100))
      use _ <- result.try(require(
        bytes == <<"fallback":utf8>>,
        "PASV download differs",
      ))
      client.quit(connection)
    }
    client.close(connection)
    outcome
  })
  |> should.equal(Ok(Nil))
}

pub fn passive_peer_binding_test() {
  loopback(fn(socket) { foreign_passive(socket) }, fn(port) {
    use socket <- result.try(transport.connect("127.0.0.1", port, True))
    // Wait for the server to finish checking the foreign data peer.
    let _ = transport.receive(socket)
    transport.close(socket)
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
}

pub fn fractional_socket_send_test() {
  loopback(
    fn(socket) {
      use line <- result.try(transport.receive_line(socket))
      require(line == "NOOP\r\n", "fractional send changed the wire")
    },
    fn(port) {
      use socket <- result.try(transport.connect("127.0.0.1", port, True))
      let outcome = {
        use _ <- result.try(require(
          result.is_error(transport.send(socket, <<1:1>>)),
          "fractional socket data accepted",
        ))
        transport.send(socket, <<"NOOP\r\n":utf8>>)
      }
      transport.close(socket)
      outcome
    },
  )
  |> should.equal(Ok(Nil))
}

pub fn reply_frame_limit_test() {
  gleam_ftp.format_reply(gleam_ftp.Reply(220, [string.repeat("a", 506)]))
  |> result.is_ok
  |> should.be_true
  gleam_ftp.format_reply(gleam_ftp.Reply(220, [string.repeat("a", 507)]))
  |> result.is_error
  |> should.be_true
}

pub fn oversized_upload_preserves_file_test() {
  with_root(fn(root) {
    use fs <- result.try(filesystem.os(root))
    use _ <- result.try(fs.write("/file", <<"original":utf8>>))
    let session = server.new(fn(_, _) { True }) |> server.with_filesystem(fs)
    loopback(
      fn(socket) {
        let _ = server.serve(socket, session)
        use bytes <- result.try(fs.read("/file"))
        require(
          bytes == <<"original":utf8>>,
          "oversized upload replaced the file",
        )
      },
      fn(port) {
        use connection <- result.try(client.connect("127.0.0.1", port, False))
        let outcome = {
          use _ <- result.try(client.login(connection, "u", "p"))
          let bytes = string.repeat("a", 1_048_577) |> bit_array.from_string
          require(
            result.is_error(client.upload(connection, "/file", bytes, False)),
            "oversized upload accepted",
          )
        }
        client.close(connection)
        outcome
      },
    )
  })
  |> should.equal(Ok(Nil))
}

@external(erlang, "ftp_test_ffi", "with_root")
fn with_root(run: fn(String) -> Result(Nil, String)) -> Result(Nil, String)

@external(erlang, "ftp_test_ffi", "loopback")
fn loopback(
  server: fn(Socket) -> Result(Nil, String),
  client: fn(Int) -> Result(Nil, String),
) -> Result(Nil, String)

@external(erlang, "ftp_test_ffi", "tls_fixture")
fn tls_fixture(
  explicit: Bool,
  run: fn(Int, List(BitArray)) -> Result(Nil, String),
) -> Result(Nil, String)

fn require(condition: Bool, message: String) -> Result(Nil, String) {
  case condition {
    True -> Ok(Nil)
    False -> Error(message)
  }
}

pub fn durable_confinement_test() {
  with_root(fn(root) {
    use fs <- result.try(filesystem.os(root))
    use _ <- result.try(fs.mkdir("/dir"))
    use _ <- result.try(fs.write("/dir/original", <<0, 255, 13, 10>>))
    use _ <- result.try(fs.append("/dir/original", <<1>>))
    use _ <- result.try(fs.rename("/dir/original", "/dir/renamed"))
    use reopened <- result.try(filesystem.os(root))
    use bytes <- result.try(reopened.read("/dir/renamed"))
    use _ <- result.try(require(
      bytes == <<0, 255, 13, 10, 1>>,
      "file was not durable",
    ))
    use _ <- result.try(
      list.try_each(
        ["/../secret", "/filelink", "/hardlink", "/dirlink/file"],
        fn(path) {
          use _ <- result.try(require(
            result.is_error(fs.read(path)),
            "unsafe read accepted",
          ))
          require(
            result.is_error(fs.write(path, <<"bad":utf8>>)),
            "unsafe write accepted",
          )
        },
      ),
    )
    use _ <- result.try(require(
      result.is_error(fs.mkdir("/dirlink/new")),
      "symlink mkdir accepted",
    ))
    use _ <- result.try(require(
      result.is_error(fs.rename("/dir/renamed", "/filelink")),
      "symlink rename accepted",
    ))
    use _ <- result.try(require(
      result.is_error(fs.rename("/dir", "/dir/renamed")),
      "overwrite accepted",
    ))
    use _ <- result.try(require(
      result.is_error(fs.remove("/", True)),
      "root deletion accepted",
    ))
    use _ <- result.try(require(
      result.is_error(fs.remove("/dir", True)),
      "nonempty directory deletion accepted",
    ))
    use _ <- result.try(require(
      result.is_error(fs.write("/partial", <<1:1>>)),
      "partial write accepted",
    ))
    use _ <- result.try(require(
      result.is_error(fs.append("/partial", <<1:1>>)),
      "partial append accepted",
    ))
    use _ <- result.try(fs.remove("/dir/renamed", False))
    fs.remove("/dir", True)
  })
  |> should.equal(Ok(Nil))
}

fn disk_transfer(mode: DataMode) -> Result(Nil, String) {
  with_root(fn(root) {
    use fs <- result.try(filesystem.os(root))
    let session =
      server.new(fn(u, p) { u == "u" && p == "p" })
      |> server.with_filesystem(fs)
    use _ <- result.try(
      loopback(
        fn(socket) {
          server.serve(socket, session) |> result.map(fn(_) { Nil })
        },
        fn(port) {
          use connection <- result.try(client.connect("127.0.0.1", port, False))
          let connection = client.with_data_mode(connection, mode)
          let outcome = {
            use _ <- result.try(client.login(connection, "u", "p"))
            use _ <- result.try(client.mkdir(connection, "/dir"))
            use _ <- result.try(client.cwd(connection, "/dir"))
            use cwd <- result.try(client.pwd(connection))
            use _ <- result.try(require(cwd == "/dir", "PWD differs"))
            use _ <- result.try(client.upload(
              connection,
              "original",
              <<0, 255, 1>>,
              False,
            ))
            use _ <- result.try(client.upload(
              connection,
              "original",
              <<2, 3>>,
              True,
            ))
            use _ <- result.try(client.rename(connection, "original", "renamed"))
            use size <- result.try(client.size(connection, "renamed"))
            use _ <- result.try(require(size == 5, "SIZE differs"))
            use modified <- result.try(client.mdtm(connection, "renamed"))
            use _ <- result.try(require(
              string.length(modified) == 14,
              "MDTM differs",
            ))
            use _ <- result.try(client.rest(connection, 2))
            use bytes <- result.try(client.retrieve(connection, "renamed", 100))
            use _ <- result.try(require(
              bytes == <<1, 2, 3>>,
              "REST download differs",
            ))
            use bytes <- result.try(client.retrieve(connection, "renamed", 100))
            use _ <- result.try(require(
              bytes == <<0, 255, 1, 2, 3>>,
              "restart not reset",
            ))
            use listing <- result.try(client.mlsd(connection, ".", 1000))
            use listing <- result.try(
              bit_array.to_string(listing)
              |> result.map_error(fn(_) { "bad listing" }),
            )
            use _ <- result.try(require(
              string.contains(listing, "type=file;size=5;modify=")
                && string.ends_with(listing, "; renamed\r\n"),
              "MLSD differs",
            ))
            use _ <- result.try(
              list.try_each(
                [
                  #("PORT", "127,0,0,2,200,1"),
                  #("PORT", "127,0,0,1,0,21"),
                  #("EPRT", "|1|127.0.0.2|50000|"),
                  #("EPRT", "|2|::1|50000|"),
                ],
                fn(attempt) {
                  use reply <- result.try(client.command(
                    connection,
                    attempt.0,
                    attempt.1,
                  ))
                  require(reply.code == 501, "FTP bounce accepted")
                },
              ),
            )
            use _ <- result.try(require(
              result.is_error(client.upload(
                connection,
                "partial",
                <<1:1>>,
                False,
              )),
              "partial upload accepted",
            ))
            use _ <- result.try(client.noop(connection))
            client.quit(connection)
          }
          client.close(connection)
          outcome
        },
      ),
    )
    use persisted <- result.try(fs.read("/dir/renamed"))
    require(persisted == <<0, 255, 1, 2, 3>>, "disk upload differs")
  })
}

pub fn passive_disk_loopback_test() {
  disk_transfer(Passive) |> should.equal(Ok(Nil))
}

pub fn port_disk_loopback_test() {
  disk_transfer(ActivePort) |> should.equal(Ok(Nil))
}

pub fn eprt_disk_loopback_test() {
  disk_transfer(ActiveEprt) |> should.equal(Ok(Nil))
}

pub fn ascii_conversion_test() {
  gleam_ftp.encode_ascii(<<"a\nb\r\nc\rd":utf8, 255>>)
  |> should.equal(<<"a\r\nb\r\nc\r":utf8, 0, "d":utf8, 255>>)
  gleam_ftp.decode_ascii(<<"a\r\nb\r":utf8, 0, "c":utf8, 255>>)
  |> should.equal(<<"a\nb\rc":utf8, 255>>)
  server.new(fn(_, _) { True })
  |> server.put("/partial", <<1:1>>)
  |> result.is_error
  |> should.be_true
}

pub fn directory_rename_and_quoted_pwd_test() {
  with_root(fn(root) {
    use fs <- result.try(filesystem.os(root))
    let session = server.new(fn(_, _) { True }) |> server.with_filesystem(fs)
    loopback(
      fn(socket) { server.serve(socket, session) |> result.map(fn(_) { Nil }) },
      fn(port) {
        use connection <- result.try(client.connect("127.0.0.1", port, False))
        let outcome = {
          use _ <- result.try(client.login(connection, "u", "p"))
          use _ <- result.try(client.mkdir(connection, "/a\"b"))
          use _ <- result.try(client.mkdir(connection, "/a\"b/sub"))
          use _ <- result.try(client.cwd(connection, "/a\"b/sub"))
          use path <- result.try(client.pwd(connection))
          use _ <- result.try(require(path == "/a\"b/sub", "quoted PWD differs"))
          use _ <- result.try(client.rename(connection, "/a\"b", "/renamed"))
          use path <- result.try(client.pwd(connection))
          use _ <- result.try(require(
            path == "/renamed/sub",
            "directory rename left stale CWD",
          ))
          use _ <- result.try(client.upload(connection, "file", <<1>>, False))
          use _ <- result.try(client.delete(connection, "file"))
          use _ <- result.try(client.cwd(connection, "/"))
          use _ <- result.try(client.rmdir(connection, "/renamed/sub"))
          use _ <- result.try(client.rmdir(connection, "/renamed"))
          client.quit(connection)
        }
        client.close(connection)
        outcome
      },
    )
  })
  |> should.equal(Ok(Nil))
}

pub fn ascii_loopback_test() {
  loopback(
    fn(socket) {
      use session <- result.try(server.serve(
        socket,
        server.new(fn(_, _) { True }),
      ))
      use bytes <- result.try(server.get(session, "/text"))
      require(bytes == <<"a\nb\rc":utf8>>, "ASCII storage differs")
    },
    fn(port) {
      use connection <- result.try(client.connect("127.0.0.1", port, False))
      let outcome = {
        use _ <- result.try(client.login(connection, "u", "p"))
        use _ <- result.try(client.representation(connection, True))
        use _ <- result.try(client.upload(
          connection,
          "/text",
          <<"a\r\nb\r":utf8, 0, "c":utf8>>,
          False,
        ))
        use bytes <- result.try(client.retrieve(connection, "/text", 100))
        use _ <- result.try(require(
          bytes == <<"a\r\nb\r":utf8, 0, "c":utf8>>,
          "ASCII wire differs",
        ))
        client.quit(connection)
      }
      client.close(connection)
      outcome
    },
  )
  |> should.equal(Ok(Nil))
}

pub fn config_validation_test() {
  let text =
    "root = \".\"\n[server]\nlisten = \"127.0.0.1:0\"\n[[users]]\nname = \"u\"\npassword = \"p\"\n"
  config.parse(text) |> result.is_ok |> should.be_true
  config.parse("") |> result.is_error |> should.be_true
  config.parse(string.replace(text, "127.0.0.1", "0.0.0.0"))
  |> result.is_error
  |> should.be_true
  config.parse(string.replace(text, "password = \"p\"", "password = \"\""))
  |> result.is_error
  |> should.be_true
  config.parse(string.replace(text, "root = \".\"", "root = 5"))
  |> result.is_error
  |> should.be_true
  config.parse(text <> "typo = 1\n") |> result.is_error |> should.be_true
  config.parse(text <> "[[users]]\nname = \"u\"\npassword = \"other\"\n")
  |> result.is_error
  |> should.be_true
}

pub fn concurrent_daemon_test() {
  with_root(fn(root) {
    use settings <- result.try(config.parse(
      "root = \"" <> root <> "\"\n[[users]]\nname = \"u\"\npassword = \"p\"\n",
    ))
    use session <- result.try(config.session(settings))
    use running <- result.try(daemon.start(session, 0))
    let outcome = {
      use first <- result.try(client.connect(
        "127.0.0.1",
        daemon.port(running),
        False,
      ))
      let outcome = {
        use second <- result.try(client.connect(
          "127.0.0.1",
          daemon.port(running),
          False,
        ))
        let outcome = {
          use _ <- result.try(client.login(first, "u", "p"))
          use _ <- result.try(client.login(second, "u", "p"))
          use _ <- result.try(client.upload(
            first,
            "/shared",
            <<"shared":utf8>>,
            False,
          ))
          use data <- result.try(client.retrieve(second, "/shared", 100))
          use _ <- result.try(require(
            data == <<"shared":utf8>>,
            "sessions did not share disk",
          ))
          use _ <- result.try(client.quit(second))
          client.quit(first)
        }
        client.close(second)
        outcome
      }
      client.close(first)
      outcome
    }
    daemon.stop(running)
    outcome
  })
  |> should.equal(Ok(Nil))
}

pub fn fractional_tls_root_test() {
  tls_fixture(False, fn(port, _) {
    case
      client.connect_with_options("localhost", port, client.ImplicitTls, [
        <<1:1>>,
      ])
    {
      Error(why) ->
        require(
          string.contains(why, "invalid TLS configuration"),
          "invalid TLS root did not produce a Result error",
        )
      Ok(connection) -> {
        client.close(connection)
        Error("fractional TLS root accepted")
      }
    }
  })
  |> should.equal(Ok(Nil))
}

fn tls_transfer(explicit: Bool) -> Result(Nil, String) {
  tls_fixture(explicit, fn(port, roots) {
    use connection <- result.try(client.connect_with_options(
      "localhost",
      port,
      case explicit {
        True -> client.ExplicitTls
        False -> client.ImplicitTls
      },
      roots,
    ))
    let outcome = {
      use _ <- result.try(client.login(connection, "u", "p"))
      use bytes <- result.try(client.retrieve(connection, "/private", 100))
      use _ <- result.try(require(
        bytes == <<"private-data":utf8>>,
        "TLS data differs",
      ))
      use _ <- result.try(client.upload(
        connection,
        "/private",
        <<"private-upload":utf8>>,
        False,
      ))
      client.quit(connection)
    }
    client.close(connection)
    outcome
  })
}

pub fn explicit_ftps_test() {
  tls_transfer(True) |> should.equal(Ok(Nil))
}

pub fn implicit_ftps_test() {
  tls_transfer(False) |> should.equal(Ok(Nil))
}

pub fn untrusted_certificate_test() {
  tls_fixture(False, fn(port, _) {
    case
      client.connect_with_options("localhost", port, client.ImplicitTls, [])
    {
      Error(why) ->
        require(
          string.contains(why, "Unknown CA"),
          "TLS failed for a reason other than trust validation",
        )
      Ok(connection) -> {
        client.close(connection)
        Error("untrusted certificate accepted")
      }
    }
  })
  |> should.equal(Ok(Nil))
}

pub fn wrong_hostname_test() {
  tls_fixture(False, fn(port, roots) {
    case
      client.connect_with_options("127.0.0.1", port, client.ImplicitTls, roots)
    {
      Error(why) ->
        require(
          string.contains(why, "hostname_check_failed"),
          "TLS failed for a reason other than hostname validation",
        )
      Ok(connection) -> {
        client.close(connection)
        Error("wrong hostname accepted")
      }
    }
  })
  |> should.equal(Ok(Nil))
}
