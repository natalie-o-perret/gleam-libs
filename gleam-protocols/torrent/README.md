# gleam_torrent

BitTorrent primitives and metadata CLI for Erlang, ported from the upstream
`torrent` module. The actual Go CLI has only `info`. Neither upstream nor this
port contains a full torrent download scheduler, seeder, magnet resolver or DHT.

## Parity

| Go source | Gleam module | Status and differences |
| --- | --- | --- |
| `bencode` | `gleam_torrent/bencode` | Byte-preserving integers/strings/lists/dictionaries and canonical encoder. Decoder rejects unsorted/duplicate keys, noncanonical numbers, overflow and trailing bytes instead of accepting them |
| `bitfield` | `gleam_torrent/bitfield` | Create, test, set/clear and count bits. Also validates length and zero padding against piece count. Out-of-range writes return errors |
| `metainfo` | `gleam_torrent/metainfo` | Single/multi-file metadata, SHA-1 info hash, piece hashes, original announce URL and tracker tiers, ordered deduplicated trackers, comments, creator and creation date. Rejects unsafe path components, invalid lengths and mismatched piece counts. Strict canonical decoding ensures hashing the re-encoded info dictionary retains the original bytes |
| `peer` | `gleam_torrent/peer`, `client` | Handshake codec and real TCP handshake, keepalive, all nine BEP 3 messages, request/have/piece typed payloads, bounded frame reads, exact hash/id checks. Rejects unknown ids and bad payload sizes rather than returning raw opaque ids. No extension protocol |
| `piece` | `gleam_torrent/piece` | Sequential block requests, aligned out-of-order block storage, completion and SHA-1 verification. Duplicate blocks do not inflate completion. Conflicting duplicates and malformed blocks are rejected. Data is returned only after verification. Unlike upstream, arbitrary overlapping or partial-block writes are not accepted |
| `tracker` | `gleam_torrent/tracker` | HTTP(S) announce with binary percent-encoded identifiers, existing non-protocol query fields, events, compact/noncompact peers and response fields. Validated TLS, bounded HTTP response and finite timeouts. Redirects, automatic retries and non-200 responses are rejected. No UDP tracker or ipv6 compact extension, also absent upstream |
| `cmd/gotorrent` | `gleam_torrent` | Actual `info <file>` CLI, nonzero exit for bad usage/read/decode. Metadata output matches Go's headers, optional fields, single/multi-file distinction and tracker indentation. Usage/error wording differs |

The client module is a peer connection primitive, not a whole-file downloader.
File paths from metadata are checked but no torrent contents are written to disk.
Creation date is exposed in the metadata API, as in upstream, but not printed.

## CLI

```sh
gleam run -- info example.torrent
```

## Limits and ownership

- Metadata and bencode input: 16 MiB and 128 nesting levels. Integers are int64.
- Piece state: 16 MiB maximum, 16 KiB blocks, full aligned blocks except the tail.
- Peer frames: 1 MiB, piece/request/cancel blocks up to 16 KiB.
- Binary encoders reject partial-byte bit arrays rather than emitting malformed frames.
- Peer sockets: 5-second connect, send and read timeouts. Call `client.close` on
  every connection after success or failure. Do not send secrets on plaintext
  BitTorrent connections.
- Tracker responses: 1 MiB body and 16 KiB headers, 30-second request and 5-second
  connection timeout. OTP 29 provides the HTTP response allocation limits.
- Trackers are caller-selected URLs. There is no destination allowlist or SSRF
  filter, so do not fetch untrusted tracker URLs from a privileged network.

## Verification

Run `gleam format --check src test`, `gleam check` and `gleam test`.
Tests cover binary bencode roundtrips and malformed inputs, handshake/frame
validation, bitfield padding, duplicate-block safety, metadata and CLI rendering,
tracker binary query encoding, plus real peer and HTTP tracker loopbacks.
They also reject non-dictionary responses, oversized Content-Length and chunked
bodies, server-requested retries and an untrusted TLS certificate generated in memory.
The CLI was also run as a subprocess on a three-byte single-file fixture and an
invalid command. Its metadata output matched the Go CLI for the same fixture,
and it rejected the bad command with exit status 1. Successful trusted HTTPS
connections, third-party peers/trackers,
fuzzing and large sustained transfers are not yet exercised. This is not
a production-tested torrent stack.
