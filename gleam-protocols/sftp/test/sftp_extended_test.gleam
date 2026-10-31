import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam_sftp.{Channel, Packet}
import gleam_sftp/attrs
import gleam_sftp/backend
import gleam_sftp/client
import gleam_sftp/osfs
import gleam_sftp/request
import gleam_sftp/response
import gleam_sftp/server
import gleeunit/should

@external(erlang, "sftp_test_ffi", "with_temp")
fn with_temp(run: fn(String) -> Nil) -> Nil

@external(erlang, "sftp_test_ffi", "write_file")
fn write_file(path: String, data: BitArray) -> Nil

@external(erlang, "sftp_test_ffi", "read_file")
fn read_file(path: String) -> Result(BitArray, String)

@external(erlang, "sftp_test_ffi", "symlink")
fn symlink(target: String, link: String) -> Nil

@external(erlang, "sftp_test_ffi", "hardlink")
fn hardlink(target: String, link: String) -> Nil

@external(erlang, "sftp_test_ffi", "subsystem")
fn subsystem(root: String) -> Nil

@external(erlang, "sftp_test_ffi", "auth_policy")
fn auth_policy() -> Nil

@external(erlang, "sftp_test_ffi", "key_policy")
fn key_policy(root: String) -> Nil

@external(erlang, "sftp_test_ffi", "client_events")
fn client_events() -> Nil

@external(erlang, "sftp_test_ffi", "concurrent_rename")
fn concurrent_rename(root: String) -> Nil

@external(erlang, "sftp_test_ffi", "release_updated_state")
fn release_updated_state() -> Nil

@external(erlang, "sftp_test_ffi", "cleanup_on_error")
fn cleanup_on_error(root: String) -> Nil

@external(erlang, "sftp_test_ffi", "loopback")
fn loopback(
  serve: fn(gleam_sftp.Channel) -> Result(Nil, String),
  run: fn(gleam_sftp.Channel) -> Result(Nil, String),
) -> Result(Nil, String)

