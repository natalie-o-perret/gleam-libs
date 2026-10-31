//// Extended ASCII mappings adapted from gozxing v0.1.1 and ZXing.
//// Copyright (c) 2018 Daisuke MAKIUCHI and Copyright 2007-2018 ZXing authors.
//// Translated and modified for Gleam. See NOTICE
//// for the applicable MIT and Apache-2.0 licences and retained attribution.

import gleam/int
import gleam/list
import gleam/result
import gleam/string
import gleam_data/internal/datamatrix
import glqr

pub type Format {
  Ean8
  Ean13
  UpcA
  Code39
  Code93
  Code128
  Codabar
  Itf
  QrCode
  DataMatrix
}

pub opaque type Symbol {
  Symbol(format: Format, rows: List(List(Bool)))
}

fn encode_extra(text: String, format: Format) -> Result(Symbol, String) {
  case format {
    Code128 -> {
      let codes =
        text
        |> string.to_utf_codepoints
        |> list.map(string.utf_codepoint_to_int)
      case
        codes == []
        || list.any(codes, fn(c) { c > 127 && { c < 241 || c > 244 } })
      {
        True ->
          Error(
            "Code 128 requires ASCII text or U+00F1-U+00F4 function sentinels",
          )
        False -> {
          let set = initial_set(codes)
          let start = case set {
            SetA -> 103
            SetB -> 104
            SetC -> 105
          }
          let values = [start, ..code128_values(codes, set)]
          let check =
            values |> list.index_map(fn(n, i) { n * int.max(1, i) }) |> int.sum
          let pattern =
            list.append(values, [check % 103, 106])
            |> list.map(code128_pattern)
            |> string.concat
          Ok(Symbol(format, [bits(pattern)]))
        }
      }
    }
    Code93 -> {
      use values <- result.try(extended_ascii(text, True))
      case values {
        [] -> Error("Code 93 requires non-empty text")
        _ -> {
          let values = list.append(values, [weighted_check(values, 20)])
          let values = list.append(values, [weighted_check(values, 15)])
          let pattern =
            [47, ..list.append(values, [47])]
            |> list.map(code93_pattern)
            |> string.concat
          Ok(Symbol(format, [bits(pattern <> "1")]))
        }
      }
    }
    Codabar -> {
      let chars = string.to_graphemes(text)
      let guards = ["A", "B", "C", "D"]
      case
        list.length(chars) < 3
        || !list.contains(guards, list.first(chars) |> result.unwrap(""))
        || !list.contains(guards, list.last(chars) |> result.unwrap(""))
      {
        True ->
          Error("Codabar requires A-D start and stop guards and a payload")
        False -> {
          use _ <- result.try(
            chars
            |> list.drop(1)
            |> list.take(list.length(chars) - 2)
            |> list.try_map(fn(c) { code_index(c, "0123456789-$:/.+") }),
          )
          use patterns <- result.try(
            list.try_map(chars, fn(c) {
              use n <- result.try(code_index(c, "0123456789-$:/.+ABCD"))
              let encoding =
                at(
                  [
                    3,
                    6,
                    9,
                    96,
                    18,
                    66,
                    33,
                    36,
                    48,
                    72,
                    12,
                    24,
                    69,
                    81,
                    84,
                    21,
                    26,
                    41,
                    11,
                    14,
                  ],
                  n,
                )
              let assert Ok(binary) = int.to_base_string(encoding, 2)
              let widths =
                string.pad_start(binary, 7, "0")
                |> string.replace("0", "n")
                |> string.replace("1", "w")
              Ok(width_pattern(widths))
            }),
          )
          Ok(Symbol(format, [bits(string.join(patterns, "0"))]))
        }
      }
    }
    _ -> Error("not an extended linear format")
  }
}

pub fn dimension(format: Format) -> Int {
  case format {
    QrCode | DataMatrix -> 2
    _ -> 1
  }
}

pub fn modules(symbol: Symbol) -> List(List(Bool)) {
  symbol.rows
}

