import gleam/list
import gleam/string
import gleam_data/barcode
import gleeunit/should

fn pattern(format: barcode.Format, text: String) -> String {
  let assert Ok(symbol) = barcode.encode(text, format)
  let assert [row] = barcode.modules(symbol)
  row
  |> list.map(fn(dark) {
    case dark {
      True -> "1"
      False -> "0"
    }
  })
  |> string.concat
}

pub fn code128_check_digit_vector_test() {
  // Start B, A, B, checksum 102, stop.
  pattern(barcode.Code128, "AB")
  |> should.equal("110100100001010001100010001011000111101011101100011101011")
  pattern(barcode.Code128, "\u{0}a\u{1}") |> string.length |> should.equal(90)
  barcode.encode("😀", barcode.Code128) |> should.be_error
  barcode.encode("", barcode.Code128) |> should.be_error
}

pub fn code93_checks_vector_test() {
  // A has C checksum A and K checksum U, followed by stop and termination bar.
  pattern(barcode.Code93, "A")
  |> should.equal("1010111101101010001101010001100101101010111101")
  barcode.encode("lowercase", barcode.Code93) |> should.be_ok
  barcode.encode("", barcode.Code93) |> should.be_error
}

pub fn codabar_validation_test() {
  list.each(["1234", "A1A2B", "A1Z", "AB", "a123b"], fn(text) {
    barcode.encode(text, barcode.Codabar) |> should.be_error
  })
  pattern(barcode.Codabar, "A0B") |> string.length |> should.equal(39)
}
