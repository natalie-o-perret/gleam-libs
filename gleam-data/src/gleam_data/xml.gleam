import gleam/list
import gleam/result
import gleam/string

/// XML has a separate ordered node model, not a lossy object mapping.
pub type Node {
  Element(
    name: String,
    attributes: List(#(String, String)),
    children: List(Node),
  )
  Content(String)
  Comment(String)
  Instruction(target: String, data: String)
}

pub type Document {
  Document(List(Node))
}

@external(erlang, "gleam_data_ffi", "xml_decode")
fn decode_document(input: String) -> Result(Document, String)

@external(erlang, "gleam_data_ffi", "xml_qname")
fn valid_qname(name: String) -> Bool

@external(erlang, "gleam_data_ffi", "xml_pi_target")
fn valid_pi_target(name: String) -> Bool

@external(erlang, "gleam_data_ffi", "xml_text")
fn valid_text(text: String) -> Bool

/// One root element with validated XML 1.0 node fields. External entities and DTDs are disabled.
pub fn decode(input: String) -> Result(Document, String) {
  use document <- result.try(decode_document(input))
  use _ <- result.try(validate(document))
  Ok(document)
}

pub fn valid(input: String) -> Bool {
  result.is_ok(decode(input))
}

/// Validate node fields before constructing markup, then check the complete document.
pub fn encode(document: Document) -> Result(String, String) {
  use _ <- result.try(validate(document))
  let Document(nodes) = document
  let output = string.concat(list.map(nodes, fn(n) { render(n, 0, True) }))
  use _ <- result.try(decode(output))
  Ok(output)
}

fn validate(document: Document) -> Result(Nil, String) {
  let Document(nodes) = document
  list.try_each(nodes, validate_node)
}

fn require(valid: Bool, error: String) -> Result(Nil, String) {
  case valid {
    True -> Ok(Nil)
    False -> Error(error)
  }
}

fn validate_node(node: Node) -> Result(Nil, String) {
  case node {
    Content(text) -> require(valid_text(text), "invalid XML character content")
    Comment(text) ->
      require(
        valid_text(text)
          && !string.contains(text, "--")
          && !string.ends_with(text, "-"),
        "invalid XML comment",
      )
    Instruction(target, data) ->
      require(
        valid_pi_target(target)
          && valid_text(data)
          && !string.contains(data, "?>"),
        "invalid XML processing instruction",
      )
    Element(name, attributes, children) -> {
      use _ <- result.try(require(
        valid_qname(name),
        "invalid XML element QName",
      ))
      use _ <- result.try(
        list.try_each(attributes, fn(pair) {
          require(
            valid_qname(pair.0) && valid_text(pair.1),
            "invalid XML attribute",
          )
        }),
      )
      let names = list.map(attributes, fn(pair) { pair.0 })
      use _ <- result.try(require(
        list.length(list.unique(names)) == list.length(names),
        "duplicate XML attribute",
      ))
      list.try_each(children, validate_node)
    }
  }
}

pub fn format(input: String) -> Result(String, String) {
  use Document(nodes) <- result.try(decode(input))
  Ok(
    nodes
    |> list.filter(fn(node) {
      case node {
        Content(s) -> string.trim(s) != ""
        _ -> True
      }
    })
    |> list.map(fn(node) { render(node, 0, False) <> "\n" })
    |> string.concat,
  )
}

fn escape(text: String) -> String {
  text
  |> string.replace("&", "&amp;")
  |> string.replace("<", "&lt;")
  |> string.replace(">", "&gt;")
}

fn attribute(text: String) -> String {
  text
  |> escape
  |> string.replace("\"", "&quot;")
  |> string.replace("\n", "&#10;")
  |> string.replace("\r", "&#13;")
  |> string.replace("\t", "&#9;")
}

fn render(node: Node, depth: Int, inline: Bool) -> String {
  case node {
    Content(text) -> escape(text)
    Comment(text) -> "<!--" <> text <> "-->"
    Instruction(target, data) -> "<?" <> target <> " " <> data <> "?>"
    Element(name, attributes, children) -> {
      let opening =
        "<"
        <> name
        <> string.concat(
          list.map(attributes, fn(pair) {
            " " <> pair.0 <> "=\"" <> attribute(pair.1) <> "\""
          }),
        )
        <> ">"
      let closing = "</" <> name <> ">"
      let preserve =
        inline
        || list.contains(attributes, #("xml:space", "preserve"))
        || list.any(children, fn(child) {
          case child {
            Content(text) -> string.trim(text) != ""
            _ -> False
          }
        })
      case preserve {
        True ->
          opening
          <> string.concat(
            list.map(children, fn(child) { render(child, depth + 1, True) }),
          )
          <> closing
        False -> {
          let significant =
            list.filter(children, fn(child) {
              case child {
                Content(_) -> False
                _ -> True
              }
            })
          case significant {
            [] -> opening <> closing
            _ ->
              opening
              <> "\n"
              <> string.concat(
                list.map(significant, fn(child) {
                  string.repeat("  ", depth + 1)
                  <> render(child, depth + 1, False)
                  <> "\n"
                }),
              )
              <> string.repeat("  ", depth)
              <> closing
          }
        }
      }
    }
  }
}
