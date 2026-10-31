import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list

pub opaque type State {
  State(
    index: Int,
    hash: BitArray,
    length: Int,
    requested: Int,
    blocks: Dict(Int, BitArray),
  )
}

@external(erlang, "torrent_ffi", "sha1")
pub fn sha1(data: BitArray) -> BitArray

pub fn new(index: Int, hash: BitArray, length: Int) -> Result(State, String) {
  case
    index >= 0
    && bit_array.bit_size(hash) == 160
    && length > 0
    && length <= 16_777_216
  {
    True -> Ok(State(index, hash, length, 0, dict.new()))
    False -> Error("invalid piece index, hash or size")
  }
}

pub fn next_request(state: State) -> Result(#(State, Int, Int), Nil) {
  case state.requested >= state.length {
    True -> Error(Nil)
    False -> {
      let size = int.min(16_384, state.length - state.requested)
      Ok(#(
        State(..state, requested: state.requested + size),
        state.requested,
        size,
      ))
    }
  }
}

pub fn store(
  state: State,
  offset: Int,
  data: BitArray,
) -> Result(State, String) {
  let size = bit_array.byte_size(data)
  case
    bit_array.bit_size(data) % 8 == 0
    && offset >= 0
    && offset % 16_384 == 0
    && offset < state.length
    && size == int.min(16_384, state.length - offset)
  {
    False -> Error("block is unaligned or has incorrect size")
    True ->
      case dict.get(state.blocks, offset) {
        Ok(previous) if previous != data -> Error("conflicting duplicate block")
        _ -> Ok(State(..state, blocks: dict.insert(state.blocks, offset, data)))
      }
  }
}

pub fn complete(state: State) -> Bool {
  dict.size(state.blocks) == { state.length + 16_383 } / 16_384
}

pub fn data(state: State) -> Result(BitArray, String) {
  case complete(state) {
    False -> Error("piece is incomplete")
    True -> {
      let bytes =
        state.blocks
        |> dict.to_list
        |> list.sort(fn(a, b) { int.compare(a.0, b.0) })
        |> list.map(fn(pair) { pair.1 })
        |> bit_array.concat
      case sha1(bytes) == state.hash {
        True -> Ok(bytes)
        False -> Error("piece hash mismatch")
      }
    }
  }
}
