import gleam/result
import gleam_sftp.{type Channel, Packet}
import gleam_sftp/request.{type Request}
import gleam_sftp/response.{type Response, Status}

/// One sequential session owns its backend state and handles.
pub type Backend(state) {
  Backend(
    state: state,
    dispatch: fn(state, Request) -> #(state, Response),
    release: fn(state) -> Nil,
  )
}

/// Releases backend resources on success and protocol or transport errors.
pub fn serve(channel: Channel, backend: Backend(state)) -> Result(Nil, String) {
  let initial = {
    use packet <- result.try(gleam_sftp.receive(channel))
    case packet {
      Packet(1, <<3:32>>) -> gleam_sftp.send(channel, Packet(2, <<3:32>>))
      _ -> Error("expected SFTP INIT v3")
    }
  }
  case initial {
    Error(error) -> {
      backend.release(backend.state)
      Error(error)
    }
    Ok(_) -> loop(channel, backend)
  }
}

/// Shared by stream and OTP subsystem adapters.
/// Errors carry the latest backend, which the adapter must release.
pub fn dispatch(
  backend: Backend(state),
  packet: gleam_sftp.Packet,
) -> Result(#(Backend(state), gleam_sftp.Packet), #(Backend(state), String)) {
  case request.decode(packet) {
    Ok(#(id, request)) -> {
      let #(state, reply) = backend.dispatch(backend.state, request)
      let next = Backend(..backend, state: state)
      case response.encode(id, reply) {
        Ok(packet) -> Ok(#(next, packet))
        Error(error) -> Error(#(next, error))
      }
    }
    Error(_) -> {
      use id <- result.try(
        gleam_sftp.read_u32(packet.payload)
        |> result.map_error(fn(error) { #(backend, error) }),
      )
      let code = case packet.kind {
        3
        | 4
        | 5
        | 6
        | 7
        | 8
        | 9
        | 10
        | 11
        | 12
        | 13
        | 14
        | 15
        | 16
        | 17
        | 18 -> 5
        _ -> 8
      }
      use reply <- result.try(
        response.encode(
          id.0,
          Status(code, "Malformed or unsupported request", ""),
        )
        |> result.map_error(fn(error) { #(backend, error) }),
      )
      Ok(#(backend, reply))
    }
  }
}

fn loop(channel: Channel, backend: Backend(state)) -> Result(Nil, String) {
  case gleam_sftp.receive(channel) {
    Error(error) -> {
      backend.release(backend.state)
      case error {
        "closed" -> Ok(Nil)
        _ -> Error(error)
      }
    }
    Ok(packet) ->
      case dispatch(backend, packet) {
        Error(#(next, error)) -> {
          next.release(next.state)
          Error(error)
        }
        Ok(#(next, reply)) ->
          case gleam_sftp.send(channel, reply) {
            Ok(_) -> loop(channel, next)
            Error(error) -> {
              next.release(next.state)
              Error(error)
            }
          }
      }
  }
}
