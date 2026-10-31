import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam_sftp.{type Channel, Packet}
import gleam_sftp/attrs.{type Attributes}
import gleam_sftp/request.{type Request}
import gleam_sftp/response.{type Response}

pub opaque type Client {
  Client(channel: Channel, next_id: Int)
}

pub opaque type File {
  File(handle: BitArray, offset: Int)
}

fn failure(reply: Response) -> String {
  case reply {
    response.Status(code, message, _) ->
      "SFTP status " <> int.to_string(code) <> ": " <> message
    _ -> "unexpected SFTP response"
  }
}

fn open_file(
  client: Client,
  path: String,
  flags: Int,
) -> Result(#(Client, File), String) {
  use pair <- result.try(request(
    client,
    request.Open(path, flags, attrs.empty()),
  ))
  case pair.1 {
    response.Handle(handle) -> Ok(#(pair.0, File(handle, 0)))
    reply -> Error(failure(reply))
  }
}

pub fn open(client: Client, path: String) -> Result(#(Client, File), String) {
  open_file(client, path, 1)
}

pub fn create(client: Client, path: String) -> Result(#(Client, File), String) {
  open_file(client, path, 26)
}

pub fn append(client: Client, path: String) -> Result(#(Client, File), String) {
  open_file(client, path, 6)
}

fn status(client: Client, operation: Request) -> Result(Client, String) {
  use pair <- result.try(request(client, operation))
  case pair.1 {
    response.Status(0, _, _) -> Ok(pair.0)
    reply -> Error(failure(reply))
  }
}

pub fn close_file(client: Client, file: File) -> Result(Client, String) {
  status(client, request.Close(file.handle))
}

/// One bounded block. None means EOF, not an empty successful block.
pub fn read(
  client: Client,
  file: File,
  length: Int,
) -> Result(#(Client, File, Option(BitArray)), String) {
  use pair <- result.try(request(
    client,
    request.Read(file.handle, file.offset, length),
  ))
  case pair.1 {
    response.Data(data) ->
      case
        bit_array.byte_size(data) > 0 && bit_array.byte_size(data) <= length
      {
        True ->
          Ok(#(
            pair.0,
            File(..file, offset: file.offset + bit_array.byte_size(data)),
            Some(data),
          ))
        False -> Error("invalid SFTP read block length")
      }
    response.Status(1, _, _) -> Ok(#(pair.0, file, None))
    reply -> Error(failure(reply))
  }
}

/// Writes one block of at most 32 KiB and advances the sequential offset.
pub fn write(
  client: Client,
  file: File,
  data: BitArray,
) -> Result(#(Client, File), String) {
  use client <- result.try(status(
    client,
    request.Write(file.handle, file.offset, data),
  ))
  Ok(#(client, File(..file, offset: file.offset + bit_array.byte_size(data))))
}

pub fn stat(
  client: Client,
  path: String,
) -> Result(#(Client, Attributes), String) {
  metadata(client, request.Stat(path))
}

pub fn lstat(
  client: Client,
  path: String,
) -> Result(#(Client, Attributes), String) {
  metadata(client, request.Lstat(path))
}

pub fn fstat(
  client: Client,
  file: File,
) -> Result(#(Client, Attributes), String) {
  metadata(client, request.Fstat(file.handle))
}

fn metadata(
  client: Client,
  operation: Request,
) -> Result(#(Client, Attributes), String) {
  use pair <- result.try(request(client, operation))
  case pair.1 {
    response.Attrs(attributes) -> Ok(#(pair.0, attributes))
    reply -> Error(failure(reply))
  }
}

pub fn setstat(
  client: Client,
  path: String,
  attributes: Attributes,
) -> Result(Client, String) {
  status(client, request.Setstat(path, attributes))
}

pub fn fsetstat(
  client: Client,
  file: File,
  attributes: Attributes,
) -> Result(Client, String) {
  status(client, request.Fsetstat(file.handle, attributes))
}

pub fn mkdir(
  client: Client,
  path: String,
  attributes: Attributes,
) -> Result(Client, String) {
  status(client, request.Mkdir(path, attributes))
}

pub fn remove(client: Client, path: String) -> Result(Client, String) {
  status(client, request.Remove(path))
}

pub fn rmdir(client: Client, path: String) -> Result(Client, String) {
  status(client, request.Rmdir(path))
}

pub fn rename(
  client: Client,
  from: String,
  to: String,
) -> Result(Client, String) {
  status(client, request.Rename(from, to))
}

pub fn realpath(
  client: Client,
  path: String,
) -> Result(#(Client, String), String) {
  use pair <- result.try(request(client, request.Realpath(path)))
  case pair.1 {
    response.Names([response.Name(path, _, _)]) -> Ok(#(pair.0, path))
    reply -> Error(failure(reply))
  }
}

/// Collects at most 10,000 names and closes its directory handle on server errors.
pub fn read_dir(
  client: Client,
  path: String,
) -> Result(#(Client, List(response.Name)), String) {
  use pair <- result.try(request(client, request.OpenDir(path)))
  case pair.1 {
    response.Handle(handle) -> read_names(pair.0, handle, [], 0)
    reply -> Error(failure(reply))
  }
}

fn read_names(
  client: Client,
  handle: BitArray,
  names: List(response.Name),
  count: Int,
) -> Result(#(Client, List(response.Name)), String) {
  use pair <- result.try(request(client, request.ReadDir(handle)))
  case pair.1 {
    response.Status(1, _, _) -> {
      use client <- result.try(status(pair.0, request.Close(handle)))
      Ok(#(client, list.reverse(names)))
    }
    response.Names(batch) if batch != [] -> {
      let total = count + list.length(batch)
      case total <= 10_000 {
        True ->
          read_names(
            pair.0,
            handle,
            list.append(list.reverse(batch), names),
            total,
          )
        False -> {
          let _ = status(pair.0, request.Close(handle))
          Error("directory listing exceeds 10,000 entries")
        }
      }
    }
    reply -> {
      let _ = status(pair.0, request.Close(handle))
      Error(failure(reply))
    }
  }
}

/// The caller supplies an authenticated SSH subsystem channel with exact reads.
pub fn connect(channel: Channel) -> Result(Client, String) {
  use _ <- result.try(gleam_sftp.send(channel, Packet(1, <<3:32>>)))
  use packet <- result.try(gleam_sftp.receive(channel))
  case packet {
    Packet(2, <<3:32, extensions:bits>>) -> {
      use _ <- result.try(validate_extensions(extensions, 0))
      Ok(Client(channel, 1))
    }
    _ -> Error("expected SFTP version 3")
  }
}

fn validate_extensions(bytes: BitArray, count: Int) -> Result(Nil, String) {
  case bytes {
    <<>> -> Ok(Nil)
    _ if count < 1024 -> {
      use name <- result.try(gleam_sftp.read_string(bytes))
      use value <- result.try(gleam_sftp.read_string(name.1))
      validate_extensions(value.1, count + 1)
    }
    _ -> Error("too many server extensions")
  }
}

pub fn request(
  client: Client,
  request: Request,
) -> Result(#(Client, Response), String) {
  use packet <- result.try(request.encode(client.next_id, request))
  use _ <- result.try(gleam_sftp.send(client.channel, packet))
  use packet <- result.try(gleam_sftp.receive(client.channel))
  use response <- result.try(response.decode(packet))
  case response.0 == client.next_id {
    True ->
      Ok(#(
        Client(..client, next_id: { client.next_id + 1 } % 4_294_967_296),
        response.1,
      ))
    False -> Error("SFTP response id mismatch")
  }
}
