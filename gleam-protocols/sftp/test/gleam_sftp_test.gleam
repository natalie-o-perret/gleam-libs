import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam_sftp.{type Channel, Packet}
import gleam_sftp/attrs
import gleam_sftp/client
import gleam_sftp/request
import gleam_sftp/response.{Attrs, Data, Handle, Names, Status}
import gleam_sftp/server
import gleeunit
import gleeunit/should

pub fn main() {
  gleeunit.main()
}

@external(erlang, "sftp_test_ffi", "loopback")
fn loopback(
  server: fn(Channel) -> Result(Nil, String),
  client: fn(Channel) -> Result(Nil, String),
) -> Result(Nil, String)

pub fn packet_test() {
  let packet = Packet(1, <<3:32>>)
  gleam_sftp.encode(packet)
  |> result.try(gleam_sftp.decode)
  |> should.equal(Ok(#(packet, <<>>)))
  gleam_sftp.decode(<<0:32>>) |> result.is_error |> should.be_true
  gleam_sftp.decode(<<16_777_217:32>>) |> result.is_error |> should.be_true
  gleam_sftp.decode(<<5:32, 1, 0>>) |> result.is_error |> should.be_true
  gleam_sftp.read_string(<<99:32, 0>>) |> result.is_error |> should.be_true
}

pub fn truncated_channel_body_test() {
  let channel =
    gleam_sftp.Channel(
      fn(length) {
        case length {
          4 -> Ok(<<5:32>>)
          _ -> Error("closed")
        }
      },
      fn(_) { Ok(Nil) },
    )
  gleam_sftp.receive(channel)
  |> should.equal(Error("truncated SFTP packet body"))
}

pub fn attributes_test() {
  let attributes =
    attrs.Attributes(Some(0), Some(#(0, 0)), Some(0), Some(#(0, 0)), [
      #(<<"key":utf8>>, <<0, 255>>),
    ])
  attrs.encode(attributes)
  |> result.try(attrs.decode)
  |> should.equal(Ok(#(attributes, <<>>)))
  attrs.encode(attrs.Attributes(None, None, None, Some(#(1, 2)), []))
  |> should.equal(Ok(<<8:32, 1:32, 2:32>>))
  attrs.decode(<<16:32, 0:32>>) |> result.is_error |> should.be_true
  attrs.decode(<<8:32, 1:32>>) |> result.is_error |> should.be_true
}

pub fn request_codec_test() {
  [
    request.Open("file", 27, attrs.empty()),
    request.Read(<<"h1":utf8>>, 99, 100),
    request.Write(<<"h1":utf8>>, 0, <<0, 255>>),
    request.Mkdir("dir", attrs.empty()),
    request.Rename("a", "b"),
  ]
  |> list.each(fn(r) {
    request.encode(42, r)
    |> result.try(request.decode)
    |> should.equal(Ok(#(42, r)))
  })
  request.encode(1, request.Read(<<>>, 0, 1_000_000))
  |> result.is_error
  |> should.be_true
  request.decode(Packet(4, <<1:32, 1:32, 97, 0>>))
  |> result.is_error
  |> should.be_true
}

pub fn confinement_and_handle_test() {
  server.resolve("../../escape") |> result.is_error |> should.be_true
  server.resolve("/safe/../file") |> should.equal(Ok("/file"))
  let #(state, _) =
    server.handle(server.new(), request.Open("file", 27, attrs.empty()))
  let #(_, reply) = server.handle(state, request.ReadDir(<<"h1":utf8>>))
  reply |> should.equal(Status(4, "Not a directory handle", ""))
  let #(state, reply) =
    server.handle(state, request.Write(<<"h1":utf8>>, 0, <<"test":utf8>>))
  reply |> should.equal(Status(0, "", ""))
  let #(_, reply) = server.handle(state, request.Read(<<"h1":utf8>>, 0, 4))
  reply |> should.equal(Data(<<"test":utf8>>))
  let #(_, reply) =
    server.handle(state, request.Write(<<"unknown":utf8>>, 0, <<>>))
  reply |> should.equal(Status(4, "Invalid handle", ""))
}

pub fn exhausted_handle_limit_does_not_truncate_test() {
  let assert Ok(state) = server.put(server.new(), "/file", <<"keep":utf8>>)
  let state =
    list.fold(list.repeat(Nil, 128), state, fn(state, _) {
      server.handle(state, request.Open("/file", 1, attrs.empty())).0
    })
  let #(state, reply) =
    server.handle(state, request.Open("/file", 26, attrs.empty()))
  reply |> should.equal(Status(4, "Handle limit exceeded", ""))
  server.get(state, "/file") |> should.equal(Ok(<<"keep":utf8>>))
}

pub fn directory_cannot_be_overwritten_test() {
  let #(state, _) =
    server.handle(server.new(), request.Mkdir("/dir", attrs.empty()))
  server.put(state, "/dir", <<"bad":utf8>>) |> result.is_error |> should.be_true
}

fn success(
  client: client.Client,
  r: request.Request,
) -> Result(client.Client, String) {
  use pair <- result.try(client.request(client, r))
  case pair.1 {
    Status(0, _, _) -> Ok(pair.0)
    _ -> Error("expected successful status")
  }
}

pub fn subsystem_loopback_test() {
  loopback(
    fn(channel) {
      use state <- result.try(server.serve(channel, server.new()))
      use bytes <- result.try(server.get(state, "/dir/renamed"))
      case bytes {
        <<0, 255, 1, 2>> -> Ok(Nil)
        _ -> Error("file differs")
      }
    },
    fn(channel) {
      use connection <- result.try(client.connect(channel))
      use connection <- result.try(success(
        connection,
        request.Mkdir("/dir", attrs.empty()),
      ))
      use pair <- result.try(client.request(
        connection,
        request.Open("/dir/file", 27, attrs.empty()),
      ))
      use handle <- result.try(case pair.1 {
        Handle(h) -> Ok(h)
        _ -> Error("missing handle")
      })
      use connection <- result.try(success(
        pair.0,
        request.Write(handle, 0, <<0, 255, 1, 2>>),
      ))
      use pair <- result.try(client.request(
        connection,
        request.Read(handle, 0, 4),
      ))
      use _ <- result.try(case pair.1 {
        Data(<<0, 255, 1, 2>>) -> Ok(Nil)
        _ -> Error("read differs")
      })
      use pair <- result.try(client.request(pair.0, request.Read(handle, 4, 4)))
      use _ <- result.try(case pair.1 {
        Status(1, _, _) -> Ok(Nil)
        _ -> Error("missing EOF")
      })
      use connection <- result.try(success(pair.0, request.Close(handle)))
      use connection <- result.try(success(
        connection,
        request.Rename("/dir/file", "/dir/renamed"),
      ))
      use pair <- result.try(client.request(
        connection,
        request.Stat("/dir/renamed"),
      ))
      use _ <- result.try(case pair.1 {
        Attrs(a) if a.size == Some(4) -> Ok(Nil)
        _ -> Error("stat differs")
      })
      use pair <- result.try(client.request(pair.0, request.OpenDir("/dir")))
      use handle <- result.try(case pair.1 {
        Handle(h) -> Ok(h)
        _ -> Error("missing directory handle")
      })
      use pair <- result.try(client.request(pair.0, request.ReadDir(handle)))
      use _ <- result.try(case pair.1 {
        Names([name]) if name.filename == "renamed" -> Ok(Nil)
        _ -> Error("directory differs")
      })
      use pair <- result.try(client.request(pair.0, request.ReadDir(handle)))
      use _ <- result.try(case pair.1 {
        Status(1, _, _) -> Ok(Nil)
        _ -> Error("directory did not drain")
      })
      use pair <- result.try(client.request(
        pair.0,
        request.Stat("/../../escape"),
      ))
      case pair.1 {
        Status(3, _, _) -> Ok(Nil)
        _ -> Error("path escape accepted")
      }
    },
  )
  |> should.equal(Ok(Nil))
}