/// Encode modules, without quiet zones. SVG rendering adds the required margin.
pub fn encode(text: String, format: Format) -> Result(Symbol, String) {
  case format {
    DataMatrix ->
      datamatrix.encode(text) |> result.map(fn(rows) { Symbol(format, rows) })
    Code128 | Code93 | Codabar -> encode_extra(text, format)
    QrCode -> {
      use qr <- result.try(
        glqr.generate(glqr.new(text))
        |> result.map_error(fn(_) { "QR payload is empty or too large" }),
      )
      let #(size, bits) = glqr.to_bits(qr)
      Ok(Symbol(format, bit_rows(bits, size, [], [])))
    }
    Code39 -> {
      case text == "" {
        True -> Error("Code 39 requires non-empty ASCII text")
        False -> {
          use payload <- result.try(
            case
              text
              |> string.to_graphemes
              |> list.all(fn(c) {
                string.contains(
                  "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%",
                  c,
                )
              })
            {
              True -> Ok(text)
              False -> {
                use values <- result.try(extended_ascii(text, False))
                let alphabet =
                  string.to_graphemes(
                    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%$%/+",
                  )
                Ok(
                  values |> list.map(fn(n) { at(alphabet, n) }) |> string.concat,
                )
              }
            },
          )
          use patterns <- result.try(
            string.to_graphemes("*" <> payload <> "*")
            |> list.try_map(code39_pattern),
          )
          Ok(Symbol(format, [bits(string.join(patterns, "0"))]))
        }
      }
    }
    Itf -> {
      use digits <- result.try(digits(text))
      case digits == [] || list.length(digits) % 2 != 0 {
        True -> Error("ITF requires an even, non-zero count of digits")
        False ->
          Ok(Symbol(format, [bits("1010" <> itf_pairs(digits) <> "11101")]))
      }
    }
    _ -> {
      let length = case format {
        Ean8 -> 8
        UpcA -> 12
        _ -> 13
      }
      use digits <- result.try(checked(text, length))
      let digits = case format {
        UpcA -> [0, ..digits]
        _ -> digits
      }
      Ok(Symbol(format, [bits(ean(digits))]))
    }
  }
}

fn bit_rows(
  bits: BitArray,
  width: Int,
  row: List(Bool),
  rows: List(List(Bool)),
) -> List(List(Bool)) {
  case bits {
    <<bit:1, rest:bits>> -> {
      let row = [bit == 1, ..row]
      case list.length(row) == width {
        True -> bit_rows(rest, width, [], [list.reverse(row), ..rows])
        False -> bit_rows(rest, width, row, rows)
      }
    }
    _ -> list.reverse(rows)
  }
}

fn bits(pattern: String) -> List(Bool) {
  pattern |> string.to_graphemes |> list.map(fn(c) { c == "1" })
}