pub fn fractional_byte_boundaries_test() {
  let bad = <<1:1>>
  gleam_sftp.encode(Packet(3, bad)) |> should.be_error
  gleam_sftp.string(bad) |> should.be_error
  gleam_sftp.decode(<<5:32, 1, 3:32, bad:bits>>) |> should.be_error
  gleam_sftp.read_string(<<0:32, bad:bits>>) |> should.be_error
  gleam_sftp.read_u32(<<0:32, bad:bits>>) |> should.be_error
  gleam_sftp.read_u64(<<0:64, bad:bits>>) |> should.be_error
  request.encode(1, request.Write(<<>>, 0, bad)) |> should.be_error
  request.encode(1, request.Close(bad)) |> should.be_error
  request.encode(1, request.Fsetstat(bad, attrs.empty())) |> should.be_error
  response.encode(1, response.Handle(bad)) |> should.be_error
  response.encode(1, response.Data(bad)) |> should.be_error
  attrs.encode(attrs.Attributes(..attrs.empty(), extensions: [#(bad, bad)]))
  |> should.be_error
  attrs.decode(<<0:32, bad:bits>>) |> should.be_error
  server.put(server.new(), "/bad", bad) |> should.be_error
  let channel =
    Channel(
      fn(n) {
        case n {
          4 -> Ok(<<1:32>>)
          _ -> Ok(bad)
        }
      },
      fn(_) { panic as "must not write" },
    )
  gleam_sftp.receive(channel) |> should.be_error
  gleam_sftp.send(channel, Packet(3, bad)) |> should.be_error
}

pub fn attribute_operation_wire_test() {
  let a = attrs.Attributes(..attrs.empty(), permissions: Some(384))
  [
    request.Fstat(<<0, 255>>),
    request.Setstat("/f", a),
    request.Fsetstat(<<1>>, a),
  ]
  |> list.each(fn(operation) {
    let assert Ok(packet) = request.encode(42, operation)
    request.decode(packet) |> should.equal(Ok(#(42, operation)))
  })
}

pub fn durable_filesystem_test() {
  with_temp(fn(root) {
    let assert Ok(fs) = osfs.new(root)
    let mode = attrs.Attributes(..attrs.empty(), permissions: Some(448))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Mkdir("/a", mode))
    let assert #(fs, response.Handle(h)) =
      osfs.handle(
        fs,
        request.Open(
          "/a/f",
          27,
          attrs.Attributes(..attrs.empty(), permissions: Some(384)),
        ),
      )
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Write(h, 3, <<0, 255, 10>>))
    let assert #(fs, response.Data(data)) =
      osfs.handle(fs, request.Read(h, 0, 100))
    data |> should.equal(<<0, 0, 0, 0, 255, 10>>)
    let assert #(fs, response.Status(1, _, _)) =
      osfs.handle(fs, request.Read(h, 6, 1))
    let assert #(fs, response.Attrs(metadata)) =
      osfs.handle(fs, request.Fstat(h))
    metadata.size |> should.equal(Some(6))
    metadata.permissions |> should.equal(Some(33_152))
    let changed =
      attrs.Attributes(
        ..attrs.empty(),
        size: Some(2),
        permissions: Some(416),
        times: Some(#(100, 200)),
      )
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Fsetstat(h, changed))
    let assert #(fs, response.Attrs(metadata)) =
      osfs.handle(fs, request.Fstat(h))
    metadata.times |> should.equal(Some(#(100, 200)))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Close(h))
    read_file(root <> "/a/f") |> should.equal(Ok(<<0, 0>>))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Rename("/a", "/b"))
    let assert #(fs, response.Attrs(metadata)) =
      osfs.handle(fs, request.Lstat("/b/f"))
    metadata.permissions |> should.equal(Some(33_184))
    let assert Some(#(_, mtime)) = metadata.times
    mtime |> should.equal(200)
    let assert #(fs, response.Handle(h)) =
      osfs.handle(fs, request.Open("/b/f", 6, attrs.empty()))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Write(h, 0, <<9>>))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Close(h))
    osfs.close_all(fs)
    let assert Ok(fs) = osfs.new(root)
    let assert #(fs, response.Attrs(metadata)) =
      osfs.handle(fs, request.Stat("/b/f"))
    metadata.size |> should.equal(Some(3))
    let assert #(fs, response.Handle(d)) =
      osfs.handle(fs, request.OpenDir("/b"))
    let assert #(fs, response.Names([response.Name("f", _, _)])) =
      osfs.handle(fs, request.ReadDir(d))
    let assert #(fs, response.Status(1, _, _)) =
      osfs.handle(fs, request.ReadDir(d))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Close(d))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Remove("/b/f"))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Rmdir("/b"))
    osfs.close_all(fs)
  })
}

pub fn filesystem_confinement_test() {
  with_temp(fn(root) {
    write_file(root <> "/sentinel", <<1, 2, 3>>)
    symlink(root <> "/sentinel", root <> "/link")
    symlink(root, root <> "/dirlink")
    let assert Ok(fs) = osfs.new(root)
    [
      request.Stat("/../sentinel"),
      request.Stat("/link"),
      request.Lstat("/link"),
      request.Open("/link", 26, attrs.empty()),
      request.Mkdir("/dirlink/escape", attrs.empty()),
      request.Remove("/link"),
      request.Rename("/sentinel", "/link"),
    ]
    |> list.each(fn(operation) {
      let assert #(_, response.Status(code, _, _)) = osfs.handle(fs, operation)
      { code != 0 } |> should.be_true
    })
    read_file(root <> "/sentinel") |> should.equal(Ok(<<1, 2, 3>>))
    osfs.new(root <> "/dirlink") |> should.be_error
    hardlink(root <> "/sentinel", root <> "/hard")
    let assert #(_, response.Status(3, _, _)) =
      osfs.handle(fs, request.Open("/hard", 26, attrs.empty()))
    read_file(root <> "/sentinel") |> should.equal(Ok(<<1, 2, 3>>))
    osfs.close_all(fs)
  })
}

