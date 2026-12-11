# gleam_data

Structured data tools for Gleam's Erlang target, ported from
[`go-libs/data`](https://github.com/natalie-o-perret/go-libs/tree/main/data).
Tested with Gleam 1.19 and Erlang/OTP 29. Uses OTP's `json`, `crypto` and
`xmerl` modules. No Go runtime, subprocesses or native extensions are needed.

This is a useful subset, not complete Go API or output compatibility.
Unsupported cases return errors where an API exists. Missing capabilities do
not have placeholder APIs.

## Shared values

```gleam
import gleam_data.{Array, Number, Text}
import gleam_data/anonymize
import gleam_data/json
import gleam_data/pretty

pub fn example() {
  let value = gleam_data.object([
    #("requestId", Text("request-123")),
    #("items", Array([Number("9007199254740993")])),
  ])
  let assert Ok(anonymous) = anonymize.identifiers(value)
  let assert Ok(encoded) = json.pretty(anonymous)
  let assert Ok(decoded) = json.decode(encoded)
  pretty.tree(decoded)
}
```

`Value` contains `Null`, `Bool`, `Number`, `Text`, `DateTime`, `Array` and
`Object`. Objects use `Dict(String, Value)`. `Number` stores a token rather than
a machine float, preserving JSON precision and spelling. Encoders validate
number tokens. `DateTime` stores a TOML date, time or datetime literal.
JSON and YAML encode it as a string. TOML validates it as a datetime token.

`walk(value, visitor)` visits root first. `transform(value, callback)` visits
children first. Paths use `Key(String)` and `Index(Int)`, with `[]` at the root.
Both sort keys lexically, preserve array order and stop on the first callback
error. Immutable Gleam values cannot contain the recursive Go containers that
required cycle detection upstream. Shared subtrees are visited at each path.

## Codecs and rendering

`gleam_data/json`, `yaml` and `toml` expose `decode`, `encode`, `format` and
`valid`. Their fallible functions return `Result(_, String)`.

- JSON also has `pretty` and `compact`. `format` sorts keys, uses two spaces
  and appends a newline. `compact` removes whitespace without changing key
  order or number spelling. Number tokens are scanned outside quoted strings
  and retained without machine-number conversion, including negative zero and
  exponent spelling. Number validation uses JSON's number grammar. Duplicate
  object keys use the last value. Strings are not HTML-escaped.
- YAML has `decode_all` and `encode_all` for whole multi-document streams.
  Formatting is value-based, with two-space indentation and sorted keys.
  Strings and keys are quoted to avoid implicit type changes. Only string
  mapping keys are supported. Duplicate keys are rejected.
- TOML requires an object root and rejects null. Formatting sorts keys and
  uses inline tables, including arrays of inline tables. Dates, local times,
  datetimes and offsets retain their kind. Fractional seconds are normalised
  to nanoseconds. Comments and original table layout are not retained.
- XML uses its own ordered `Document` and `Node` types rather than a lossy
  mapping to `Value`. `Element`, `Content`, `Comment` and `Instruction`
  preserve mixed text, attributes and lexical namespace prefixes. `format`
  indents element-only content. `encode` validates names, XML 1.0 characters,
  comments and processing instructions before constructing markup, then
  validates the complete document.
  CDATA becomes escaped text and the XML declaration is not retained.
- `pretty.tree` renders nested values with branch connectors. `pretty.table`
  renders flat object rows with sorted union columns and blank missing cells.
  Cell newlines and tabs are escaped. `pretty.render` chooses a table for a
  flat object array, a tree for nested values and JSON for scalar values.

## Identifier anonymisation

`anonymize.identifiers` recognises `id`, `ids`, `uuid`, `identifier` and their
plural forms, separator suffixes such as `organization_id`, and camel-case
suffixes such as `requestId`. UUIDs and hexadecimal strings of at least 16
characters are recognised anywhere, including object keys. Arrays inherit
their nearest field name.

Each call has its own replacement map, using `crypto:strong_rand_bytes` and
unbiased sampling. Repeated identifiers share replacements. UUID replacements
are version 4, hexadecimal case and string character classes are retained,
and punctuation is left alone. Numeric identifiers retain sign, decimal digit
count and integer versus integral-float kind. Fractional numbers, booleans,
empty strings and unrelated text are unchanged. Object key collisions and
random-source failures return errors.

This is not complete privacy redaction. Names, email addresses, tokens and
free text need separate handling. Random replacement is not encryption, and
different inputs can occasionally receive the same replacement.

## Barcodes

```gleam
import gleam_data/barcode

pub fn label() {
  let assert Ok(symbol) = barcode.encode("123456789012", barcode.Ean13)
  barcode.svg(symbol, 240, 80)
}
```

`encode` returns an opaque symbol with real black/white modules, available
through `modules`. `svg` renders those modules and adds quiet zones. It rejects
dimensions smaller than the module grid and margins. QR generation uses
`glqr` with its default medium error correction. Two-dimensional symbols keep
their module aspect ratio even when rendered into a non-square viewport.

EAN-8, EAN-13 and UPC-A accept payload-only digits or a complete code with a
valid check digit. Code 39 and Code 93 support full ASCII, including NUL and
DEL. Code 39 keeps basic messages unchanged and switches the entire message
to extended encoding if any character needs it. Scanners must enable full
ASCII decoding for such messages. Code 93 has distinct shift symbols and
does not need that scanner setting.

Code 128 supports ASCII, sets A/B/C and the same U+00F1 through U+00F4 FNC1
through FNC4 sentinels as the upstream encoder. FNC sentinels are functions,
not literal Latin-1 characters. FNC4 controls the scanner's upper-shift state.
Digit runs use set C, including FNC1 between digit pairs. Selection uses a
small lookahead, not a globally minimal codeword search. Codabar requires
explicit A-D guards. ITF requires an even, non-zero digit count.

`DataMatrix` encodes ECC200 ISO-8859-1 text with ASCII encodation, digit pairs,
upper shift, randomised padding and interleaved Reed-Solomon correction. It
automatically chooses square or rectangular layouts through 144x144, including
the largest layout's unequal block lengths. The maximum ASCII capacity is
1,558 codewords, allowing 3,116 digits or 779 all-upper-shift characters.
Other encodation modes such as C40, Text, X12, EDIFACT and Base256, plus ECI,
GS1, structured append, macro processing and explicit shape selection are not
provided. These omissions affect capacity and metadata, not the validity of
the generated ECC200 symbols. Characters above U+00FF return an error.

`decode_modules` reads pristine EAN/UPC scan lines with one boolean per module,
optionally surrounded by white modules. It validates guards, parity and the
check digit. It is not image detection or a general barcode decoder.

## Feature parity

| Upstream capability | Status | Details |
| --- | --- | --- |
| Shared dynamic values | Implemented | Closed immutable Gleam type, not arbitrary reflected Go values |
| Deterministic pre-order traversal | Implemented | Sorted keys, indexed paths, unchanged callback errors |
| Non-mutating post-order transformation | Implemented | Shared children visited at each occurrence |
| Cycle errors and typed nil containers | Missing | Not representable by the shared Gleam value type |
| Identifier recognition and consistent replacement | Implemented | Field names, UUIDs, hex strings, keys and array values |
| Identifier shape and numeric Go types | Partial | Shared numeric tokens instead of Go integer widths and named types |
| JSON codecs, validation and formatting | Implemented | Exact number tokens, sorted formatting, lexical compacting |
| YAML codecs and multi-document streams | Partial | Core schema, scalar aliases, string keys, duplicate-key rejection |
| YAML collection anchors and recursive aliases | Missing | Explicitly rejected because yamerl 0.10 misconstructs collection anchors |
| YAML comments, mapping order and scalar styles | Missing | Value-based formatting, not a node-preserving formatter |
| TOML codecs, dates and deterministic formatting | Partial | Pure Gleam parser, nanosecond dates/times, inline-table output |
| TOML comments and original table layout | Missing | Value-based canonical output |
| XML codecs and validation | Partial | Ordered node model instead of typed structs, one root, UTF-8 text |
| XML mixed content and namespace prefixes | Implemented | Preserved during formatting, including `xml:space="preserve"` |
| XML DTDs, entity declarations and declaration retention | Missing | DTDs and entity declarations rejected, no external resource loading |
| XML CDATA lexical form | Partial | Character content preserved as escaped text |
| Pretty trees, flat tables and JSON fallback | Implemented | Deterministic output and escaped multiline cells |
| Pretty upstream table sections, byte units and title heuristics | Missing | Simpler explicit tree/table APIs, not byte-identical output |
| EAN-8, EAN-13, UPC-A, ITF and Codabar encoding | Implemented | Boolean modules and SVG output |
| Code 39 and Code 93 encoding | Implemented | Basic alphabets and extended full ASCII, with scanner full-ASCII mode required for extended Code 39 |
| Code 128 encoding | Implemented | ASCII, FNC1-FNC4 sentinels and A/B/C switching, without globally minimal size guarantees |
| QR encoding | Implemented | `glqr`, medium error correction |
| Data Matrix ECC200 encoding | Partial | ISO-8859-1 ASCII encodation, digit pairs, upper shift, automatic square/rectangle layouts, interleaved ECC through 144x144 |
| Data Matrix additional encodation modes and metadata | Missing | No C40/Text/X12/EDIFACT/Base256 capacity optimisation, ECI, GS1, structured append, macro processing or shape override |
| EAN/UPC decoding | Partial | Pristine forward module rows only, no raster detection |
| Other 1D, QR, Aztec and RSS-14 decoding | Missing | No general image decoder |
| Image/PNG output | Missing | SVG and module grids instead |
| Reader/writer streaming codec objects | Missing | Pure functions over complete strings and document lists |
| JavaScript target | Missing | Erlang target only |

## Safety and limits

- JSON and YAML conversion reject values deeper than 128 levels or larger
  than 100,000 value nodes per document. These are conversion limits, not
  pre-parser memory limits. Apply request byte limits before parsing untrusted
  documents. The TOML parser and XML parser have no package-level size cap.
- YAML rejects tabs at the start of a line, including multiline scalar
  continuations. Collection anchors are rejected before construction rather
  than silently producing incorrect values. Custom Erlang object tags are
  not enabled.
- XML disables external entities in the SAX parser, rejects DTD events and
  entity declarations, and rejects NUL bytes before parsing.
  Names remain strings, not dynamically created Erlang atoms. Only predefined
  and numeric character references are supported.
- XML node constructors do not accept markup fragments as names, comments or
  processing instructions. Element and attribute names must be QNames.
  Comments reject `--` and trailing `-`, and processing instructions reject
  reserved `xml` targets and `?>` in data. Duplicate attributes are rejected.
- JSON token state is call-local, with no process dictionary or dynamically
  created atoms. The node budget counts duplicate members before last-key-wins
  resolution, so overwritten values cannot bypass the limit.
- Formatting normalises values rather than preserving every lexical choice.
  JSON alone guarantees exact numeric token spelling.
- Fixed-width tables measure graphemes, not terminal display widths. Wide
  CJK characters and emoji can misalign columns.

## Dependencies and licence

Our original code is MIT, retaining the upstream notice in `LICENSE`.
Adapted barcode code also carries the applicable gozxing MIT and ZXing
Apache-2.0 notices in `NOTICE`, including the full licence text. The Data Matrix
encoding and placement port retains Mariusz Gumienny's MIT notice in the same
file. The 144x144 ECC ordering correction also references
gozxing/ZXing. Source module headers and `NOTICE` record the affected code,
source revisions and modifications. This package is not MIT-only.

Direct runtime dependencies are `gleam_stdlib`, `gleam_json`, `gleam_time`,
`tom` and `glqr` (Apache-2.0), and `yamerl` (BSD-2-Clause). Dependency source
keeps its own notices. None of the barcode additions adds a runtime dependency.

## Development

```sh
gleam format --check src test
gleam check
gleam test
```

The tests adapt upstream traversal order, error propagation, immutability,
identifier shapes, JSON precision, YAML streams, TOML date/time round trips,
XML mixed content and namespace cases. Barcode tests cover standard vectors,
EAN/UPC module round trips, check digits, alphabets, dimensions and SVG XML
validity.

`test/fixtures/barcodes.json` retains 53 actual module grids and expected
decoded bytes across all 10 encoding formats. The normal Gleam suite regenerates
the grids in memory and compares them byte-for-byte against that fixture.
It needs neither Go nor an external barcode scanner.

For an optional independent check with the original Go port's pinned decoder
dependency, run from this package directory:

```sh
go -C test/interop run . ../fixtures/barcodes.json
go -C test/interop test ./...
```

Observed result: `53 vectors decoded and matched across 10 formats`. The
verifier also checks the expected Code 128 FNC/set-C codewords and corrects a
deliberately flipped data module in every Data Matrix fixture. Fixtures cover
full ASCII, all automatically selected Data Matrix layouts, mixed Latin-1,
maximum numeric/Latin-1 capacity, and varied data in the largest symbol.
Extended Code 39 explicitly uses the Go reader's full-ASCII option, which the
original top-level Go `Decode` wrapper does not enable by default.

After deliberately changing barcode output, regenerate the retained vectors
and rerun both the independent verifier and the Gleam checks:

```sh
gleam run -m barcode_fixture_writer
```

The Go helper is optional development evidence only. It is not called by the
library, its normal tests or its runtime codecs. No image input API was added,
so no byte-alignment assumptions are made about caller-supplied `BitArray`s.
