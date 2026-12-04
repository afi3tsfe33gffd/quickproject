**English** · [فارسی](README.fa.md) · [简体中文](README.zh.md)

# meridian

Runs a local core service behind an edge link, so a machine with no public IP
and no open inbound ports is reachable over `443` at a `*.trycloudflare.com`
address (or your own hostname).

Installs to `/usr/local/meridian`, registers a service, and prints a share URI
plus a scannable QR code.

```
client ──TLS/WS:443──▶ edge ──▶ edge client ──▶ core (127.0.0.1) ──▶ internet
```

## Install

One command, no clone needed:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/afi3tsfe33gffd/quickproject/main/install.sh)
```

Interactive by default: it asks for the mode, ports, UUID, WebSocket path,
remark and heartbeat, showing current values as defaults so Enter-through is
safe.

Non-interactive — arguments go straight on the end:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/afi3tsfe33gffd/quickproject/main/install.sh) --yes
bash <(curl -Ls https://raw.githubusercontent.com/afi3tsfe33gffd/quickproject/main/install.sh) \
  --mode fixed --hostname link.example.com --link-name meridian --yes
```

`install.sh` bootstraps itself: run without the repo beside it, it fetches the
tree into a temp dir, hands off, and cleans up. From a clone `sudo ./install.sh`
still works unchanged. `MD_REF=v1.0.0` pins a tag or commit instead of `main`.

| flag | meaning |
|---|---|
| `--yes` | accept defaults, no prompts |
| `--mode instant\|fixed` | link mode |
| `--hostname H` | public hostname (fixed mode) |
| `--link-name N` | edge link name (fixed mode) |
| `--port N` | loopback origin port the edge client forwards to (default 8080) |
| `--local-port N` | local port written into the client config (default 10808) |
| `--uuid U` / `--ws-path P` | supply instead of generating |
| `--remark R` | config name shown in client apps (default `meridian`) |
| `--transport T` | `ws` (default), `httpupgrade`, or `xhttp` (fixed mode only) |
| `--pre-release` | install the newest core build, including upstream pre-releases |
| `--core-channel C` | `stable` (default) or `prerelease` |
| `--core-version V` | pin an exact tag, e.g. `v26.9.30` |
| `--heartbeat N` | WebSocket ping interval, seconds (default 30) |
| `--prefix DIR` | install elsewhere (default `/usr/local/meridian`) |
| `--no-service` | install files only, no service |

The installer verifies the core download against its published `SHA2-256`
digest and refuses to install on mismatch.

## Modes

**instant** — free, no account. The hostname is assigned randomly and
**re-issued on every restart**, so clients must be re-imported each time.
The provider gives these no uptime guarantee.

**fixed** — a fixed hostname on a domain already in your account.
One-time setup:

```bash
cloudflared tunnel login
cloudflared tunnel create meridian
cloudflared tunnel route dns meridian link.example.com
```

Then install with `--mode fixed --hostname link.example.com --link-name meridian`.
The URI and QR stay valid across restarts.

## Managing it

```bash
meridian-cli status         # service state, mode, current hostname
meridian-cli qr             # QR code for the current URI
meridian-cli link           # the share URI
meridian-cli link --full    # same, with redundant sni/host spelled out
meridian-cli client         # client config JSON
meridian-cli log -f edge    # daemon | core | edge | access | error
meridian-cli restart        # instant mode: yields a NEW hostname
meridian-cli reconfigure    # re-run the wizard
meridian-cli update         # update core + edge client
meridian-cli uninstall
```

Most commands need `sudo`: the config holds the client credential and is mode `600`.

## Transports

The edge constrains the choice, and **it matters whether you use an instant
link or your own domain**:

| transport | instant link | fixed (your domain) | why |
|---|---|---|---|
| `ws` | **works** | **works** | 101 upgrade to a raw pipe the edge passes through untouched |
| `httpupgrade` | **works**\* | **works**\* | same upgrade, no WS framing or masking, so faster |
| `xhttp` | fails | **works** (packet-up) | see below |
| Other transports (raw TCP, mKCP, QUIC, handshake-based) | impossible | impossible | The edge terminates TLS |

\* `httpupgrade` needs a core build carrying the `Sec-WebSocket-Key` handshake
fix (merged 2026-09-29, first shipped in `v26.9.30`). Older builds send an
incomplete handshake and the edge answers `500`, so install with
`--pre-release`. It also has no heartbeat, so idle connections drop after ~126s.

## Core version

Upstream flags nearly every build as a pre-release, so `releases/latest` — and
therefore the default `stable` channel — resolves to a tag that is months behind
the project's current version (at time of writing `v26.3.27` from March, against
`v26.9.30`). Use `--pre-release` for the current build, or `--core-version` to
pin an exact tag. Both channels are checksum-verified against the published
`SHA2-256` the same way.

**Why `xhttp` needs your own domain.** An instant link withholds a response body
until 131072 bytes have accumulated and never streams small writes — not even
after an initial burst. That deadlocks XHTTP's downlink: the few KB of TLS
handshake sit in the buffer, so traffic never reaches the threshold that would
flush it. A 5 MB download through an instant link returned 0 bytes. A real zone
streams small writes immediately (chunks emitted 1/sec arrived 1s apart), so
XHTTP works there. Only `packet-up` — `stream-up`/`stream-one` need a streaming
request body, which the edge buffers.

**Why handshake-based transports can never work.** The edge terminates TLS with
its own certificate, so their handshakes never reach this server. Measured:
`remote error: tls: handshake failure`, with the origin seeing no connection at
all. No port or setting changes that.

Three settings in the generated configs are load-bearing:

- **`alpn: ["http/1.1"]`** (client) — the core otherwise offers `h2`, and a
  negotiated `h2` breaks the HTTP/1.1 WebSocket upgrade.
- **`heartbeatPeriod: 30`** — the edge drops idle WebSockets at 100s with a
  TCP RST and no close handshake. Without a ping, idle SSH/RDP sessions die silently.
- **`sockopt.trustedXForwardedFor: ["CF-Connecting-IP"]`** (server) — takes
  **header names**, not IPs. Without it the core logs a warning per connection and
  attributes every client to `127.0.0.1`.

Do not use the resulting source IP for access control: the edge *appends* to a
client-supplied `X-Forwarded-For` and the core reads the leftmost value, so it is
forgeable. It is fine for logging.

## Note on use

The edge provider's own disclaimer states these account-less links have
no uptime guarantee and that the provider reserves the right to investigate use
for violations of its Online Services Terms. Fixed mode ties the traffic to your
account and a domain you own. Worth being deliberate about either way.