pub fn filesystem_limits_and_rename_test() {
  with_temp(fn(root) {
    let assert Ok(fs) = osfs.new(root)
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Mkdir("/d", attrs.empty()))
    let assert #(fs, response.Handle(h)) =
      osfs.handle(fs, request.Open("/d/f", 27, attrs.empty()))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Write(h, 0, <<7>>))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Rename("/d", "/e"))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Rmdir("/d"))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Open("/d/f", 59, attrs.empty()))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Write(h, 0, <<1:1>>))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Write(h, 1_099_511_627_776, <<1>>))
    let fs =
      list.fold(list.repeat(Nil, 127), fs, fn(fs, _) {
        let assert #(fs, response.Handle(_)) =
          osfs.handle(fs, request.Open("/d/f", 1, attrs.empty()))
        fs
      })
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Open("/d/f", 26, attrs.empty()))
    read_file(root <> "/d/f") |> should.equal(Ok(<<7>>))
    osfs.close_all(fs)
    let assert Ok(fs) = osfs.new(root)
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Rename("/d", "/d/nested"))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(fs, request.Rename("/d", "/e"))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(
        fs,
        request.Setstat(
          "/e/f",
          attrs.Attributes(..attrs.empty(), size: Some(0)),
        ),
      )
    read_file(root <> "/e/f") |> should.equal(Ok(<<>>))
    osfs.close_all(fs)
  })
}

pub fn subsystem_fragmentation_and_cleanup_test() {
  with_temp(fn(root) {
    subsystem(root)
    cleanup_on_error(root)
  })
  auth_policy()
}

pub fn public_key_and_host_trust_policy_test() {
  with_temp(key_policy)
}

pub fn ssh_client_raw_events_test() {
  client_events()
}

pub fn backend_response_error_releases_updated_state_once_test() {
  release_updated_state()
}

pub fn concurrent_rename_does_not_overwrite_test() {
  with_temp(concurrent_rename)
}

pub fn stale_file_handle_cannot_change_replacement_test() {
  with_temp(fn(root) {
    let assert Ok(fs) = osfs.new(root)
    let assert #(fs, response.Handle(h)) =
      osfs.handle(fs, request.Open("/f", 27, attrs.empty()))
    let assert Ok(other) = osfs.new(root)
    let assert #(other, response.Status(0, _, _)) =
      osfs.handle(other, request.Rename("/f", "/moved"))
    let assert #(other, response.Handle(replacement)) =
      osfs.handle(other, request.Open("/f", 27, attrs.empty()))
    let assert #(other, response.Status(0, _, _)) =
      osfs.handle(other, request.Write(replacement, 0, <<42>>))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(
        fs,
        request.Fsetstat(h, attrs.Attributes(..attrs.empty(), size: Some(0))),
      )
    read_file(root <> "/f") |> should.equal(Ok(<<42>>))
    osfs.close_all(fs)
    osfs.close_all(other)
  })
}