fn code_index(char: String, alphabet: String) -> Result(Int, String) {
  alphabet
  |> string.to_graphemes
  |> list.index_map(fn(c, i) { #(c, i) })
  |> list.key_find(char)
  |> result.map_error(fn(_) { "character is not in the barcode alphabet" })
}

fn weighted_check(values: List(Int), max_weight: Int) -> Int {
  values
  |> list.reverse
  |> list.index_map(fn(n, i) { n * { i % max_weight + 1 } })
  |> int.sum
  |> int.remainder(47)
  |> result.unwrap(0)
}

fn code93_pattern(n: Int) -> String {
  let encoding =
    at(
      [
        0x114,
        0x148,
        0x144,
        0x142,
        0x128,
        0x124,
        0x122,
        0x150,
        0x112,
        0x10A,
        0x1A8,
        0x1A4,
        0x1A2,
        0x194,
        0x192,
        0x18A,
        0x168,
        0x164,
        0x162,
        0x134,
        0x11A,
        0x158,
        0x14C,
        0x146,
        0x12C,
        0x116,
        0x1B4,
        0x1B2,
        0x1AC,
        0x1A6,
        0x196,
        0x19A,
        0x16C,
        0x166,
        0x136,
        0x13A,
        0x12E,
        0x1D4,
        0x1D2,
        0x1CA,
        0x16E,
        0x176,
        0x1AE,
        0x126,
        0x1DA,
        0x1D6,
        0x132,
        0x15E,
      ],
      n,
    )
  let assert Ok(binary) = int.to_base_string(encoding, 2)
  binary
}

type CodeSet {
  SetA
  SetB
  SetC
}

fn digit_pair(codes: List(Int)) -> Bool {
  case codes {
    [a, b, ..] if a >= 48 && a <= 57 && b >= 48 && b <= 57 -> True
    _ -> False
  }
}

fn four_digits(codes: List(Int)) -> Bool {
  digit_pair(codes) && digit_pair(list.drop(codes, 2))
}

fn initial_set(codes: List(Int)) -> CodeSet {
  case codes {
    [241, ..rest] -> initial_set(rest)
    [c, ..] if c < 32 -> SetA
    [_, _] ->
      case digit_pair(codes) {
        True -> SetC
        False -> SetB
      }
    _ ->
      case four_digits(codes) {
        True -> SetC
        False -> SetB
      }
  }
}

fn code128_values(codes: List(Int), set: CodeSet) -> List(Int) {
  case codes {
    [] -> []
    [241, ..rest] -> [102, ..code128_values(rest, set)]
    [c, ..rest] ->
      case set {
        SetC ->
          case digit_pair(codes) {
            True -> {
              let assert [a, b, ..rest] = codes
              [10 * { a - 48 } + b - 48, ..code128_values(rest, SetC)]
            }
            False ->
              case c < 32 {
                True -> [101, ..code128_values(codes, SetA)]
                False -> [100, ..code128_values(codes, SetB)]
              }
          }
        _ ->
          case four_digits(codes) {
            True -> [99, ..code128_values(codes, SetC)]
            False ->
              case c, set {
                242, _ -> [97, ..code128_values(rest, set)]
                243, _ -> [96, ..code128_values(rest, set)]
                244, SetA -> [101, ..code128_values(rest, set)]
                244, _ -> [100, ..code128_values(rest, set)]
                _, SetB if c < 32 -> [101, ..code128_values(codes, SetA)]
                _, SetA if c >= 96 -> [100, ..code128_values(codes, SetB)]
                _, _ -> [
                  case c < 32 {
                    True -> c + 64
                    False -> c - 32
                  },
                  ..code128_values(rest, set)
                ]
              }
          }
      }
  }
}

fn extended_ascii(text: String, code93: Bool) -> Result(List(Int), String) {
  use encoded <- result.try(
    text
    |> string.to_utf_codepoints
    |> list.try_map(fn(cp) {
      let c = string.utf_codepoint_to_int(cp)
      case c {
        _ if c > 127 -> Error("extended Code 39/93 requires ASCII text")
        0 -> Ok([44, 30])
        _ if c <= 26 -> Ok([43, c + 9])
        _ if c <= 31 -> Ok([44, c - 17])
        32 -> Ok([38])
        36 if code93 -> Ok([39])
        37 if code93 -> Ok([42])
        43 if code93 -> Ok([41])
        _ if c <= 44 -> Ok([45, c - 23])
        47 if !code93 -> Ok([45, 24])
        _ if c <= 57 ->
          code_index(
            string.from_utf_codepoints([cp]),
            "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%",
          )
          |> result.map(fn(n) { [n] })
        58 -> Ok([45, 35])
        _ if c <= 63 -> Ok([44, c - 44])
        64 -> Ok([44, 31])
        _ if c <= 90 -> Ok([c - 55])
        _ if c <= 95 -> Ok([44, c - 71])
        96 -> Ok([44, 32])
        _ if c <= 122 -> Ok([46, c - 87])
        _ -> Ok([44, c - 98])
      }
    }),
  )
  Ok(list.flatten(encoded))
}

fn code128_pattern(n: Int) -> String {
  let widths =
    at(
      [
        "212222",
        "222122",
        "222221",
        "121223",
        "121322",
        "131222",
        "122213",
        "122312",
        "132212",
        "221213",
        "221312",
        "231212",
        "112232",
        "122132",
        "122231",
        "113222",
        "123122",
        "123221",
        "223211",
        "221132",
        "221231",
        "213212",
        "223112",
        "312131",
        "311222",
        "321122",
        "321221",
        "312212",
        "322112",
        "322211",
        "212123",
        "212321",
        "232121",
        "111323",
        "131123",
        "131321",
        "112313",
        "132113",
        "132311",
        "211313",
        "231113",
        "231311",
        "112133",
        "112331",
        "132131",
        "113123",
        "113321",
        "133121",
        "313121",
        "211331",
        "231131",
        "213113",
        "213311",
        "213131",
        "311123",
        "311321",
        "331121",
        "312113",
        "312311",
        "332111",
        "314111",
        "221411",
        "431111",
        "111224",
        "111422",
        "121124",
        "121421",
        "141122",
        "141221",
        "112214",
        "112412",
        "122114",
        "122411",
        "142112",
        "142211",
        "241211",
        "221114",
        "413111",
        "241112",
        "134111",
        "111242",
        "121142",
        "121241",
        "114212",
        "124112",
        "124211",
        "411212",
        "421112",
        "421211",
        "212141",
        "214121",
        "412121",
        "111143",
        "111341",
        "131141",
        "114113",
        "114311",
        "411113",
        "411311",
        "113141",
        "114131",
        "311141",
        "411131",
        "211412",
        "211214",
        "211232",
        "2331112",
      ],
      n,
    )
  widths
  |> string.to_graphemes
  |> list.index_map(fn(w, i) {
    let assert Ok(width) = int.parse(w)
    string.repeat(
      case i % 2 {
        0 -> "1"
        _ -> "0"
      },
      width,
    )
  })
  |> string.concat
}

fn digits(text: String) -> Result(List(Int), String) {
  text
  |> string.to_graphemes
  |> list.try_map(fn(c) {
    case int.parse(c) {
      Ok(n) if n >= 0 && n <= 9 -> Ok(n)
      _ -> Error("expected ASCII digits")
    }
  })
}

fn checksum(digits: List(Int)) -> Int {
  let sum =
    digits
    |> list.reverse
    |> list.index_map(fn(n, i) {
      n
      * case i % 2 {
        0 -> 3
        _ -> 1
      }
    })
    |> int.sum
  { 10 - sum % 10 } % 10
}

fn checked(text: String, length: Int) -> Result(List(Int), String) {
  use ds <- result.try(digits(text))
  case list.length(ds) {
    n if n == length - 1 -> Ok(list.append(ds, [checksum(ds)]))
    n if n == length ->
      case list.last(ds) == Ok(checksum(list.take(ds, length - 1))) {
        True -> Ok(ds)
        False -> Error("invalid barcode checksum")
      }
    _ -> Error("incorrect barcode length")
  }
}

fn at(items: List(a), index: Int) -> a {
  let assert Ok(item) = items |> list.drop(index) |> list.first
  item
}

fn left(digit: Int) -> String {
  at(
    [
      "0001101",
      "0011001",
      "0010011",
      "0111101",
      "0100011",
      "0110001",
      "0101111",
      "0111011",
      "0110111",
      "0001011",
    ],
    digit,
  )
}

fn invert(pattern: String) -> String {
  pattern
  |> string.to_graphemes
  |> list.map(fn(c) {
    case c {
      "0" -> "1"
      _ -> "0"
    }
  })
  |> string.concat
}

fn parity(digit: Int) -> String {
  at(
    [
      "LLLLLL",
      "LLGLGG",
      "LLGGLG",
      "LLGGGL",
      "LGLLGG",
      "LGGLLG",
      "LGGGLL",
      "LGLGLG",
      "LGLGGL",
      "LGGLGL",
    ],
    digit,
  )
}

fn ean(digits: List(Int)) -> String {
  let #(front, back) = case digits, list.length(digits) {
    [first, ..rest], 13 -> {
      let front =
        list.zip(list.take(rest, 6), string.to_graphemes(parity(first)))
        |> list.map(fn(pair) {
          case pair.1 {
            "L" -> left(pair.0)
            _ -> left(pair.0) |> invert |> string.reverse
          }
        })
        |> string.concat
      #(front, list.drop(rest, 6))
    }
    _, _ -> #(
      list.take(digits, 4) |> list.map(left) |> string.concat,
      list.drop(digits, 4),
    )
  }
  "101"
  <> front
  <> "01010"
  <> { back |> list.map(fn(n) { invert(left(n)) }) |> string.concat }
  <> "101"
}

