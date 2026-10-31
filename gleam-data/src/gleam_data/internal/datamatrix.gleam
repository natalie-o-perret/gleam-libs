//// ECC200 ASCII encodation and placement, adapted from 0x8b/datamatrix.
//// Copyright (c) 2020 Mariusz Gumienny. MIT, see NOTICE.
//// 144x144 ECC ordering checked against gozxing v0.1.1 and ZXing's decoder.
//// Copyright (c) 2018 Daisuke MAKIUCHI and Copyright 2007-2018 ZXing authors.
//// Translated and modified. See NOTICE for MIT/Apache-2.0.

import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/result
import gleam/string

type Layout {
  Layout(
    width: Int,
    height: Int,
    across: Int,
    down: Int,
    capacity: Int,
    errors: Int,
    blocks: Int,
  )
}

pub fn encode(text: String) -> Result(List(List(Bool)), String) {
  let chars =
    text |> string.to_utf_codepoints |> list.map(string.utf_codepoint_to_int)
  case chars == [] || list.any(chars, fn(c) { c > 255 }) {
    True -> Error("Data Matrix requires non-empty ISO-8859-1 text")
    False -> {
      let words = ascii(chars)
      use layout <- result.try(
        list.find(layouts(), fn(l) { l.capacity >= list.length(words) })
        |> result.map_error(fn(_) {
          "Data Matrix payload exceeds ECC200 ASCII capacity"
        }),
      )
      let padded =
        list.append(words, padding(list.length(words), layout.capacity))
      let words =
        list.append(padded, error_words(padded, layout.errors, layout.blocks))
      let data_width = layout.width * layout.across
      let data_height = layout.height * layout.down
      let indexed =
        words |> list.index_map(fn(word, i) { #(i, word) }) |> dict.from_list
      let grid =
        place(indexed, data_width, data_height, 4, 0, True, 0, dict.new())
      let grid = case dict.has_key(grid, #(data_height - 1, data_width - 1)) {
        True -> grid
        False ->
          grid
          |> dict.insert(#(data_height - 1, data_width - 1), True)
          |> dict.insert(#(data_height - 2, data_width - 2), True)
      }
      Ok(
        indices({ layout.height + 2 } * layout.down)
        |> list.map(fn(row) {
          indices({ layout.width + 2 } * layout.across)
          |> list.map(fn(col) {
            let y = row % { layout.height + 2 }
            let x = col % { layout.width + 2 }
            case y, x {
              0, _ -> col % 2 == 0
              _, 0 -> True
              _, _ if y == layout.height + 1 -> True
              _, _ if x == layout.width + 1 -> row % 2 == 1
              _, _ ->
                dict.get(grid, #(
                  row / { layout.height + 2 } * layout.height + y - 1,
                  col / { layout.width + 2 } * layout.width + x - 1,
                ))
                |> result.unwrap(False)
            }
          })
        }),
      )
    }
  }
}

fn indices(count: Int) -> List(Int) {
  list.repeat(0, count) |> list.index_map(fn(_, i) { i })
}

fn layouts() -> List(Layout) {
  [
    Layout(8, 8, 1, 1, 3, 5, 1),
    Layout(10, 10, 1, 1, 5, 7, 1),
    Layout(16, 6, 1, 1, 5, 7, 1),
    Layout(12, 12, 1, 1, 8, 10, 1),
    Layout(14, 6, 2, 1, 10, 11, 1),
    Layout(14, 14, 1, 1, 12, 12, 1),
    Layout(24, 10, 1, 1, 16, 14, 1),
    Layout(16, 16, 1, 1, 18, 14, 1),
    Layout(18, 18, 1, 1, 22, 18, 1),
    Layout(16, 10, 2, 1, 22, 18, 1),
    Layout(20, 20, 1, 1, 30, 20, 1),
    Layout(16, 14, 2, 1, 32, 24, 1),
    Layout(22, 22, 1, 1, 36, 24, 1),
    Layout(24, 24, 1, 1, 44, 28, 1),
    Layout(22, 14, 2, 1, 49, 28, 1),
    Layout(14, 14, 2, 2, 62, 36, 1),
    Layout(16, 16, 2, 2, 86, 42, 1),
    Layout(18, 18, 2, 2, 114, 48, 1),
    Layout(20, 20, 2, 2, 144, 56, 1),
    Layout(22, 22, 2, 2, 174, 68, 1),
    Layout(24, 24, 2, 2, 204, 42, 2),
    Layout(14, 14, 4, 4, 280, 56, 2),
    Layout(16, 16, 4, 4, 368, 36, 4),
    Layout(18, 18, 4, 4, 456, 48, 4),
    Layout(20, 20, 4, 4, 576, 56, 4),
    Layout(22, 22, 4, 4, 696, 68, 4),
    Layout(24, 24, 4, 4, 816, 56, 6),
    Layout(18, 18, 6, 6, 1050, 68, 6),
    Layout(20, 20, 6, 6, 1304, 62, 8),
    Layout(22, 22, 6, 6, 1558, 62, 10),
  ]
}

fn ascii(chars: List(Int)) -> List(Int) {
  case chars {
    [] -> []
    [a, b, ..rest] if a >= 48 && a <= 57 && b >= 48 && b <= 57 -> [
      130 + { a - 48 } * 10 + b - 48,
      ..ascii(rest)
    ]
    [a, ..rest] if a >= 128 -> [235, a - 127, ..ascii(rest)]
    [a, ..rest] -> [a + 1, ..ascii(rest)]
  }
}

fn padding(length: Int, capacity: Int) -> List(Int) {
  case capacity - length {
    0 -> []
    count -> [
      129,
      ..indices(count - 1)
      |> list.map(fn(i) {
        let n = 129 + { 149 * { length + i + 2 } } % 253 + 1
        case n <= 254 {
          True -> n
          False -> n - 254
        }
      })
    ]
  }
}

fn multiply(a: Int, b: Int) -> Int {
  multiply_loop(a, b, 0)
}

fn multiply_loop(a: Int, b: Int, product: Int) -> Int {
  case b {
    0 -> product
    _ -> {
      let product = case int.bitwise_and(b, 1) {
        1 -> int.bitwise_exclusive_or(product, a)
        _ -> product
      }
      let doubled = a * 2
      let a = case doubled >= 256 {
        True -> int.bitwise_exclusive_or(doubled, 0x12D)
        False -> doubled
      }
      multiply_loop(a, b / 2, product)
    }
  }
}

/// Internal RS helper, exposed for standard codeword regression vectors.
pub fn parity(data: List(Int), count: Int) -> List(Int) {
  let #(generator, _) =
    list.fold(indices(count), #([1], 2), fn(acc, _) {
      let polynomial =
        list.zip(list.append(acc.0, [0]), [
          0,
          ..list.map(acc.0, fn(c) { multiply(c, acc.1) })
        ])
        |> list.map(fn(pair) { int.bitwise_exclusive_or(pair.0, pair.1) })
      #(polynomial, multiply(acc.1, 2))
    })
  list.fold(data, list.repeat(0, count), fn(state, word) {
    let assert [first, ..rest] = state
    let factor = int.bitwise_exclusive_or(first, word)
    list.zip(list.append(rest, [0]), list.drop(generator, 1))
    |> list.map(fn(pair) {
      int.bitwise_exclusive_or(pair.0, multiply(factor, pair.1))
    })
  })
}

fn error_words(words: List(Int), errors: Int, blocks: Int) -> List(Int) {
  let indexed = list.index_map(words, fn(word, i) { #(word, i) })
  let blocks =
    indices(blocks)
    |> list.map(fn(block) {
      indexed
      |> list.filter(fn(pair) { pair.1 % blocks == block })
      |> list.map(fn(pair) { pair.0 })
      |> parity(errors)
    })
  // The 144x144 symbol's two shorter blocks lead each ECC interleave group.
  let blocks = case blocks {
    [a, b, c, d, e, f, g, h, i, j] -> [i, j, a, b, c, d, e, f, g, h]
    _ -> blocks
  }
  indices(errors)
  |> list.flat_map(fn(i) {
    list.map(blocks, fn(block) {
      let assert Ok(word) = block |> list.drop(i) |> list.first
      word
    })
  })
}

fn place(
  words: Dict(Int, Int),
  width: Int,
  height: Int,
  row: Int,
  col: Int,
  upper: Bool,
  pos: Int,
  grid: Dict(#(Int, Int), Bool),
) -> Dict(#(Int, Int), Bool) {
  case row >= height && col >= width {
    True -> grid
    False -> {
      let points = case dict.has_key(grid, #(row, col)) {
        True -> []
        False -> shape(row, col, width, height)
      }
      let grid = case points {
        [] -> grid
        _ -> {
          let assert Ok(word) = dict.get(words, pos)
          points
          |> list.index_map(fn(point, i) { #(point, i) })
          |> list.fold(grid, fn(grid, pair) {
            let #(y, x) = wrap(pair.0.0, pair.0.1, width, height)
            dict.insert(
              grid,
              #(y, x),
              int.bitwise_and(word, int.bitwise_shift_left(1, 7 - pair.1)) != 0,
            )
          })
        }
      }
      let pos = case points {
        [] -> pos
        _ -> pos + 1
      }
      case upper {
        True ->
          case row - 2 >= 0 && col + 2 < width {
            True ->
              place(words, width, height, row - 2, col + 2, True, pos, grid)
            False ->
              place(words, width, height, row - 1, col + 5, False, pos, grid)
          }
        False ->
          case row + 2 < height && col - 2 >= 0 {
            True ->
              place(words, width, height, row + 2, col - 2, False, pos, grid)
            False ->
              place(words, width, height, row + 5, col - 1, True, pos, grid)
          }
      }
    }
  }
}

fn wrap(row: Int, col: Int, width: Int, height: Int) -> #(Int, Int) {
  case row, col {
    _, _ if row < 0 ->
      wrap(row + height, col + 4 - { height + 4 } % 8, width, height)
    _, _ if col < 0 ->
      wrap(row + 4 - { width + 4 } % 8, col + width, width, height)
    _, _ -> #(row, col)
  }
}

fn shape(row: Int, col: Int, width: Int, height: Int) -> List(#(Int, Int)) {
  case row, col {
    _, 0 if row == height -> [
      #(height - 1, 0),
      #(height - 1, 1),
      #(height - 1, 2),
      #(0, width - 2),
      #(0, width - 1),
      #(1, width - 1),
      #(2, width - 1),
      #(3, width - 1),
    ]
    _, 0 if row == height - 2 && width % 4 != 0 -> [
      #(height - 3, 0),
      #(height - 2, 0),
      #(height - 1, 0),
      #(0, width - 4),
      #(0, width - 3),
      #(0, width - 2),
      #(0, width - 1),
      #(1, width - 1),
    ]
    _, 0 if row == height - 2 && width % 8 == 4 -> [
      #(height - 3, 0),
      #(height - 2, 0),
      #(height - 1, 0),
      #(0, width - 2),
      #(0, width - 1),
      #(1, width - 1),
      #(2, width - 1),
      #(3, width - 1),
    ]
    _, 2 if row == height + 4 && width % 8 == 0 -> [
      #(height - 1, 0),
      #(height - 1, width - 1),
      #(0, width - 3),
      #(0, width - 2),
      #(0, width - 1),
      #(1, width - 3),
      #(1, width - 2),
      #(1, width - 1),
    ]
    _, _ if row >= 0 && row < height && col >= 0 && col < width -> [
      #(row - 2, col - 2),
      #(row - 2, col - 1),
      #(row - 1, col - 2),
      #(row - 1, col - 1),
      #(row - 1, col),
      #(row, col - 2),
      #(row, col - 1),
      #(row, col),
    ]
    _, _ -> []
  }
}
