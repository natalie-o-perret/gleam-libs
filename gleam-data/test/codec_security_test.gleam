import gleam/list
import gleam/string
import gleam_data.{Array, Number, Text}
import gleam_data/json
import gleam_data/xml.{Comment, Content, Document, Element, Instruction}
import gleeunit/should

pub fn xml_comment_injection_test() {
  list.each(["--><evil/><!--", "bad--comment", "trailing-"], fn(text) {
    xml.encode(Document([Element("root", [], [Comment(text)])]))
    |> should.be_error
  })
}

pub fn xml_attribute_injection_test() {
  list.each(
    [
      "id=\"safe\" onload",
      "id x",
      "a:b:c",
      ":id",
      "id:",
      "1id",
      "p:1id",
      "p:\u{301}",
      "",
    ],
    fn(name) {
      xml.encode(Document([Element("root", [#(name, "payload")], [])]))
      |> should.be_error
    },
  )
  list.each(["root><evil/", "a:b:c", ":root", "root:", "1root", ""], fn(name) {
    xml.encode(Document([Element(name, [], [])])) |> should.be_error
  })
  xml.encode(Document([Element("root", [#("id", "a"), #("id", "b")], [])]))
  |> should.be_error
}

pub fn xml_processing_instruction_injection_test() {
  list.each(
    [
      Instruction("work?><evil/><?work", "now"),
      Instruction("work", "now?><evil/><?work rest"),
      Instruction("bad name", "value"),
      Instruction("1name", "value"),
      Instruction("", "value"),
    ],
    fn(node) {
      xml.encode(Document([Element("root", [], [node])])) |> should.be_error
    },
  )
  list.each(["xml", "XML", "xMl"], fn(target) {
    xml.encode(
      Document([Instruction(target, "version=\"1.0\""), Element("root", [], [])]),
    )
    |> should.be_error
  })
}

pub fn xml_character_validation_test() {
  list.each(
    [
      "\u{0}",
      "\u{1}",
      "\u{8}",
      "\u{b}",
      "\u{c}",
      "\u{e}",
      "\u{1f}",
      "\u{fffe}",
      "\u{ffff}",
    ],
    fn(text) {
      list.each(
        [Content(text), Comment(text), Instruction("work", text)],
        fn(node) {
          xml.encode(Document([Element("root", [], [node])])) |> should.be_error
        },
      )
      xml.encode(Document([Element("root", [#("value", text)], [])]))
      |> should.be_error
    },
  )
}

pub fn xml_namespaces_and_mixed_content_test() {
  let document =
    Document([
      Instruction("work", "now"),
      Element(
        "root",
        [#("xmlns:p", "urn:example"), #("id", "safe\" onload=\"literal")],
        [
          Content("Hello <evil/> & "),
          Element("p:éclair", [#("p:id", "7")], [Content("😀 world")]),
          Comment("ordinary <comment> & text"),
        ],
      ),
    ])
  let assert Ok(encoded) = xml.encode(document)
  xml.decode(encoded) |> should.equal(Ok(document))
  string.contains(encoded, "id=\"safe&quot; onload=&quot;literal\"")
  |> should.be_true
  string.contains(encoded, "Hello &lt;evil/&gt; &amp; ") |> should.be_true
  xml.format(encoded) |> should.be_ok
  xml.encode(
    Document([
      Element("root", [], [
        Comment(""),
        Instruction("work", ""),
        Content("\t\n\r"),
      ]),
    ]),
  )
  |> should.be_ok
  xml.encode(Document([Element("名", [#("a·b", "value")], [])])) |> should.be_ok
  xml.encode(
    Document([
      Instruction("xml-stylesheet", "type=\"text/xsl\""),
      Element("root", [], []),
    ]),
  )
  |> should.be_ok
  xml.decode("<?xml version=\"1.0\"?><root/>") |> should.be_ok
  xml.decode("<?xmlReport now?><root/>") |> should.be_ok
  xml.decode("\u{feff}<?xml-stylesheet type=\"text/xsl\"?><root/>")
  |> should.be_ok
}

pub fn json_original_number_tokens_test() {
  list.each(
    [
      "-0",
      "-0.00",
      "-0e-000",
      "1e3",
      "1E+003",
      "1e-0",
      "0e+000",
      "900719925474099312345678901234567890",
      "-1234567890.00000000000000000001E+99999",
      "1e999999",
    ],
    fn(token) {
      json.decode(token) |> should.equal(Ok(Number(token)))
      json.valid_number(token) |> should.be_true
      json.encode(Number(token)) |> should.equal(Ok(token))
      json.format(token) |> should.equal(Ok(token <> "\n"))
    },
  )
}

pub fn json_independent_number_grammar_test() {
  list.each(
    ["0", "-0", "0.0", "1e3", "1E+003", "-0e-0002", "-100.000e+000"],
    fn(token) { json.valid_number(token) |> should.be_true },
  )
  list.each(
    [
      "",
      "-",
      "+1",
      "01",
      "-01",
      ".1",
      "1.",
      "1e",
      "1e+",
      "1e-",
      "--1",
      "1..0",
      "1e+-2",
      "1E2.0",
      "NaN",
      "Infinity",
      "0x10",
      " 1",
      "1 ",
      "1\n",
      "1\r\n",
      "١",
      "1\u{0}",
    ],
    fn(token) {
      json.valid_number(token) |> should.be_false
      json.encode(Number(token)) |> should.be_error
    },
  )
  list.each(
    ["[01]", "[-01]", "[1.]", "[1e+]", "[1-2]", "1true", "{\"a\":1e}", "[.1]"],
    fn(input) { json.decode(input) |> should.be_error },
  )
}

pub fn json_nested_string_and_duplicate_keys_test() {
  let source =
    "{\"s\":\"digits 1e3 -0 \\\"quoted 42\\\" \\\\ 123\",\"nested\":[-0,{\"x\":1e+003,\"x\":-0.00E-0002},[1E0,0e+000]],\"1e3\":1E+00}"
  let expected =
    gleam_data.object([
      #("s", Text("digits 1e3 -0 \"quoted 42\" \\ 123")),
      #(
        "nested",
        Array([
          Number("-0"),
          gleam_data.object([#("x", Number("-0.00E-0002"))]),
          Array([Number("1E0"), Number("0e+000")]),
        ]),
      ),
      #("1e3", Number("1E+00")),
    ])
  json.decode(source) |> should.equal(Ok(expected))
  let assert Ok(encoded) = json.encode(expected)
  json.decode(encoded) |> should.equal(Ok(expected))
  json.decode("{\"a\":[1e1,{\"n\":2e2}],\"a\":-0,\"z\":3e3}")
  |> should.equal(
    Ok(gleam_data.object([#("a", Number("-0")), #("z", Number("3e3"))])),
  )
  list.each(
    ["1e3", "\"-0\"", "\\", "\\\"1E+003\\\"", "1\n2\t3", "数字42😀", "\\u0031e3"],
    fn(text) {
      let source = "[" <> json.quote(text) <> ",-0,1E+003]"
      json.decode(source)
      |> should.equal(Ok(Array([Text(text), Number("-0"), Number("1E+003")])))
    },
  )
  json.decode("[\"\\u0031e3\",-0]")
  |> should.equal(Ok(Array([Text("1e3"), Number("-0")])))
}

pub fn json_invalid_input_call_isolation_test() {
  list.each(
    [
      "[1e3,]",
      "{\"a\":-0",
      "\"unterminated 42",
      "[1,\"bad\\\"",
      "[1,\"bad\\q\"]",
      "1e+",
      "1e3 2e4",
    ],
    fn(input) {
      json.decode(input) |> should.be_error
      json.decode("[2E+00,-0,\"1e3\"]")
      |> should.equal(Ok(Array([Number("2E+00"), Number("-0"), Text("1e3")])))
    },
  )
}

pub fn json_budget_boundaries_test() {
  let deep = string.repeat("[", 127) <> "-0" <> string.repeat("]", 127)
  json.decode(deep) |> should.be_ok
  let too_deep = string.repeat("[", 128) <> "-0" <> string.repeat("]", 128)
  json.decode(too_deep) |> should.be_error
  let wide = "[" <> string.join(list.repeat("-0", 99_999), ",") <> "]"
  json.decode(wide) |> should.be_ok
  let too_wide = "[" <> string.join(list.repeat("-0", 100_000), ",") <> "]"
  json.decode(too_wide) |> should.be_error
  json.decode("1E+007") |> should.equal(Ok(Number("1E+007")))
}