fn code39_pattern(char: String) -> Result(String, String) {
  let alphabet =
    string.to_graphemes("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%*")
  let patterns = [
    "nnnwwnwnn",
    "wnnwnnnnw",
    "nnwwnnnnw",
    "wnwwnnnnn",
    "nnnwwnnnw",
    "wnnwwnnnn",
    "nnwwwnnnn",
    "nnnwnnwnw",
    "wnnwnnwnn",
    "nnwwnnwnn",
    "wnnnnwnnw",
    "nnwnnwnnw",
    "wnwnnwnnn",
    "nnnnwwnnw",
    "wnnnwwnnn",
    "nnwnwwnnn",
    "nnnnnwwnw",
    "wnnnnwwnn",
    "nnwnnwwnn",
    "nnnnwwwnn",
    "wnnnnnnww",
    "nnwnnnnww",
    "wnwnnnnwn",
    "nnnnwnnww",
    "wnnnwnnwn",
    "nnwnwnnwn",
    "nnnnnnwww",
    "wnnnnnwwn",
    "nnwnnnwwn",
    "nnnnwnwwn",
    "wwnnnnnnw",
    "nwwnnnnnw",
    "wwwnnnnnn",
    "nwnnwnnnw",
    "wwnnwnnnn",
    "nwwnwnnnn",
    "nwnnnnwnw",
    "wwnnnnwnn",
    "nwwnnnwnn",
    "nwnwnwnnn",
    "nwnwnnnwn",
    "nwnnnwnwn",
    "nnnwnwnwn",
    "nwnnwnwnn",
  ]
  case list.zip(alphabet, patterns) |> list.key_find(char) {
    Ok(widths) -> Ok(width_pattern(widths))
    Error(_) -> Error("character is not in the Code 39 alphabet")
  }
}

