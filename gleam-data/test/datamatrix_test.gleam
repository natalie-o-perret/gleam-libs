import gleam/list
import gleam/string
import gleam_data/barcode
import gleam_data/internal/datamatrix
import gleam_data/xml
import gleeunit/should

pub fn reed_solomon_reference_test() {
  // The original MIT implementation's published ECC200 example.
  datamatrix.parity([142, 164, 186], 5) |> should.equal([114, 25, 5, 88, 102])
}

pub fn datamatrix_sizes_and_borders_test() {
  list.each(
    [
      #(1, 10, 10),
      #(4, 12, 12),
      #(9, 8, 32),
      #(13, 12, 26),
      #(31, 16, 36),
      #(45, 16, 48),
      #(50, 32, 32),
      #(175, 52, 52),
      #(205, 64, 64),
      #(1305, 144, 144),
      #(1558, 144, 144),
    ],
    fn(example) {
      let #(length, height, width) = example
      let assert Ok(symbol) =
        barcode.encode(string.repeat("A", length), barcode.DataMatrix)
      let rows = barcode.modules(symbol)
      list.length(rows) |> should.equal(height)
      list.each(rows, fn(row) { list.length(row) |> should.equal(width) })
      let assert Ok(top) = list.first(rows)
      top
      |> list.index_map(fn(dark, i) { dark == { i % 2 == 0 } })
      |> list.all(fn(b) { b })
      |> should.be_true
      let assert Ok(bottom) = list.last(rows)
      list.all(bottom, fn(dark) { dark }) |> should.be_true
      let assert Ok(svg) = barcode.svg(symbol, 320, 320)
      xml.valid(svg) |> should.be_true
      string.contains(svg, "preserveAspectRatio=\"xMidYMid meet\"")
      |> should.be_true
      barcode.svg(symbol, width + 1, height + 1) |> should.be_error
    },
  )
  barcode.dimension(barcode.DataMatrix) |> should.equal(2)
}

pub fn datamatrix_numeric_and_latin1_test() {
  let assert Ok(symbol) = barcode.encode("123456", barcode.DataMatrix)
  barcode.modules(symbol) |> list.length |> should.equal(10)
  barcode.encode("\u{0}éÿ", barcode.DataMatrix) |> should.be_ok
  barcode.encode("€", barcode.DataMatrix) |> should.be_error
  barcode.encode("😀", barcode.DataMatrix) |> should.be_error
  barcode.encode("", barcode.DataMatrix) |> should.be_error
  barcode.encode(string.repeat("A", 1559), barcode.DataMatrix)
  |> should.be_error
  barcode.encode(string.repeat("1", 3116), barcode.DataMatrix) |> should.be_ok
  barcode.encode(string.repeat("1", 3117), barcode.DataMatrix)
  |> should.be_error
}

pub fn code128_set_c_and_function_inputs_test() {
  let assert Ok(short) = barcode.encode("12345678", barcode.Code128)
  let assert [row] = barcode.modules(short)
  list.length(row) |> should.equal(79)
  list.each(
    [
      "ab123456cd",
      "12345",
      "12",
      "\u{f1}123456\u{f1}7890",
      "A\u{f2}B\u{f3}C",
      "\u{f4}A",
      "\u{0}\u{f4}A",
      "1234\u{f2}A",
    ],
    fn(text) { barcode.encode(text, barcode.Code128) |> should.be_ok },
  )
  barcode.encode("\u{f0}", barcode.Code128) |> should.be_error
  barcode.encode("\u{f5}", barcode.Code128) |> should.be_error
}

pub fn full_ascii_encoders_test() {
  let ascii =
    list.repeat(0, 128)
    |> list.index_map(fn(_, i) {
      let assert Ok(cp) = string.utf_codepoint(i)
      cp
    })
    |> string.from_utf_codepoints
  barcode.encode(ascii, barcode.Code39) |> should.be_ok
  barcode.encode(ascii, barcode.Code93) |> should.be_ok
  barcode.encode("*", barcode.Code39) |> should.be_ok
  barcode.encode("a$+/%", barcode.Code39) |> should.be_ok
}
