import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/list
import gleam/result
import gleam/string

pub type Hash {
  Sha256
  Sha512
}

pub opaque type Scram {
  First(hash: Hash, password: String, nonce: String, bare: String)
  Final(signature: BitArray)
  Finished
}

@external(erlang, "irc_crypto_ffi", "base64")
pub fn base64(data: BitArray) -> String

@external(erlang, "irc_crypto_ffi", "unbase64")
fn unbase64(data: String) -> Result(BitArray, String)

@external(erlang, "irc_crypto_ffi", "nonce")
fn nonce() -> String

@external(erlang, "irc_crypto_ffi", "derive")
fn derive_key(
  hash: Hash,
  password: BitArray,
  salt: BitArray,
  iterations: Int,
) -> BitArray

@external(erlang, "irc_crypto_ffi", "hmac")
fn hmac(hash: Hash, key: BitArray, data: BitArray) -> BitArray

@external(erlang, "irc_crypto_ffi", "digest")
fn digest(hash: Hash, data: BitArray) -> BitArray

@external(erlang, "irc_crypto_ffi", "xor_bytes")
fn xor_bytes(a: BitArray, b: BitArray) -> BitArray

@external(erlang, "irc_crypto_ffi", "equal")
fn equal(a: BitArray, b: BitArray) -> Bool

pub fn plain(
  authzid: String,
  username: String,
  password: String,
  tls: Bool,
) -> Result(List(String), String) {
  case
    tls
    && !string.contains(authzid <> username <> password, "\u{0}")
    && username != ""
  {
    True ->
      Ok(chunks(base64(<<authzid:utf8, 0, username:utf8, 0, password:utf8>>)))
    False -> Error("PLAIN requires TLS and NUL-free credentials")
  }
}

pub fn external(authzid: String) -> List(String) {
  chunks(base64(bit_array.from_string(authzid)))
}

pub fn chunks(encoded: String) -> List(String) {
  case string.length(encoded) {
    0 -> ["+"]
    n if n < 400 -> [encoded]
    _ -> [
      string.slice(encoded, 0, 400),
      ..chunks(string.drop_start(encoded, 400))
    ]
  }
}

pub fn scram(
  hash: Hash,
  username: String,
  password: String,
) -> #(Scram, String) {
  let nonce = nonce()
  let bare =
    "n="
    <> { username |> string.replace("=", "=3D") |> string.replace(",", "=2C") }
    <> ",r="
    <> nonce
  #(First(hash, password, nonce, bare), "n,," <> bare)
}

pub fn next(
  state: Scram,
  challenge: String,
) -> Result(#(Scram, String), String) {
  use _ <- result.try(case string.length(challenge) <= 4096 {
    True -> Ok(Nil)
    False -> Error("SCRAM challenge exceeds 4096 characters")
  })
  case state {
    First(hash, password, nonce, bare) -> {
      use fields <- result.try(fields(challenge))
      use server_nonce <- result.try(
        dict.get(fields, "r") |> result.map_error(fn(_) { "missing nonce" }),
      )
      use salt <- result.try(
        dict.get(fields, "s")
        |> result.map_error(fn(_) { "missing salt" })
        |> result.try(unbase64),
      )
      use iterations <- result.try(
        dict.get(fields, "i")
        |> result.map_error(fn(_) { "missing iterations" })
        |> result.try(fn(s) {
          int.parse(s) |> result.map_error(fn(_) { "invalid iterations" })
        }),
      )
      use _ <- result.try(
        case
          string.starts_with(server_nonce, nonce)
          && server_nonce != nonce
          && iterations >= 4096
          && iterations <= 1_000_000
          && !dict.has_key(fields, "m")
        {
          True -> Ok(Nil)
          False -> Error("unsafe SCRAM challenge")
        },
      )
      let salted =
        derive_key(hash, bit_array.from_string(password), salt, iterations)
      let key = hmac(hash, salted, <<"Client Key":utf8>>)
      let final = "c=biws,r=" <> server_nonce
      let auth = bit_array.from_string(bare <> "," <> challenge <> "," <> final)
      let proof = xor_bytes(key, hmac(hash, digest(hash, key), auth)) |> base64
      let signature =
        hmac(hash, hmac(hash, salted, <<"Server Key":utf8>>), auth)
      Ok(#(Final(signature), final <> ",p=" <> proof))
    }
    Final(signature) -> {
      use fields <- result.try(fields(challenge))
      use actual <- result.try(
        dict.get(fields, "v")
        |> result.map_error(fn(_) { "missing verifier" })
        |> result.try(unbase64),
      )
      case equal(signature, actual) {
        True -> Ok(#(Finished, ""))
        False -> Error("SCRAM server signature mismatch")
      }
    }
    Finished -> Error("SCRAM already complete")
  }
}

fn fields(challenge: String) -> Result(dict.Dict(String, String), String) {
  use pairs <- result.try(
    list.try_map(string.split(challenge, ","), fn(part) {
      string.split_once(part, "=")
      |> result.map_error(fn(_) { "malformed SCRAM field" })
    }),
  )
  let values = dict.from_list(pairs)
  case dict.size(values) == list.length(pairs) {
    True -> Ok(values)
    False -> Error("duplicate SCRAM field")
  }
}