pub fn directory_batches_and_attribute_validation_test() {
  with_temp(fn(root) {
    list.repeat(Nil, 65)
    |> list.index_map(fn(_, i) { i })
    |> list.each(fn(i) { write_file(root <> "/f" <> int.to_string(i), <<7>>) })
    let assert Ok(fs) = osfs.new(root)
    let assert #(fs, response.Handle(d)) = osfs.handle(fs, request.OpenDir("/"))
    let assert #(fs, response.Names(first)) =
      osfs.handle(fs, request.ReadDir(d))
    list.length(first) |> should.equal(64)
    let assert #(fs, response.Names(last)) = osfs.handle(fs, request.ReadDir(d))
    list.length(last) |> should.equal(1)
    let assert #(fs, response.Status(1, _, _)) =
      osfs.handle(fs, request.ReadDir(d))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(fs, request.Read(d, 0, 1))
    let extensions =
      attrs.Attributes(..attrs.empty(), extensions: [#(<<1>>, <<2>>)])
    let assert #(_, response.Status(8, _, _)) =
      osfs.handle(fs, request.Open("/f0", 26, extensions))
    read_file(root <> "/f0") |> should.equal(Ok(<<7>>))
    let assert #(_, response.Status(4, _, _)) =
      osfs.handle(
        fs,
        request.Mkdir(
          "/invalid",
          attrs.Attributes(..attrs.empty(), size: Some(0)),
        ),
      )
    let assert #(_, response.Status(2, _, _)) =
      osfs.handle(fs, request.Stat("/invalid"))
    let assert #(fs, response.Attrs(metadata)) =
      osfs.handle(fs, request.Stat("/f0"))
    let assert #(fs, response.Status(0, _, _)) =
      osfs.handle(
        fs,
        request.Setstat(
          "/f0",
          attrs.Attributes(..attrs.empty(), owner: metadata.owner),
        ),
      )
    osfs.close_all(fs)
  })
}

pub fn virtual_directory_rename_test() {
  let assert #(fs, response.Status(0, _, _)) =
    server.handle(server.new(), request.Mkdir("/a", attrs.empty()))
  let assert Ok(fs) = server.put(fs, "/a/f", <<7>>)
  let assert #(_, response.Status(4, _, _)) =
    server.handle(fs, request.Rename("/a", "/a/b"))
  let assert #(fs, response.Status(0, _, _)) =
    server.handle(fs, request.Rename("/a", "/b"))
  server.get(fs, "/b/f") |> should.equal(Ok(<<7>>))
  server.get(fs, "/a/f") |> should.be_error
}

pub fn client_wrappers_durable_loopback_test() {
  with_temp(fn(root) {
    loopback(
      fn(channel) {
        let assert Ok(fs) = osfs.backend(root)
        backend.serve(channel, fs)
      },
      fn(channel) {
        let assert Ok(c) = client.connect(channel)
        let assert Ok(c) = client.mkdir(c, "/a", attrs.empty())
        let assert Ok(#(c, f)) = client.create(c, "/a/f")
        let assert Ok(#(c, f)) = client.write(c, f, <<1, 2, 255>>)
        let assert Ok(#(c, metadata)) = client.fstat(c, f)
        metadata.size |> should.equal(Some(3))
        let assert Ok(c) =
          client.fsetstat(
            c,
            f,
            attrs.Attributes(..attrs.empty(), permissions: Some(384)),
          )
        let assert Ok(c) = client.close_file(c, f)
        let assert Ok(#(c, f)) = client.append(c, "/a/f")
        let assert Ok(#(c, f)) = client.write(c, f, <<4>>)
        let assert Ok(c) = client.close_file(c, f)
        let assert Ok(#(c, f)) = client.open(c, "/a/f")
        let assert Ok(#(c, f, Some(data))) = client.read(c, f, 32_768)
        data |> should.equal(<<1, 2, 255, 4>>)
        let assert Ok(#(c, f, None)) = client.read(c, f, 1)
        let assert Ok(c) = client.close_file(c, f)
        let assert Ok(c) = client.rename(c, "/a", "/b")
        let assert Ok(#(c, [response.Name("f", _, _)])) =
          client.read_dir(c, "/b")
        let assert Ok(#(c, "/b/f")) = client.realpath(c, "/b/f")
        let assert Ok(#(c, metadata)) = client.lstat(c, "/b/f")
        metadata.size |> should.equal(Some(4))
        let assert Ok(c) =
          client.setstat(
            c,
            "/b/f",
            attrs.Attributes(..attrs.empty(), size: Some(1)),
          )
        let assert Ok(#(c, metadata)) = client.stat(c, "/b/f")
        metadata.size |> should.equal(Some(1))
        let assert Ok(c) = client.remove(c, "/b/f")
        let assert Ok(_) = client.rmdir(c, "/b")
        Ok(Nil)
      },
    )
    |> should.equal(Ok(Nil))
  })
}