fn width_pattern(widths: String) -> String {
  widths
  |> string.to_graphemes
  |> list.index_map(fn(w, i) {
    string.repeat(
      case i % 2 {
        0 -> "1"
        _ -> "0"
      },
      case w {
        "w" -> 3
        _ -> 1
      },
    )
  })
  |> string.concat
}

fn itf_widths(n: Int) -> List(String) {
  at(
    [
      "nnwwn",
      "wnnnw",
      "nwnnw",
      "wwnnn",
      "nnwnw",
      "wnwnn",
      "nwwnn",
      "nnnww",
      "wnnwn",
      "nwnwn",
    ],
    n,
  )
  |> string.to_graphemes
}

fn itf_pairs(ds: List(Int)) -> String {
  case ds {
    [a, b, ..rest] -> {
      let widths =
        list.zip(itf_widths(a), itf_widths(b))
        |> list.flat_map(fn(pair) { [pair.0, pair.1] })
        |> string.concat
      width_pattern(widths) <> itf_pairs(rest)
    }
    _ -> ""
  }
}

/// Decode a pristine, one-module-per-bit EAN/UPC scan line, not a raster image.
pub fn decode_modules(
  input: List(Bool),
  format: Format,
) -> Result(String, String) {
  let pattern =
    input
    |> list.map(fn(b) {
      case b {
        True -> "1"
        False -> "0"
      }
    })
    |> string.concat
    |> string.to_graphemes
    |> list.drop_while(fn(c) { c == "0" })
    |> list.reverse
    |> list.drop_while(fn(c) { c == "0" })
    |> list.reverse
    |> string.concat
  case format {
    Ean8 | Ean13 | UpcA -> decode_ean(pattern, format)
    _ -> Error("module decoding is supported only for EAN and UPC")
  }
}

