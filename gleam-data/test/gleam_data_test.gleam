import gleam/dict
import gleam/list
import gleam/string
import gleam_data.{
  type Path, Array, Bool, Index, Key, Null, Number, Object, Text,
}
import gleam_data/anonymize
import gleam_data/barcode
import gleam_data/json
import gleam_data/pretty
import gleam_data/toml
import gleam_data/xml
import gleam_data/yaml
import gleeunit
import gleeunit/should

@external(erlang, "gleam_data_test_ffi", "reset")
fn reset() -> Nil

@external(erlang, "gleam_data_test_ffi", "push")
fn push(path: Path) -> Nil

@external(erlang, "gleam_data_test_ffi", "get")
fn calls() -> List(Path)

pub fn main() {
  gleeunit.main()
}

pub fn walk_order_and_errors_test() {
  let value =
    gleam_data.object([
      #("b", Array([Text("x"), Text("y")])),
      #("a", gleam_data.object([#("d", Number("1")), #("c", Number("2"))])),
    ])
  reset()
  gleam_data.walk(value, fn(path, _) {
    push(path)
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
  calls()
  |> should.equal([
    [],
    [Key("a")],
    [Key("a"), Key("c")],
    [Key("a"), Key("d")],
    [Key("b")],
    [Key("b"), Index(0)],
    [Key("b"), Index(1)],
  ])
  reset()
  gleam_data.walk(value, fn(path, _) {
    push(path)
    case path {
      [Key("a")] -> Error("stop")
      _ -> Ok(Nil)
    }
  })
  |> should.equal(Error("stop"))
  calls() |> should.equal([[], [Key("a")]])
}

pub fn transform_postorder_and_immutability_test() {
  let original =
    gleam_data.object([#("b", Number("1")), #("a", Array([Number("2")]))])
  reset()
  let assert Ok(output) =
    gleam_data.transform(original, fn(path, value) {
      push(path)
      case value {
        Number(n) -> Ok(Number(n <> "0"))
        _ -> Ok(value)
      }
    })
  calls() |> should.equal([[Key("a"), Index(0)], [Key("a")], [Key("b")], []])
  json.encode(output) |> should.equal(Ok("{\"a\":[20],\"b\":10}"))
  json.encode(original) |> should.equal(Ok("{\"a\":[2],\"b\":1}"))
  gleam_data.transform(original, fn(_, _) { Error("stop") })
  |> should.equal(Error("stop"))
}

pub fn shared_and_empty_values_test() {
  let child = gleam_data.object([#("id", Null)])
  reset()
  gleam_data.walk(Array([child, child]), fn(path, _) {
    push(path)
    Ok(Nil)
  })
  |> should.equal(Ok(Nil))
  calls() |> list.length |> should.equal(5)
  let empty = Array([Null, Array([]), gleam_data.object([])])
  gleam_data.transform(empty, fn(_, v) { Ok(v) }) |> should.equal(Ok(empty))
}

pub fn json_format_preserves_numbers_test() {
  let source = "{\"z\":\"<>&\",\"n\":9007199254740993,\"fraction\":1.2300e+45}"
  let expected =
    "{\n  \"fraction\": 1.2300e+45,\n  \"n\": 9007199254740993,\n  \"z\": \"<>&\"\n}\n"
  json.format(source) |> should.equal(Ok(expected))
  json.format(expected) |> should.equal(Ok(expected))
  json.compact(" { \"items\" : [1, 2], \"text\" : \"<>&\" } ")
  |> should.equal(Ok("{\"items\":[1,2],\"text\":\"<>&\"}"))
  list.each(["", "{} []", "{", "[01]", "1 trailing", "\"\\ud800\""], fn(s) {
    json.valid(s) |> should.be_false
  })
  json.encode(Number("not a number")) |> should.be_error
  json.decode("[true,false,null,\"hi\\n😀\"]")
  |> should.equal(Ok(Array([Bool(True), Bool(False), Null, Text("hi\n😀")])))
}

pub fn yaml_stream_and_roundtrip_test() {
  let source =
    "# first\nz: &item \"quoted\"\na: *item\n---\nlist:\n    - value\n"
  let assert Ok(docs) = yaml.decode_all(source)
  list.length(docs) |> should.equal(2)
  let assert Ok(formatted) = yaml.format(source)
  yaml.decode_all(formatted) |> should.equal(Ok(docs))
  yaml.format(formatted) |> should.equal(Ok(formatted))
  string.contains(formatted, "---\n") |> should.be_true
  yaml.format("---\n---\n") |> should.equal(Ok("null\n---\nnull\n"))
  yaml.decode("one: 1\n---\ntwo: 2\n") |> should.be_error
  list.each(["a: [", "ok: true\n---\n[", "ok: true\n\tbad"], fn(s) {
    yaml.valid(s) |> should.be_false
  })
  yaml.decode("{[one, two]: value}") |> should.be_error
  let value =
    gleam_data.object([
      #("null_text", Text("null")),
      #("empty", Array([])),
      #("nested", Array([gleam_data.object([#("x", Bool(True))])])),
    ])
  let assert Ok(encoded) = yaml.encode(value)
  yaml.decode(encoded) |> should.equal(Ok(value))
}

pub fn toml_roundtrip_and_validation_test() {
  let source = "# comment\nz = \"last\"\na=1\n"
  let assert Ok(formatted) = toml.format(source)
  formatted |> should.equal("\"a\" = 1\n\"z\" = \"last\"\n")
  toml.format(formatted) |> should.equal(Ok(formatted))
  let source =
    "offset = 1979-05-27T07:32:00Z\nlocal-date = 1979-05-27\nlocal-time = 07:32:00\nlocal-date-time = 1979-05-27T07:32:00\n[[products]]\nname = \"hammer\"\n[[products]]\nname = \"nail\"\n"
  let assert Ok(value) = toml.decode(source)
  let assert Ok(encoded) = toml.encode(value)
  toml.decode(encoded) |> should.equal(Ok(value))
  list.each(["a = [", "a=1\na=2\n"], fn(s) { toml.valid(s) |> should.be_false })
  list.each(["", " \n\t", "# comment"], fn(s) {
    toml.format(s) |> should.equal(Ok("\n"))
  })
  toml.encode(Null) |> should.be_error
  toml.encode(gleam_data.object([#("a", Null)])) |> should.be_error
  toml.encode(
    gleam_data.object([#("a", gleam_data.DateTime("1979-05-27\nextra=1"))]),
  )
  |> should.be_error
}

pub fn xml_format_mixed_and_namespaces_test() {
  let source = "<root><group><item id=\"1\">x</item><empty/></group></root>"
  let expected =
    "<root>\n  <group>\n    <item id=\"1\">x</item>\n    <empty></empty>\n  </group>\n</root>\n"
  xml.format(source) |> should.equal(Ok(expected))
  xml.format(expected) |> should.equal(Ok(expected))
  let mixed = "<p>Hello <b>world</b> and <i>XML</i>!</p>"
  xml.format(mixed) |> should.equal(Ok(mixed <> "\n"))
  let namespace =
    "<?work now?><root xmlns:p=\"urn:p\" p:id=\"7\" plain=\"ok\"><!-- note --><p:item> x &amp; y </p:item></root>"
  let assert Ok(formatted) = xml.format(namespace)
  string.contains(formatted, "xmlns:p=\"urn:p\"") |> should.be_true
  string.contains(formatted, "<p:item> x &amp; y </p:item>") |> should.be_true
  xml.format(formatted) |> should.equal(Ok(formatted))
  xml.format("<x xml:space=\"preserve\">  <y/>  </x>")
  |> should.equal(Ok("<x xml:space=\"preserve\">  <y></y>  </x>\n"))
}

pub fn xml_validation_and_codec_test() {
  list.each(
    [
      "",
      "<a/><b/>",
      "<a>",
      "<a>&missing;</a>",
      "<!DOCTYPE a SYSTEM \"file:///etc/passwd\"><a/>",
      "<!DOCTYPE a [<!ENTITY x \"boom\">]><a>&x;</a>",
    ],
    fn(s) { xml.valid(s) |> should.be_false },
  )
  let doc =
    xml.Document([
      xml.Element("root", [#("x", "a\n\"&")], [
        xml.Content("<>&"),
        xml.Comment("note"),
        xml.Instruction("work", "now"),
      ]),
    ])
  let assert Ok(encoded) = xml.encode(doc)
  xml.decode(encoded) |> should.equal(Ok(doc))
  xml.encode(xml.Document([xml.Element("bad name", [], [])])) |> should.be_error
  xml.encode(
    xml.Document([xml.Element("a", [], [xml.Comment("bad--comment")])]),
  )
  |> should.be_error
}

pub fn identifier_names_test() {
  list.each(
    [
      "id",
      "IDs",
      "organization_id",
      "instance-id",
      "request.id",
      "instanceId",
      "resourceUUID",
    ],
    fn(name) { anonymize.identifier_name(name) |> should.be_true },
  )
  list.each(["valid", "grid", "openid", "identity", "name"], fn(name) {
    anonymize.identifier_name(name) |> should.be_false
  })
}

pub fn anonymization_consistency_and_shape_test() {
  let uuid = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
  let original =
    gleam_data.object([
      #("id", Text(uuid)),
      #("owner", gleam_data.object([#("id", Text(uuid))])),
      #("by_id", gleam_data.object([#(uuid, Text("present"))])),
      #("ids", Array([Text("alpha-1"), Text("alpha-1")])),
      #("numeric_ids", Array([Number("-42"), Number("-42")])),
      #("float_id", Number("56.0")),
      #("fractional_id", Number("1.5")),
      #("boolean_id", Bool(True)),
      #("empty_id", Text("")),
      #("name", Text("example")),
      #("checksum", Text("ABCDEF0123456789")),
    ])
  let assert Ok(Object(output)) = anonymize.identifiers(original)
  let assert Ok(Text(anonymous_uuid)) = dict.get(output, "id")
  string.length(anonymous_uuid) |> should.equal(36)
  string.uppercase(anonymous_uuid) |> should.equal(anonymous_uuid)
  string.slice(anonymous_uuid, 14, 1) |> should.equal("4")
  let assert Ok(Object(owner)) = dict.get(output, "owner")
  dict.get(owner, "id") |> should.equal(Ok(Text(anonymous_uuid)))
  let assert Ok(Object(by_id)) = dict.get(output, "by_id")
  dict.get(by_id, anonymous_uuid) |> should.equal(Ok(Text("present")))
  let assert Ok(Array([Text(a), Text(b)])) = dict.get(output, "ids")
  a |> should.equal(b)
  string.length(a) |> should.equal(7)
  string.slice(a, 5, 1) |> should.equal("-")
  let assert Ok(Array([Number(a), Number(b)])) = dict.get(output, "numeric_ids")
  a |> should.equal(b)
  string.length(a) |> should.equal(3)
  string.starts_with(a, "-") |> should.be_true
  dict.get(output, "fractional_id") |> should.equal(Ok(Number("1.5")))
  dict.get(output, "boolean_id") |> should.equal(Ok(Bool(True)))
  dict.get(output, "empty_id") |> should.equal(Ok(Text("")))
  dict.get(output, "name") |> should.equal(Ok(Text("example")))
  let assert Object(input) = original
  dict.get(input, "id") |> should.equal(Ok(Text(uuid)))
}

pub fn pretty_tree_and_table_test() {
  pretty.tree(
    gleam_data.object([
      #("alerts", Array([])),
      #("metadata", gleam_data.object([])),
    ]),
  )
  |> should.equal(Ok("├── Alerts: []\n└── Metadata: {}\n"))
  let nested =
    gleam_data.object([
      #("owner", gleam_data.object([#("name", Text("Alex"))])),
      #("items", Array([Text("one"), Text("two")])),
    ])
  let assert Ok(tree) = pretty.tree(nested)
  string.contains(
    tree,
    "├── Items\n│   ├── Item 1: one\n│   └── Item 2: two\n└── Owner\n    └── Name: Alex\n",
  )
  |> should.be_true
  let rows = [
    gleam_data.object([#("name", Text("one")), #("id", Number("1"))]),
    gleam_data.object([#("name", Text("two\nlines"))]),
  ]
  let assert Ok(table) = pretty.table(rows)
  string.contains(table, "Id | Name") |> should.be_true
  string.contains(table, "two\\nlines") |> should.be_true
  pretty.render(Array(rows)) |> should.equal(Ok(table))
  pretty.table([nested]) |> should.be_error
  pretty.render(Array([nested])) |> should.be_ok
  pretty.render(Bool(True)) |> should.equal(Ok("true\n"))
  pretty.table([]) |> should.equal(Ok("(empty)\n"))
}

pub fn barcode_ean_roundtrip_and_vectors_test() {
  list.each(
    [
      #(barcode.Ean8, "1234567", "12345670", 67),
      #(barcode.Ean13, "123456789012", "1234567890128", 95),
      #(barcode.UpcA, "12345678901", "123456789012", 95),
    ],
    fn(example) {
      let #(format, input, expected, width) = example
      let assert Ok(symbol) = barcode.encode(input, format)
      let assert [row] = barcode.modules(symbol)
      list.length(row) |> should.equal(width)
      barcode.decode_modules(row, format) |> should.equal(Ok(expected))
      barcode.decode_modules(
        [False, False, ..list.append(row, [False])],
        format,
      )
      |> should.equal(Ok(expected))
      barcode.encode(expected, format) |> should.equal(Ok(symbol))
      let assert Ok(svg) = barcode.svg(symbol, 240, 80)
      xml.valid(svg) |> should.be_true
      barcode.svg(symbol, 1, 80) |> should.be_error
    },
  )
  let assert Ok(symbol) = barcode.encode("00000000", barcode.Ean8)
  let assert [row] = barcode.modules(symbol)
  let pattern =
    row
    |> list.map(fn(b) {
      case b {
        True -> "1"
        False -> "0"
      }
    })
    |> string.concat
  pattern
  |> should.equal(
    "1010001101000110100011010001101010101110010111001011100101110010101",
  )
  list.each(["12345671", "123", "123456x", ""], fn(s) {
    barcode.encode(s, barcode.Ean8) |> should.be_error
  })
  barcode.decode_modules([], barcode.Ean13) |> should.be_error
  barcode.decode_modules(list.repeat(True, 95), barcode.Ean13)
  |> should.be_error
}

pub fn barcode_other_encoders_test() {
  list.each(
    [
      #(barcode.Code39, "HELLO-39"),
      #(barcode.Itf, "123456"),
      #(barcode.QrCode, "hello 2d"),
      #(barcode.Code128, "HELLO-1D"),
      #(barcode.Code93, "HELLO93"),
      #(barcode.Codabar, "A1234B"),
    ],
    fn(example) {
      let assert Ok(symbol) = barcode.encode(example.1, example.0)
      let rows = barcode.modules(symbol)
      list.is_empty(rows) |> should.be_false
      let assert Ok(svg) = barcode.svg(symbol, 400, 160)
      xml.valid(svg) |> should.be_true
    },
  )
  let assert Ok(symbol) = barcode.encode("HELLO", barcode.QrCode)
  barcode.modules(symbol) |> list.length |> should.equal(21)
  let assert Ok(symbol) = barcode.encode("0", barcode.Code39)
  let assert [row] = barcode.modules(symbol)
  list.length(row) |> should.equal(47)
  let assert Ok(symbol) = barcode.encode("00", barcode.Itf)
  let assert [row] = barcode.modules(symbol)
  list.length(row) |> should.equal(27)
  list.each(
    [
      #(barcode.Code39, "😀"),
      #(barcode.Code93, "é"),
      #(barcode.Code39, ""),
      #(barcode.Itf, "123"),
      #(barcode.Itf, ""),
      #(barcode.QrCode, ""),
    ],
    fn(example) { barcode.encode(example.1, example.0) |> should.be_error },
  )
  barcode.dimension(barcode.QrCode) |> should.equal(2)
  barcode.dimension(barcode.Code39) |> should.equal(1)
}
