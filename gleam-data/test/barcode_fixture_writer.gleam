import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_data.{Array, Bool, Number, Text}
import gleam_data/barcode
import gleam_data/json

pub type Vector {
  Vector(
    name: String,
    format: barcode.Format,
    input: String,
    expected: List(Int),
    extended: Bool,
  )
}

fn bytes(text: String) -> List(Int) {
  text |> string.to_utf_codepoints |> list.map(string.utf_codepoint_to_int)
}

fn plain(name: String, format: barcode.Format, input: String) -> Vector {
  Vector(name, format, input, bytes(input), False)
}

pub fn vectors() -> List(Vector) {
  let ascii =
    list.repeat(0, 128)
    |> list.index_map(fn(_, i) {
      let assert Ok(cp) = string.utf_codepoint(i)
      cp
    })
    |> string.from_utf_codepoints
  let latin1 =
    list.repeat(0, 256)
    |> list.index_map(fn(_, i) {
      let assert Ok(cp) = string.utf_codepoint(i)
      cp
    })
    |> string.from_utf_codepoints
  let data_sizes = [
    1,
    4,
    6,
    9,
    11,
    13,
    17,
    19,
    23,
    31,
    33,
    37,
    45,
    50,
    63,
    87,
    115,
    145,
    175,
    205,
    281,
    369,
    457,
    577,
    697,
    817,
    1051,
    1305,
    1558,
  ]
  let varied =
    list.repeat(0, 1558)
    |> list.index_map(fn(_, i) {
      let assert Ok(cp) = string.utf_codepoint(65 + { i * 7 + i / 11 } % 26)
      cp
    })
    |> string.from_utf_codepoints
  list.append(
    [
      plain(
        "code39_basic",
        barcode.Code39,
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%",
      ),
      Vector("code39_ascii", barcode.Code39, ascii, bytes(ascii), True),
      Vector(
        "code39_mixed",
        barcode.Code39,
        "a$+/%*\u{0}\u{7f}",
        bytes("a$+/%*\u{0}\u{7f}"),
        True,
      ),
      plain("code93_ascii", barcode.Code93, ascii),
      plain("code128_ascii", barcode.Code128, ascii),
      plain("code128_numeric", barcode.Code128, "12345678901234567890"),
      plain("code128_switches", barcode.Code128, "a12345b123456\u{0}1234c"),
      Vector(
        "code128_fnc1",
        barcode.Code128,
        "\u{f1}123456\u{f1}7890",
        bytes("1234567890"),
        False,
      ),
      Vector(
        "code128_fnc2_fnc3",
        barcode.Code128,
        "A\u{f2}B\u{f3}C",
        bytes("ABC"),
        False,
      ),
      Vector("code128_fnc4_b", barcode.Code128, "\u{f4}A", [193], False),
      Vector("code128_fnc4_a", barcode.Code128, "\u{0}\u{f4}A", [0, 193], False),
      Vector(
        "code128_fnc4_latch",
        barcode.Code128,
        "\u{f4}\u{f4}AB\u{f4}\u{f4}C",
        [193, 194, 67],
        False,
      ),
      Vector(
        "code128_c_to_fnc2",
        barcode.Code128,
        "1234\u{f2}A",
        bytes("1234A"),
        False,
      ),
      plain("codabar", barcode.Codabar, "A0123456789-$:/.+D"),
      plain("itf", barcode.Itf, "123456"),
      plain("ean8", barcode.Ean8, "12345670"),
      plain("ean13", barcode.Ean13, "1234567890128"),
      plain("upca", barcode.UpcA, "123456789012"),
      plain("qr", barcode.QrCode, "hello 2d"),
      plain("datamatrix_numeric", barcode.DataMatrix, "123456"),
      plain("datamatrix_latin1", barcode.DataMatrix, latin1),
      plain(
        "datamatrix_max_latin1",
        barcode.DataMatrix,
        string.repeat("ÿ", 779),
      ),
      plain(
        "datamatrix_max_numeric",
        barcode.DataMatrix,
        string.repeat("1", 3116),
      ),
      plain("datamatrix_max_varied", barcode.DataMatrix, varied),
    ],
    list.map(data_sizes, fn(size) {
      plain(
        "datamatrix_ascii_" <> int.to_string(size),
        barcode.DataMatrix,
        string.repeat("A", size),
      )
    }),
  )
}

fn format_name(format: barcode.Format) -> String {
  case format {
    barcode.Code39 -> "CODE_39"
    barcode.Code93 -> "CODE_93"
    barcode.Code128 -> "CODE_128"
    barcode.Codabar -> "CODABAR"
    barcode.Itf -> "ITF"
    barcode.Ean8 -> "EAN_8"
    barcode.Ean13 -> "EAN_13"
    barcode.UpcA -> "UPC_A"
    barcode.QrCode -> "QR_CODE"
    barcode.DataMatrix -> "DATA_MATRIX"
  }
}

pub fn render() -> Result(String, String) {
  use values <- result.try(
    vectors()
    |> list.try_map(fn(vector) {
      use symbol <- result.try(barcode.encode(vector.input, vector.format))
      let rows =
        barcode.modules(symbol)
        |> list.map(fn(row) {
          Text(
            row
            |> list.map(fn(dark) {
              case dark {
                True -> "1"
                False -> "0"
              }
            })
            |> string.concat,
          )
        })
      let hex =
        vector.expected
        |> list.map(fn(n) {
          let assert Ok(s) = int.to_base_string(n, 16)
          string.pad_start(s, 2, "0")
        })
        |> string.concat
        |> string.lowercase
      Ok(
        gleam_data.object([
          #("name", Text(vector.name)),
          #(
            "codewords",
            Array(
              list.map(expected_codewords(vector.name), fn(n) {
                Number(int.to_string(n))
              }),
            ),
          ),
          #("format", Text(format_name(vector.format))),
          #("input", Text(vector.input)),
          #("expected_hex", Text(hex)),
          #("extended", Bool(vector.extended)),
          #("rows", Array(rows)),
        ]),
      )
    }),
  )
  json.pretty(Array(values))
}

fn expected_codewords(name: String) -> List(Int) {
  case name {
    "code128_numeric" -> [105, 12, 34, 56, 78, 90, 12, 34, 56, 78, 90]
    "code128_fnc1" -> [105, 102, 12, 34, 56, 102, 78, 90]
    "code128_fnc2_fnc3" -> [104, 33, 97, 34, 96, 35]
    "code128_fnc4_b" -> [104, 100, 33]
    "code128_fnc4_a" -> [103, 64, 101, 33]
    "code128_fnc4_latch" -> [104, 100, 100, 33, 34, 100, 100, 35]
    "code128_c_to_fnc2" -> [105, 12, 34, 100, 97, 33]
    _ -> []
  }
}

@external(erlang, "gleam_data_test_ffi", "write_fixture")
fn write_fixture(contents: String) -> Result(Nil, String)

@external(erlang, "gleam_data_test_ffi", "read_fixture")
pub fn read_fixture() -> Result(String, String)

pub fn main() {
  let assert Ok(contents) = render()
  let assert Ok(_) = write_fixture(contents)
}
