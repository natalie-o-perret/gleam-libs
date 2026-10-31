import gleam/int
import gleam/list
import gleam/result
import gleam_irc.{type Message}

pub type Entry {
  Entry(timestamp: Int, id: String, target: String, message: Message)
}

pub type Selector {
  Timestamp(Int)
  MessageId(String)
}

pub type Query {
  Latest
  LatestAfter(Selector)
  Before(Selector)
  After(Selector)
  Around(Selector)
  Between(Selector, Selector)
}

pub opaque type History {
  History(limit: Int, entries: List(Entry))
}

pub fn new(limit: Int) -> Result(History, String) {
  case limit > 0 && limit <= 100_000 {
    True -> Ok(History(limit, []))
    False -> Error("invalid history limit")
  }
}

pub fn append(history: History, entry: Entry) -> History {
  History(history.limit, list.take([entry, ..history.entries], history.limit))
}

/// Restrict entries before resolving references, selecting or limiting results.
pub fn filter(history: History, keep: fn(Entry) -> Bool) -> History {
  History(..history, entries: list.filter(history.entries, keep))
}

pub fn select(
  history: History,
  target: String,
  query: Query,
  limit: Int,
) -> Result(#(List(Entry), Bool), String) {
  use _ <- result.try(case limit > 0 && limit <= 1000 {
    True -> Ok(Nil)
    False -> Error("history query limit must be 1..1000")
  })
  let entries =
    history.entries
    |> list.reverse
    |> list.filter(fn(e) {
      gleam_irc.casefold(e.target) == gleam_irc.casefold(target)
    })
  case query {
    Latest -> Ok(latest(entries, limit))
    Before(selector) -> {
      use index <- result.try(resolve(entries, selector))
      Ok(latest(relative(entries, index, True), limit))
    }
    After(selector) -> {
      use index <- result.try(resolve(entries, selector))
      let matches = relative(entries, index, False)
      Ok(#(list.take(matches, limit), list.length(matches) <= limit))
    }
    Around(selector) -> {
      use index <- result.try(resolve(entries, selector))
      let left = relative(entries, index, True)
      let right = relative(entries, index, False)
      let left_size = int.min(list.length(left), limit / 2)
      let right_size = int.min(list.length(right), limit - left_size)
      let left_size = int.min(list.length(left), limit - right_size)
      Ok(#(
        list.append(latest(left, left_size).0, list.take(right, right_size)),
        list.length(left) + list.length(right) <= limit,
      ))
    }
    Between(a, b) -> {
      use a <- result.try(resolve(entries, a))
      use b <- result.try(resolve(entries, b))
      let forward =
        a.0 < b.0 || { a.0 == b.0 && a.1 >= 0 && b.1 >= 0 && a.1 < b.1 }
      let matches =
        entries
        |> list.index_map(fn(e, i) { #(e, i) })
        |> list.filter(fn(pair) {
          case forward {
            True -> matches(pair, a, False) && matches(pair, b, True)
            False -> matches(pair, a, True) && matches(pair, b, False)
          }
        })
        |> list.map(fn(pair) { pair.0 })
      case forward {
        True -> Ok(#(list.take(matches, limit), list.length(matches) <= limit))
        False -> Ok(latest(matches, limit))
      }
    }
    LatestAfter(selector) -> {
      use index <- result.try(resolve(entries, selector))
      Ok(latest(relative(entries, index, False), limit))
    }
  }
}

fn latest(entries: List(Entry), limit: Int) -> #(List(Entry), Bool) {
  #(
    entries |> list.reverse |> list.take(limit) |> list.reverse,
    list.length(entries) <= limit,
  )
}

fn matches(pair: #(Entry, Int), reference: #(Int, Int), before: Bool) -> Bool {
  let current = case reference.1 >= 0 {
    True -> pair.1
    False -> pair.0.timestamp
  }
  let pivot = case reference.1 >= 0 {
    True -> reference.1
    False -> reference.0
  }
  case before {
    True -> current < pivot
    False -> current > pivot
  }
}

fn relative(
  entries: List(Entry),
  reference: #(Int, Int),
  before: Bool,
) -> List(Entry) {
  entries
  |> list.index_map(fn(e, i) { #(e, i) })
  |> list.filter(fn(pair) { matches(pair, reference, before) })
  |> list.map(fn(pair) { pair.0 })
}

fn resolve(
  entries: List(Entry),
  selector: Selector,
) -> Result(#(Int, Int), String) {
  case selector {
    Timestamp(n) -> Ok(#(n, -1))
    MessageId(id) ->
      entries
      |> list.index_map(fn(e, i) { #(e, i) })
      |> list.find(fn(pair) { pair.0.id == id })
      |> result.map(fn(pair) { #(pair.0.timestamp, pair.1) })
      |> result.map_error(fn(_) { "unknown message id" })
  }
}
