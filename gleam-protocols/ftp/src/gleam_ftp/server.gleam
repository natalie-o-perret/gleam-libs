import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam_ftp.{type Command, Reply}
import gleam_ftp/filesystem.{type Filesystem, type Metadata, Metadata}
import gleam_ftp/transport.{type Listener, type Socket}

pub type Entry {
  File(BitArray)
  Directory
}

pub opaque type Session {
  Session(
    entries: Dict(String, Entry),
    authenticate: fn(String, String) -> Bool,
    user: String,
    logged_in: Bool,
    cwd: String,
    rename_from: Option(String),
    restart: Int,
    passive: Option(Listener),
    active: Option(#(String, Int)),
    filesystem: Option(Filesystem),
    ascii: Bool,
    banner: String,
    welcome: String,
    passive_start: Int,
    passive_end: Int,
    control_timeout: Int,
  )
}

/// An isolated, bounded virtual filesystem. Credentials are checked by the caller.
pub fn new(authenticate: fn(String, String) -> Bool) -> Session {
  Session(
    dict.from_list([#("/", Directory)]),
    authenticate,
    "",
    False,
    "/",
    None,
    0,
    None,
    None,
    None,
    False,
    "Gleam FTP",
    "Logged in",
    0,
    0,
    300_000,
  )
}

pub fn configure(
  session: Session,
  banner: String,
  welcome: String,
  passive_start: Int,
  passive_end: Int,
) -> Result(Session, String) {
  use _ <- result.try(gleam_ftp.format_reply(Reply(220, [banner])))
  use _ <- result.try(gleam_ftp.format_reply(Reply(230, [welcome])))
  case passive_start, passive_end {
    0, 0 ->
      Ok(
        Session(
          ..session,
          banner: banner,
          welcome: welcome,
          passive_start: 0,
          passive_end: 0,
        ),
      )
    start, end if start >= 1024 && end >= start && end <= 65_535 ->
      Ok(
        Session(
          ..session,
          banner: banner,
          welcome: welcome,
          passive_start: start,
          passive_end: end,
        ),
      )
    _, _ -> Error("invalid passive port range")
  }
}

pub fn with_filesystem(session: Session, fs: Filesystem) -> Session {
  Session(..session, filesystem: Some(fs))
}

pub fn with_control_timeout(
  session: Session,
  milliseconds: Int,
) -> Result(Session, String) {
  case milliseconds >= 1000 && milliseconds <= 3_600_000 {
    True -> Ok(Session(..session, control_timeout: milliseconds))
    False -> Error("control timeout must be between one second and one hour")
  }
}

fn stat(session: Session, path: String) -> Result(Metadata, String) {
  case session.filesystem {
    Some(fs) -> fs.stat(path)
    None ->
      case dict.get(session.entries, path) {
        Ok(entry) ->
          Ok(Metadata(
            string.split(path, "/") |> list.last |> result.unwrap(""),
            entry == Directory,
            case entry {
              File(b) -> bit_array.byte_size(b)
              Directory -> 0
            },
            "19700101000000",
          ))
        Error(_) -> Error("not found")
      }
  }
}

fn entries(session: Session, path: String) -> Result(List(Metadata), String) {
  case session.filesystem {
    Some(fs) -> fs.list(path)
    None -> {
      use info <- result.try(stat(session, path))
      case info.directory {
        False -> Error("not a directory")
        True ->
          session.entries
          |> dict.keys
          |> list.filter(fn(p) { p != path && parent(p) == path })
          |> list.sort(string.compare)
          |> list.try_map(stat(session, _))
      }
    }
  }
}

pub fn put(
  session: Session,
  path: String,
  data: BitArray,
) -> Result(Session, String) {
  use _ <- result.try(case bit_array.bit_size(data) % 8 {
    0 -> Ok(Nil)
    _ -> Error("data must contain whole bytes")
  })
  use path <- result.try(gleam_ftp.resolve("/", path))
  case session.filesystem {
    Some(fs) -> fs.write(path, data) |> result.map(fn(_) { session })
    None -> put_virtual(session, path, data)
  }
}

fn put_virtual(
  session: Session,
  path: String,
  data: BitArray,
) -> Result(Session, String) {
  use _ <- result.try(parent_exists(session, path))
  use _ <- result.try(case dict.get(session.entries, path) {
    Ok(Directory) -> Error("cannot overwrite a directory")
    _ -> Ok(Nil)
  })
  let entries = dict.insert(session.entries, path, File(data))
  let size =
    list.fold(dict.values(entries), 0, fn(n, e) {
      case e {
        File(b) -> n + bit_array.byte_size(b)
        Directory -> n
      }
    })
  case size <= 16_777_216 && dict.size(entries) <= 1000 && path != "/" {
    True -> Ok(Session(..session, entries: entries))
    False -> Error("virtual filesystem quota exceeded")
  }
}

pub fn get(session: Session, path: String) -> Result(BitArray, String) {
  use path <- result.try(gleam_ftp.resolve("/", path))
  case session.filesystem {
    Some(fs) -> fs.read(path)
    None ->
      case dict.get(session.entries, path) {
        Ok(File(data)) -> Ok(data)
        _ -> Error("not a file")
      }
  }
}

fn parent(path: String) -> String {
  let parts =
    string.split(path, "/") |> list.reverse |> list.drop(1) |> list.reverse
  case string.join(parts, "/") {
    "" -> "/"
    other -> other
  }
}

fn parent_exists(session: Session, path: String) -> Result(Nil, String) {
  case dict.get(session.entries, parent(path)) {
    Ok(Directory) -> Ok(Nil)
    _ -> Error("parent directory does not exist")
  }
}

fn cleanup(session: Session) -> Session {
  case session.passive {
    None -> Nil
    Some(listener) -> transport.close_listener(listener)
  }
  Session(..session, passive: None, active: None)
}

fn reply(socket: Socket, code: Int, text: String) -> Result(Nil, String) {
  use wire <- result.try(gleam_ftp.format_reply(Reply(code, [text])))
  transport.send(socket, bit_array.from_string(wire))
}

pub fn serve(socket: Socket, session: Session) -> Result(Session, String) {
  use _ <- result.try(case transport.trusted_local(socket) {
    True -> Ok(Nil)
    False -> Error("plaintext server only accepts trusted local peers")
  })
  use _ <- result.try(reply(socket, 220, session.banner))
  serve_loop(socket, session)
}

fn serve_loop(socket: Socket, session: Session) -> Result(Session, String) {
  let next = {
    use line <- result.try(transport.receive_line_timeout(
      socket,
      session.control_timeout,
    ))
    use command <- result.try(gleam_ftp.parse(line))
    dispatch(socket, session, command)
  }
  case next {
    Error(error) -> {
      let _ = cleanup(session)
      Error(error)
    }
    Ok(#(session, True)) -> Ok(cleanup(session))
    Ok(#(session, False)) -> serve_loop(socket, session)
  }
}

fn answer(
  socket: Socket,
  session: Session,
  code: Int,
  text: String,
) -> Result(#(Session, Bool), String) {
  use _ <- result.try(reply(socket, code, text))
  Ok(#(session, False))
}

fn dispatch(
  socket: Socket,
  session: Session,
  command: Command,
) -> Result(#(Session, Bool), String) {
  case command.name {
    "QUIT" -> {
      use _ <- result.try(reply(socket, 221, "Goodbye"))
      Ok(#(session, True))
    }
    "USER" ->
      answer(
        socket,
        Session(
          ..cleanup(session),
          user: command.argument,
          logged_in: False,
          cwd: "/",
          restart: 0,
          rename_from: None,
          ascii: False,
        ),
        331,
        "Password required",
      )
    "PASS" -> {
      let session =
        Session(
          ..cleanup(session),
          logged_in: False,
          cwd: "/",
          restart: 0,
          rename_from: None,
          ascii: False,
        )
      case
        session.user != ""
        && session.authenticate(session.user, command.argument)
      {
        True ->
          answer(
            socket,
            Session(..session, logged_in: True),
            230,
            session.welcome,
          )
        False ->
          answer(
            socket,
            Session(..session, logged_in: False),
            530,
            "Authentication failed",
          )
      }
    }
    "NOOP" -> answer(socket, session, 200, "OK")
    "SYST" -> answer(socket, session, 215, "UNIX Type: L8")
    "FEAT" -> {
      use wire <- result.try(
        gleam_ftp.format_reply(
          Reply(211, [
            "Features",
            " EPSV",
            " EPRT",
            " SIZE",
            " MDTM",
            " MLSD",
            " REST STREAM",
            "End",
          ]),
        ),
      )
      use _ <- result.try(transport.send(socket, bit_array.from_string(wire)))
      Ok(#(session, False))
    }
    "HELP" ->
      answer(
        socket,
        session,
        214,
        "USER PASS TYPE PWD CWD EPSV PASV PORT EPRT RETR STOR APPE LIST NLST MLSD SIZE MDTM REST MKD RMD DELE RNFR RNTO QUIT",
      )
    "AUTH" | "PBSZ" | "PROT" ->
      answer(socket, session, 502, "TLS server is not supported")
    _ if !session.logged_in -> answer(socket, session, 530, "Log in first")
    "PWD" ->
      answer(
        socket,
        session,
        257,
        "\"" <> string.replace(session.cwd, "\"", "\"\"") <> "\"",
      )
    "TYPE" ->
      case command.argument {
        "I" ->
          answer(socket, Session(..session, ascii: False), 200, "Binary mode")
        "A" | "A N" ->
          answer(socket, Session(..session, ascii: True), 200, "ASCII mode")
        _ -> answer(socket, session, 504, "Unsupported representation")
      }
    "EPSV" | "PASV" -> {
      let session = cleanup(session)
      use listener <- result.try(transport.listen_range(
        session.passive_start,
        session.passive_end,
      ))
      let session = Session(..session, passive: Some(listener.0))
      let text = case command.name {
        "EPSV" ->
          "Entering Extended Passive Mode (|||"
          <> int.to_string(listener.1)
          <> "|)"
        _ ->
          "Entering Passive Mode (127,0,0,1,"
          <> int.to_string(listener.1 / 256)
          <> ","
          <> int.to_string(listener.1 % 256)
          <> ")"
      }
      let code = case command.name {
        "EPSV" -> 229
        _ -> 227
      }
      case answer(socket, session, code, text) {
        Error(error) -> {
          let _ = cleanup(session)
          Error(error)
        }
        success -> success
      }
    }
    "PORT" | "EPRT" -> {
      let session = cleanup(session)
      case transport.active_target(socket, command.name, command.argument) {
        Ok(target) ->
          answer(
            socket,
            Session(..session, active: Some(target)),
            200,
            "Active target accepted",
          )
        Error(_) ->
          answer(
            socket,
            session,
            501,
            "Active target must match control peer and use an unprivileged port",
          )
      }
    }
    "CWD" | "CDUP" -> {
      let target = case command.name {
        "CDUP" -> ".."
        _ -> command.argument
      }
      case gleam_ftp.resolve(session.cwd, target) {
        Ok(path) ->
          case stat(session, path) {
            Ok(Metadata(_, True, _, _)) ->
              answer(
                socket,
                Session(..session, cwd: path),
                250,
                "Directory changed",
              )
            _ -> answer(socket, session, 550, "Not a directory")
          }
        Error(_) -> answer(socket, session, 550, "Invalid path")
      }
    }
    "REST" ->
      case int.parse(command.argument) {
        Ok(n) if n >= 0 && n <= 16_777_216 ->
          answer(
            socket,
            Session(..session, restart: n),
            350,
            "Restart accepted",
          )
        _ -> answer(socket, session, 501, "Invalid restart offset")
      }
    _ -> path_command(socket, session, command)
  }
}

fn path_command(
  socket: Socket,
  session: Session,
  command: Command,
) -> Result(#(Session, Bool), String) {
  case gleam_ftp.resolve(session.cwd, command.argument) {
    Error(_) -> answer(socket, session, 550, "Invalid path")
    Ok(path) ->
      case session.filesystem, command.name {
        Some(fs), "MKD" ->
          mutation(
            socket,
            session,
            fs.mkdir(path),
            257,
            "\"" <> path <> "\" created",
          )
        Some(fs), "DELE" ->
          mutation(socket, session, fs.remove(path, False), 250, "Deleted")
        Some(fs), "RMD" ->
          case path == session.cwd {
            True ->
              answer(socket, session, 550, "Cannot remove current directory")
            False ->
              mutation(socket, session, fs.remove(path, True), 250, "Removed")
          }
        Some(fs), "RNFR" ->
          case fs.stat(path) {
            Ok(_) if path != "/" ->
              answer(
                socket,
                Session(..session, rename_from: Some(path)),
                350,
                "Rename accepted",
              )
            _ ->
              answer(
                socket,
                Session(..session, rename_from: None),
                550,
                "Unavailable",
              )
          }
        Some(fs), "RNTO" ->
          case session.rename_from {
            Some(from) -> {
              let session = Session(..session, rename_from: None)
              case fs.rename(from, path) {
                Error(_) -> answer(socket, session, 550, "Cannot rename")
                Ok(_) -> {
                  let cwd = case
                    session.cwd == from
                    || string.starts_with(session.cwd, from <> "/")
                  {
                    True ->
                      path
                      <> string.drop_start(session.cwd, string.length(from))
                    False -> session.cwd
                  }
                  answer(socket, Session(..session, cwd: cwd), 250, "Renamed")
                }
              }
            }
            None -> answer(socket, session, 503, "RNFR required")
          }
        _, "MDTM" ->
          case stat(session, path) {
            Ok(info) -> answer(socket, session, 213, info.modified)
            Error(_) -> answer(socket, session, 550, "Unavailable")
          }
        _, _ ->
          case command.name {
            "SIZE" ->
              case stat(session, path) {
                Ok(Metadata(_, False, size, _)) ->
                  answer(socket, session, 213, int.to_string(size))
                _ -> answer(socket, session, 550, "Not a file")
              }
            "MKD" ->
              case
                parent_exists(session, path),
                dict.has_key(session.entries, path),
                dict.size(session.entries) < 1000
              {
                Ok(_), False, True ->
                  answer(
                    socket,
                    Session(
                      ..session,
                      entries: dict.insert(session.entries, path, Directory),
                    ),
                    257,
                    "Directory created",
                  )
                _, _, _ ->
                  answer(socket, session, 550, "Cannot create directory")
              }
            "DELE" ->
              case dict.get(session.entries, path) {
                Ok(File(_)) ->
                  answer(
                    socket,
                    Session(
                      ..session,
                      entries: dict.delete(session.entries, path),
                    ),
                    250,
                    "Deleted",
                  )
                _ -> answer(socket, session, 550, "Not a file")
              }
            "RMD" ->
              case
                dict.get(session.entries, path),
                list.any(dict.keys(session.entries), fn(p) {
                  p != path && string.starts_with(p, path <> "/")
                })
              {
                Ok(Directory), False if path != "/" && path != session.cwd ->
                  answer(
                    socket,
                    Session(
                      ..session,
                      entries: dict.delete(session.entries, path),
                    ),
                    250,
                    "Directory removed",
                  )
                _, _ ->
                  answer(
                    socket,
                    session,
                    550,
                    "Directory is not empty or unavailable",
                  )
              }
            "RNFR" ->
              case dict.get(session.entries, path) {
                Ok(File(_)) ->
                  answer(
                    socket,
                    Session(..session, rename_from: Some(path)),
                    350,
                    "Rename accepted",
                  )
                _ -> answer(socket, session, 550, "Only files can be renamed")
              }
            "RNTO" ->
              case session.rename_from {
                None -> answer(socket, session, 503, "RNFR required")
                Some(from) -> {
                  let session = Session(..session, rename_from: None)
                  case
                    get(session, from),
                    parent_exists(session, path),
                    dict.has_key(session.entries, path)
                  {
                    Ok(data), Ok(_), False ->
                      answer(
                        socket,
                        Session(
                          ..session,
                          entries: session.entries
                            |> dict.delete(from)
                            |> dict.insert(path, File(data)),
                        ),
                        250,
                        "Renamed",
                      )
                    _, _, _ -> answer(socket, session, 550, "Cannot rename")
                  }
                }
              }
            "RETR" | "STOR" | "APPE" | "LIST" | "NLST" | "MLSD" ->
              transfer(socket, session, command.name, path)
            _ -> answer(socket, session, 502, "Command not supported")
          }
      }
  }
}

fn mutation(
  socket: Socket,
  session: Session,
  outcome: Result(Nil, String),
  code: Int,
  text: String,
) -> Result(#(Session, Bool), String) {
  case outcome {
    Ok(_) -> answer(socket, session, code, text)
    Error(_) -> answer(socket, session, 550, "Filesystem operation failed")
  }
}

fn transfer(
  socket: Socket,
  session: Session,
  name: String,
  path: String,
) -> Result(#(Session, Bool), String) {
  case session.passive, session.active {
    None, None -> answer(socket, session, 425, "Set up a data connection first")
    _, _ -> {
      let accepted = case session.passive, session.active {
        Some(listener), _ -> {
          let accepted = transport.accept_peer(listener, socket)
          transport.close_listener(listener)
          accepted
        }
        _, Some(#(host, port)) -> transport.connect_peer(socket, host, port)
        _, _ -> Error("no data channel")
      }
      let session = Session(..session, passive: None, active: None)
      case accepted {
        Error(_) -> answer(socket, session, 425, "Data connection failed")
        Ok(data) -> {
          let transfer = {
            use _ <- result.try(reply(socket, 150, "Opening data connection"))
            case name {
              "STOR" | "APPE" -> {
                use bytes <- result.try(transport.read_all(data, 1_048_576))
                let bytes = case session.ascii {
                  True -> gleam_ftp.decode_ascii(bytes)
                  False -> bytes
                }
                case name, session.filesystem {
                  "APPE", Some(fs) ->
                    fs.append(path, bytes) |> result.map(fn(_) { session })
                  _, _ -> {
                    use bytes <- result.try(case name {
                      "APPE" ->
                        case get(session, path) {
                          Ok(previous) -> Ok(<<previous:bits, bytes:bits>>)
                          Error(_) -> Ok(bytes)
                        }
                      _ -> Ok(bytes)
                    })
                    put(session, path, bytes)
                  }
                }
              }
              "RETR" -> {
                use bytes <- result.try(get(session, path))
                let restart = session.restart
                case bytes {
                  <<_:bytes-size(restart), remaining:bits>> -> {
                    let remaining = case session.ascii {
                      True -> gleam_ftp.encode_ascii(remaining)
                      False -> remaining
                    }
                    use _ <- result.try(transport.send(data, remaining))
                    Ok(Session(..session, restart: 0))
                  }
                  _ -> Error("restart beyond file")
                }
              }
              _ -> {
                use contents <- result.try(entries(session, path))
                let lines =
                  contents
                  |> list.map(fn(info) {
                    let basename = info.name
                    case name {
                      "NLST" -> basename
                      "MLSD" ->
                        "type="
                        <> case info.directory {
                          True -> "dir"
                          False -> "file"
                        }
                        <> ";size="
                        <> int.to_string(info.size)
                        <> ";modify="
                        <> info.modified
                        <> "; "
                        <> basename
                      _ ->
                        {
                          case info.directory {
                            True -> "drwxr-xr-x 1 owner group 0 Jan 01 00:00 "
                            False ->
                              "-rw-r--r-- 1 owner group "
                              <> int.to_string(info.size)
                              <> " Jan 01 00:00 "
                          }
                        }
                        <> basename
                    }
                  })
                  |> string.join("\r\n")
                use _ <- result.try(transport.send(
                  data,
                  bit_array.from_string(case lines {
                    "" -> ""
                    _ -> lines <> "\r\n"
                  }),
                ))
                Ok(session)
              }
            }
          }
          transport.close(data)
          case transfer {
            Ok(session) -> answer(socket, session, 226, "Transfer complete")
            Error(_) ->
              answer(
                socket,
                Session(..session, restart: 0),
                550,
                "Transfer failed",
              )
          }
        }
      }
    }
  }
}
