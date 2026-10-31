//// Named column decoding using Gleam's native decoders.

import gleam/dynamic/decode.{type Decoder}
import gleam/option.{type Option}

/// Unknown columns are ignored. Missing required columns are decode errors.
pub fn column(
  name: String,
  decoder: Decoder(a),
  next: fn(a) -> Decoder(b),
) -> Decoder(b) {
  decode.field(name, decoder, next)
}

/// SQL NULL becomes None. A missing column still fails.
pub fn nullable(decoder: Decoder(a)) -> Decoder(Option(a)) {
  decode.optional(decoder)
}
