import gleam/bit_array
import gleam/list
import gleam/result
import gleam_sftp.{type Packet, Packet}
import gleam_sftp/attrs.{type Attributes}

pub type Name {
  Name(filename: String, longname: String, attributes: Attributes)
}

pub type Response {
  Status(code: Int, message: String, language: String)
  Handle(BitArray)
  Data(BitArray)
  Names(List(Name))
  Attrs(Attributes)
}

pub fn encode(id: Int, response: Response) -> Result(Packet, String) {
  use _ <- result.try(case response {
    Handle(value) | Data(value) -> gleam_sftp.bytes(value)
    _ -> Ok(Nil)
  })
  use _ <- result.try(case gleam_sftp.u32(id) {
    True -> Ok(Nil)
    False -> Error("invalid response id")
  })
  use pair <- result.try(case response {
    Status(code, message, language) ->
      case gleam_sftp.u32(code) {
        True ->
          Ok(
            #(101, <<
              code:32,
              gleam_sftp.text(message):bits,
              gleam_sftp.text(language):bits,
            >>),
          )
        False -> Error("invalid status code")
      }
    Handle(handle) -> {
      use handle <- result.try(gleam_sftp.string(handle))
      Ok(#(102, handle))
    }
    Data(data) -> {
      use data <- result.try(gleam_sftp.string(data))
      Ok(#(103, data))
    }
    Names(names) -> {
      use _ <- result.try(case list.length(names) <= 1000 {
        True -> Ok(Nil)
        False -> Error("too many directory entries")
      })
      use names_encoded <- result.try(
        list.try_map(names, fn(name) {
          use attributes <- result.try(attrs.encode(name.attributes))
          Ok(<<
            gleam_sftp.text(name.filename):bits,
            gleam_sftp.text(name.longname):bits,
            attributes:bits,
          >>)
        }),
      )
      Ok(
        #(104, <<
          list.length(names):32,
          { bit_array.concat(names_encoded) }:bits,
        >>),
      )
    }
    Attrs(attributes) -> {
      use attributes <- result.try(attrs.encode(attributes))
      Ok(#(105, attributes))
    }
  })
  Ok(Packet(pair.0, <<id:32, pair.1:bits>>))
}

pub fn decode(packet: Packet) -> Result(#(Int, Response), String) {
  use id <- result.try(gleam_sftp.read_u32(packet.payload))
  use pair <- result.try(case packet.kind {
    101 -> {
      use code <- result.try(gleam_sftp.read_u32(id.1))
      use message <- result.try(gleam_sftp.read_text(code.1))
      use language <- result.try(gleam_sftp.read_text(message.1))
      Ok(#(Status(code.0, message.0, language.0), language.1))
    }
    102 | 103 -> {
      use value <- result.try(gleam_sftp.read_string(id.1))
      Ok(#(
        case packet.kind {
          102 -> Handle(value.0)
          _ -> Data(value.0)
        },
        value.1,
      ))
    }
    104 -> {
      use count <- result.try(gleam_sftp.read_u32(id.1))
      case count.0 <= 1000 {
        True -> {
          use names <- result.try(names(count.1, count.0, []))
          Ok(#(Names(names.0), names.1))
        }
        False -> Error("too many directory entries")
      }
    }
    105 -> {
      use attributes <- result.try(attrs.decode(id.1))
      Ok(#(Attrs(attributes.0), attributes.1))
    }
    _ -> Error("unexpected SFTP response type")
  })
  case pair.1 {
    <<>> -> Ok(#(id.0, pair.0))
    _ -> Error("trailing response data")
  }
}

fn names(
  data: BitArray,
  count: Int,
  acc: List(Name),
) -> Result(#(List(Name), BitArray), String) {
  case count {
    0 -> Ok(#(list.reverse(acc), data))
    _ -> {
      use filename <- result.try(gleam_sftp.read_text(data))
      use longname <- result.try(gleam_sftp.read_text(filename.1))
      use attributes <- result.try(attrs.decode(longname.1))
      names(attributes.1, count - 1, [
        Name(filename.0, longname.0, attributes.0),
        ..acc
      ])
    }
  }
}