fn decode_ean(pattern: String, format: Format) -> Result(String, String) {
  let half = case format {
    Ean8 -> 4
    _ -> 6
  }
  let expected = 11 + half * 14
  case
    string.length(pattern) == expected
    && string.starts_with(pattern, "101")
    && string.ends_with(pattern, "101")
    && string.slice(pattern, 3 + half * 7, 5) == "01010"
  {
    False -> Error("invalid EAN guards or length")
    True -> {
      let front = string.slice(pattern, 3, half * 7)
      let back = string.slice(pattern, 8 + half * 7, half * 7)
      use left_digits <- result.try(decode_chunks(front, True, []))
      use right_digits <- result.try(decode_chunks(back, False, []))
      let parity_bits = left_digits |> list.map(fn(p) { p.1 }) |> string.concat
      use prefix <- result.try(case format {
        Ean8 ->
          case parity_bits == "LLLL" {
            True -> Ok("")
            False -> Error("invalid EAN-8 parity")
          }
        _ -> {
          use first <- result.try(
            [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
            |> list.find(fn(n) { parity(n) == parity_bits })
            |> result.map_error(fn(_) { "invalid EAN-13 parity" }),
          )
          Ok(int.to_string(first))
        }
      })
      let text =
        prefix
        <> string.concat(
          list.map(list.append(left_digits, right_digits), fn(p) {
            int.to_string(p.0)
          }),
        )
      use _ <- result.try(
        checked(text, case format {
          Ean8 -> 8
          _ -> 13
        }),
      )
      case format {
        UpcA ->
          case string.starts_with(text, "0") {
            True -> Ok(string.drop_start(text, 1))
            False -> Error("not a UPC-A symbol")
          }
        _ -> Ok(text)
      }
    }
  }
}

fn decode_chunks(
  pattern: String,
  front: Bool,
  acc: List(#(Int, String)),
) -> Result(List(#(Int, String)), String) {
  case pattern {
    "" -> Ok(list.reverse(acc))
    _ -> {
      let chunk = string.slice(pattern, 0, 7)
      let choices =
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
        |> list.flat_map(fn(n) {
          case front {
            True -> [
              #(left(n), #(n, "L")),
              #(left(n) |> invert |> string.reverse, #(n, "G")),
            ]
            False -> [#(invert(left(n)), #(n, "R"))]
          }
        })
      use decoded <- result.try(
        list.key_find(choices, chunk)
        |> result.map_error(fn(_) { "invalid EAN digit" }),
      )
      decode_chunks(string.drop_start(pattern, 7), front, [decoded, ..acc])
    }
  }
}

pub fn svg(symbol: Symbol, width: Int, height: Int) -> Result(String, String) {
  let rows = symbol.rows
  let quiet = case symbol.format {
    QrCode -> 4
    DataMatrix -> 1
    _ -> 10
  }
  let columns = list.first(rows) |> result.map(list.length) |> result.unwrap(0)
  let x_size = columns + 2 * quiet
  let y_size = case symbol.format {
    QrCode | DataMatrix -> list.length(rows) + 2 * quiet
    _ -> 1
  }
  case width < x_size || height < y_size {
    True ->
      Error("barcode dimensions are smaller than its modules and quiet zone")
    False -> {
      let marks =
        rows
        |> list.index_map(fn(row, y) {
          row
          |> list.index_map(fn(dark, x) {
            case dark {
              False -> ""
              True ->
                "<rect x=\""
                <> int.to_string(x + quiet)
                <> "\" y=\""
                <> int.to_string(case symbol.format {
                  QrCode | DataMatrix -> y + quiet
                  _ -> 0
                })
                <> "\" width=\"1\" height=\"1\"/>"
            }
          })
          |> string.concat
        })
        |> string.concat
      Ok(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\""
        <> int.to_string(width)
        <> "\" height=\""
        <> int.to_string(height)
        <> "\" viewBox=\"0 0 "
        <> int.to_string(x_size)
        <> " "
        <> int.to_string(y_size)
        <> "\" preserveAspectRatio=\""
        <> case dimension(symbol.format) {
          2 -> "xMidYMid meet"
          _ -> "none"
        }
        <> "\" shape-rendering=\"crispEdges\"><rect width=\"100%\" height=\"100%\" fill=\"white\"/><g fill=\"black\">"
        <> marks
        <> "</g></svg>",
      )
    }
  }
}
