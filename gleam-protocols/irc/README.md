# gleam_irc

IRC codecs, client transport, a concurrent authenticated loopback daemon and a
single-session relay for Gleam's Erlang target. Version 0.1.0. This is a partial
port of the MIT-licensed Go IRC module, not full upstream parity.

## Run the daemon

Create `irc.toml`:

```toml
name = "irc.local"
port = 6667
password_env = "IRC_PASSWORD"

# Optional SASL PLAIN accounts and IRC operators.
# Values name environment variables, not passwords or password hashes.
[accounts]
alice = "IRC_ALICE_PASSWORD"

[operators]
admin = "IRC_ADMIN_PASSWORD"
```

Set the named secrets in your environment, then run:

```sh
IRC_CONFIG=irc.toml gleam run -m gleam_irc/ircd
```

The listener always binds `127.0.0.1`. Port 0 selects an ephemeral port, printed
at startup. Authenticate using PASS before NICK/USER, or negotiate SASL PLAIN
using CAP. A valid account replaces the shared PASS requirement. Operator
credentials are separate and never grant registration on their own.

Secrets are converted to salted PBKDF2-SHA256 credentials with 210000 iterations.
Comparisons use constant-time digest comparison. Config errors never print
secret values. Empty secrets, unknown config keys and incorrectly typed values
are rejected. Config files are limited to 64 KiB. This schema does not accept
upstream Go TOML files or bcrypt hashes.

**The listener is plaintext and local-only.** Its SASL support treats loopback as
a trusted local transport. Do not forward its port onto an untrusted network.
There is no inbound TLS listener. Use `server.attach_secure` only for encrypted
or explicitly trusted local transports when embedding the state machine.

## Server features

- PASS, NICK/USER registration and CAP negotiation. NICK and QUIT notifications
  reach shared peers once, even across multiple channels. Socket loss also sends
  QUIT and removes memberships. KILL closes the target socket.
- JOIN, comma-separated JOIN targets and keys, JOIN 0, PART, channel/private
  PRIVMSG and NOTICE. Both `#` and `&` channels use RFC1459 case folding.
- TOPIC, NAMES, LIST, KICK and INVITE with channel privilege checks.
- Channel modes `n`, `t`, `i`, `m`, `s`, `k`, `l`, `o`, `v`, and `b`. Ban masks
  support `*` and `?`. Only members can query channel modes and bans. Keys are
  revealed only to members. Unsupported modes return an error.
- WHOIS, exact-nick/channel WHO, bounded WHOWAS, AWAY, USERHOST, ISON and MONITOR
  with online/offline notifications. OPER, KILL and operator-only WALLOPS are
  backed by separately configured credentials. INFO, VERSION, TIME, LUSERS and
  operator-only STATS u return actual local state. MOTD and ADMIN explicitly
  report that no content is configured.
- Recipient-specific `message-tags`, `echo-message`, `multi-prefix`,
  `away-notify`, `server-time` and `batch`. `sasl` is offered only on trusted
  transports with configured accounts. TAGMSG reaches only message-tags clients.
  Clients cannot inject source prefixes or server-owned tags.
- Channel CHATHISTORY LATEST, BEFORE, AFTER, AROUND and BETWEEN with msgid or
  RFC3339 timestamp references and BATCH responses. LATEST also accepts `*`.
  Replays retain original timestamps. Only current members can query messages
  sent since their latest JOIN. Pre-JOIN and unknown message IDs are rejected
  alike. Timestamp bounds may predate JOIN, but never include hidden entries.
  Private messages are not stored. The incomplete
  `draft/chathistory` capability is deliberately not advertised.

Limits: 256 clients, 100 joined channels per user, 100 bans per channel,
100 MONITOR entries per user, 64-byte keys, 128-byte ban masks, 2000 history
messages total and 100 per wire query. Channel names are at most 50 bytes.
The listener accepts at most 40 commands per 2-second window per connection,
allows 30 seconds for registration and closes connections after 120 seconds
without a command. Clients must send PING to keep an idle connection open.
Authentication work stops after 3 failed attempts per connection. Socket input
is bounded to 4608 bytes, then checked against the IRC codec's 510-byte message,
4094-byte tag and 15-parameter limits. Forwarded client tags have a 4000-byte
budget, reserving room for server-owned tags. Writes time out after 100 ms. Outgoing
trailing text is shortened if its source prefix would exceed IRC line limits.

## Client and relay CLIs

The raw-line client reads IRC commands from stdin, displays sanitised server
lines and answers PING. TLS verification is on by default:

```sh
IRC_HOST=127.0.0.1 IRC_PORT=6667 IRC_NICK=alice IRC_TLS=false \
  gleam run -m gleam_irc/ircx
```

Set `IRC_PASSWORD` for PASS authentication. Use `IRC_TLS=false` only for an
explicitly trusted plaintext destination. This client does not negotiate SASL.

The single-session relay authenticates its local client with `IRC_PASSWORD`
before opening a verified TLS upstream connection:

