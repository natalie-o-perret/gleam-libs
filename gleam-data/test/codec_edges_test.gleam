import gleam/int
import gleam/list
import gleam/string
import gleam_data.{Array, Number}
import gleam_data/json
import gleam_data/toml
import gleam_data/xml
import gleam_data/yaml
import gleeunit/should

pub fn compact_lexical_tokens_test() {
  json.compact(" { \"z\" : \"a \\\" b \\\\ c\", \"a\" : 1.00e-2 } ")
  |> should.equal(Ok("{\"z\":\"a \\\" b \\\\ c\",\"a\":1.00e-2}"))
  json.compact("{broken") |> should.be_error
  json.compact("{\r\n  \"a\": 1\r\n}\r\n") |> should.equal(Ok("{\"a\":1}"))
  json.valid("{}\u{a0}") |> should.be_false
  json.valid_number(" 1 ") |> should.be_false
  json.format("{\"a\":1,\"a\":2}") |> should.equal(Ok("{\n  \"a\": 2\n}\n"))
}

pub fn decoded_conversion_limits_test() {
  let deep_json = string.repeat("[", 130) <> "0" <> string.repeat("]", 130)
  json.decode(deep_json) |> should.be_error
  let wide_json = "[" <> string.join(list.repeat("0", 100_001), ",") <> "]"
  json.decode(wide_json) |> should.be_error
  let anchors =
    list.repeat(0, 17)
    |> list.index_map(fn(_, index) {
      let i = index + 1
      let n = int.to_string(i)
      let previous = int.to_string(i - 1)
      "a"
      <> n
      <> ": &a"
      <> n
      <> " [*a"
      <> previous
      <> ", *a"
      <> previous
      <> "]\n"
    })
    |> string.concat
  yaml.decode("a0: &a0 [x, x]\n" <> anchors) |> should.be_error
}

pub fn yaml_duplicate_and_special_values_test() {
  yaml.decode("a: 1\na: 2\n") |> should.be_error
  yaml.decode("a: 1\n\"a\": 2\n") |> should.be_error
  list.each(
    [
      "a: &a []\nb: *a\n",
      "a: &a {}\nb: *a\n",
      "a: &a\n  child: value\nb: *a\n",
      "&a [one, two]",
    ],
    fn(input) { yaml.decode(input) |> should.be_error },
  )
  yaml.decode("a: [one, two]\nb: &b value\nc: *b\n") |> should.be_ok
  let value = Array([Number("inf"), Number("-inf"), Number("nan")])
  let assert Ok(encoded) = yaml.encode(value)
  yaml.decode(encoded) |> should.equal(Ok(value))
  yaml.decode("[true, false, null, 42, 1.5]") |> should.be_ok
  yaml.decode("!<tag:yaml.org,2002:erlang/atom> never_create_this_atom")
  |> should.be_error
}

pub fn toml_special_values_test() {
  let assert Ok(value) =
    toml.decode("positive = inf\nnegative = -inf\nnot_a_number = nan\n")
  let assert Ok(encoded) = toml.encode(value)
  toml.decode(encoded) |> should.equal(Ok(value))
}

pub fn toml_fractional_dates_and_offsets_test() {
  let source =
    "time = 07:32:00.123456789\npositive = 1979-05-27T07:32:00+05:30\nnegative = 1979-05-27T07:32:00-03:30\nshort = 07:32:00.1\n"
  let assert Ok(value) = toml.decode(source)
  let assert Ok(encoded) = toml.encode(value)
  string.contains(encoded, "07:32:00.123456789") |> should.be_true
  string.contains(encoded, "07:32:00.100000000") |> should.be_true
  string.contains(encoded, "+05:30") |> should.be_true
  string.contains(encoded, "-03:30") |> should.be_true
  toml.decode(encoded) |> should.equal(Ok(value))
  list.each(
    ["a = 1979-99-27", "a = 07:99:00", "a = 1979-05-27T07:32:00+99:00"],
    fn(input) { toml.valid(input) |> should.be_false },
  )
}

pub fn xml_nul_and_entity_boundary_test() {
  xml.decode("<a>\u{0}</a>") |> should.be_error
  xml.decode("<a><![CDATA[<b>&value]]></a>") |> should.be_ok
  xml.decode("<a><!-- <!DOCTYPE example> --><![CDATA[<!DOCTYPE text>]]></a>")
  |> should.be_ok
  xml.format("<a><![CDATA[<b>&value]]></a>")
  |> should.equal(Ok("<a>&lt;b&gt;&amp;value</a>\n"))
}
