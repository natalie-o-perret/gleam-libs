/// Salted PBKDF2-SHA256 credentials. The server never retains passwords.
pub opaque type Credential {
  Credential(salt: BitArray, digest: BitArray)
}

@external(erlang, "irc_server_ffi", "salt")
fn salt() -> BitArray

@external(erlang, "irc_server_ffi", "derive")
fn digest(password: String, salt: BitArray) -> BitArray

@external(erlang, "irc_server_ffi", "equal")
fn equal(a: BitArray, b: BitArray) -> Bool

pub fn credential(password: String) -> Result(Credential, String) {
  case password {
    "" -> Error("password must not be empty")
    _ -> {
      let salt = salt()
      Ok(Credential(salt, digest(password, salt)))
    }
  }
}

pub fn verify(credential: Credential, password: String) -> Bool {
  equal(credential.digest, digest(password, credential.salt))
}