```sh
IRC_LISTEN_PORT=16667 IRC_UPSTREAM_HOST=irc.example.net IRC_UPSTREAM_PORT=6697 \
  gleam run -m gleam_irc/ircb
```

It binds loopback, accepts one active local session at a time and relays in both
directions until either side closes. Local PASS is never forwarded. CAP reports
an empty supported set. Source prefixes and tags are stripped from downstream
commands. PING is answered independently on both connections. Each side is
limited to 40 lines per 2 seconds and a 120-second idle timeout. Upstream
PASS/SASL, reconnect, attach/detach, persistent history and multi-network
sessions are not implemented. This is an authenticated relay, not an always-on
bouncer. The CLI uses environment configuration, not the daemon's TOML schema.

## Embedding

```gleam
import gleam_irc
import gleam_irc/auth
import gleam_irc/daemon
import gleam_irc/server

let assert Ok(message) = gleam_irc.parse(":nick!user@host PRIVMSG #chat :hello")
let assert Ok(wire) = gleam_irc.format(message)
let assert Ok(password) = auth.credential("use a strong secret")
let assert Ok(#(listener, port)) = daemon.start(server.private("irc.local", password), 0)
// Close with daemon.stop(listener).
```

`server.new` and the legacy single-socket `server.serve` remain explicitly
unauthenticated embedding APIs. `daemon.start` rejects public state. Callers
using the pure state machine must route Delivery values and call
`server.disconnect` on socket loss. `server.detach` removes state without
notifications. Daemon start/stop owns all its sockets. Low-level transport
callers own their sockets and must close them.

## Remaining source parity

| Source area | Implemented and explicit gaps |
| --- | --- |
| IRC message/mode/history codecs | Ordered tag pairs retain duplicate keys, with validated format/parse roundtrips. In-memory history includes tied timestamps and selection queries. Codec timestamps are caller-supplied integers. Unknown message IDs return errors. No numeric/command constant catalogue, persistent history or unset-only mode class |
| Client transport | TCP and verified TLS, registration, send/receive and PING response. No automatic CAP/SASL negotiation, reconnect/backoff, event handlers, rate limiting, reconnect state or client certificates |
| Client SASL | PLAIN, EXTERNAL and SCRAM-SHA-256/SHA-512 payload state machines, 400-character chunks and server-signature checks. PLAIN requires an explicit TLS assertion. SCRAM permits 4096..1000000 iterations. Caller drives negotiation and base64 challenge decoding. No SASLprep |
| Server | Commands above. No user modes, wildcard WHO/WHOIS, WHOX, configured MOTD/admin content, full ISUPPORT catalogue, SETNAME, extended-monitor, other IRCv3 capabilities, labelled responses, history TARGETS, private-message history or server federation. WHOWAS retains 100 nick/user/realname records. Historical AROUND excludes the reference message. Operator privileges do not bypass channel privileges |
| Credentials/config | Salted PBKDF2 rather than Go's bcrypt. Secrets come from environment variables, credentials are not serialisable. No upstream config compatibility, reload, TLS listener or per-client host addresses |
| Bouncer | Continuous authenticated single-session relay and existing one-event relay APIs. No persistent upstream session or SQLite store |
| DCC | Integer IPv4 SEND offers, RESUME/ACCEPT text and bounded raw transfers with resume and verified acknowledgements. Passive tokens parse, but no reverse negotiation. No automatic dial, dotted addresses, unknown-size/filesystem integration, progress actors or transfer manager. At most 16 MiB per transfer, 16 KiB blocks and 5-second I/O deadlines. Fractional-byte transfers and socket writes are rejected |
| XDCC | Iroffer-style notices including fractional K/M/G sizes, and SEND request text. No serving bot, slot manager, pack CRUD or DCC orchestration |

DCC is plaintext and unauthenticated. Dial offered addresses only after approval.
The daemon is a bounded local service, not a hardened public IRC network server.
State and history are lost on restart. It has no supervision tree or automatic
listener restart. Slow peers and password hashing can delay shared dispatch.

## Verification

```sh
gleam format --check src test
gleam check
gleam test
python3 test/cli_loopback.py
```

The Python CLI test uses Linux process-group cleanup and child subreaping.
The Gleam tests do not depend on that Python helper.

The CLI subprocess check uses Linux child subreaping to verify that neither the
Gleam wrapper nor its Erlang child survives cleanup.

Tests cover real concurrent loopback registration, PASS and SASL failures,
channel permissions, keyed/invite-only joins, private messages, nick/QUIT
fanout, input/rate rejection, history batches, continuous relay authentication
and prefix/tag stripping, real daemon/client CLIs, mode state, capability
isolation, operator/MONITOR state, history references and fractional-byte DCC
rejection. Existing tests cover IRC codecs, SASL verifier rejection and resumed
multi-block DCC. Successful SCRAM server verification, real TLS handshakes,
external IRC clients and sustained load are not covered.
