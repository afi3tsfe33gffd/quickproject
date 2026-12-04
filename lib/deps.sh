#!/usr/bin/env bash
# Dependency acquisition: core, edge client, qrencode.
# Binaries are installed under $MD_BIN so meridian owns its own toolchain
# and does not depend on whatever happens to be on PATH.

# Upstream flags nearly every build as a pre-release, so /releases/latest
# resolves to a much older tag than the project's actual current version. The
# list endpoint is used instead so both channels are reachable.
GH_CORE_LIST="https://api.github.com/repos/XTLS/Xray-core/releases?per_page=30"
GH_EDGE_LIST="https://github.com/cloudflare/cloudflared/releases/latest/download"

md_have() { command -v "$1" >/dev/null 2>&1; }

md_need_tools() {
  local missing=()
  for t in curl unzip tar; do md_have "$t" || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "missing required tools: ${missing[*]}"
}

# Resolve the newest core tag, or honour an explicit MD_CORE_VERSION.
# Newest non-draft tag on the requested channel.
#   MD_CORE_CHANNEL=prerelease  newest build of any kind
#   MD_CORE_CHANNEL=stable      newest build NOT flagged pre-release (default)
# MD_CORE_VERSION pins an exact tag and wins over both.
md_core_tag() {
  if [ -n "${MD_CORE_VERSION:-}" ]; then printf '%s' "$MD_CORE_VERSION"; return; fi
  local want_pre=0
  [ "${MD_CORE_CHANNEL:-stable}" = prerelease ] && want_pre=1
  # No early exit: closing the pipe mid-body makes curl fail with "(56) Failure
  # writing output", which is noise on an installer's stderr and a non-zero exit.
  # Read the whole body and keep only the first match instead.
  curl -fsSL --max-time 30 "$GH_CORE_LIST" | awk -v want_pre="$want_pre" '
    /"tag_name"/ { if (match($0, /"tag_name": *"[^"]*"/)) {
                     t = substr($0, RSTART, RLENGTH); gsub(/.*: *"|"$/, "", t); tag = t } }
    /"draft"/      { draft = /true/ }
    /"prerelease"/ { pre = /true/
                     # prerelease is the last of the three fields per record, so
                     # the record is complete at this point.
                     if (found == "" && tag != "" && !draft && (want_pre || !pre)) { found = tag }
                     tag = "" }
    END { if (found != "") print found }
  '
}

# Kept for callers that still use the old name.
md_core_latest_tag() { md_core_tag; }

md_sha256() {
  if md_have sha256sum; then sha256sum "$1" | awk '{print $1}'
  elif md_have shasum;  then shasum -a 256 "$1" | awk '{print $1}'
  else echo ""; fi
}

# Download the core and verify it against the published .dgst before installing.
md_fetch_core() {
  local tag asset url tmp want got
  tag="$(md_core_tag)"
  [ -n "$tag" ] || die "could not determine a core version on the ${MD_CORE_CHANNEL:-stable} channel"

  case "$(md_os)" in
    linux) asset="Xray-linux-$(md_arch).zip" ;;
    macos) asset="Xray-macos-$(md_arch).zip" ;;
  esac
  url="https://github.com/XTLS/Xray-core/releases/download/$tag/$asset"

  info "downloading core $tag ($asset, ${MD_CORE_CHANNEL:-stable} channel)"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
  curl -fsSL --max-time 300 -o "$tmp/x.zip" "$url" || die "download failed: $url"

  # The .dgst sidecar carries several digests; we want the SHA2-256 line.
  if curl -fsSL --max-time 60 -o "$tmp/x.dgst" "$url.dgst" 2>/dev/null; then
    want="$(sed -n 's/^SHA2-256= *//p' "$tmp/x.dgst" | head -1 | tr -d '[:space:]')"
    got="$(md_sha256 "$tmp/x.zip")"
    if [ -n "$want" ] && [ -n "$got" ]; then
      [ "$want" = "$got" ] || die "checksum mismatch for $asset (expected $want, got $got)"
      ok "checksum verified"
    else
      warn "could not verify checksum (no digest tool or digest line)"
    fi
  else
    warn "no .dgst published for $asset — skipping checksum verification"
  fi

  mkdir -p "$MD_BIN"
  unzip -oq "$tmp/x.zip" -d "$tmp/x" || die "unzip failed"
  install -m 0755 "$tmp/x/xray" "$MD_BIN/xray"
  for d in geoip.dat geosite.dat; do
    [ -f "$tmp/x/$d" ] && install -m 0644 "$tmp/x/$d" "$MD_BIN/$d"
  done
  printf '%s\n' "$tag" > "$MD_BIN/.core-version"
  ok "core $tag -> $MD_BIN/xray"
}

md_fetch_edge() {
  local asset tmp
  mkdir -p "$MD_BIN"
  case "$(md_os)-$(uname -m)" in
    linux-x86_64|linux-amd64)  asset="cloudflared-linux-amd64" ;;
    linux-aarch64|linux-arm64) asset="cloudflared-linux-arm64" ;;
    linux-armv7l)              asset="cloudflared-linux-arm" ;;
    linux-i386|linux-i686)     asset="cloudflared-linux-386" ;;
    macos-arm64)               asset="cloudflared-darwin-arm64.tgz" ;;
    macos-x86_64)              asset="cloudflared-darwin-amd64.tgz" ;;
    *) die "no edge client build for $(uname -s)/$(uname -m)" ;;
  esac

  info "downloading edge client ($asset)"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
  curl -fsSL --max-time 300 -o "$tmp/$asset" "$GH_EDGE_LIST/$asset" \
    || die "download failed: $GH_EDGE_LIST/$asset"

  case "$asset" in
    *.tgz)
      tar -xzf "$tmp/$asset" -C "$tmp" || die "extract failed"
      install -m 0755 "$tmp/cloudflared" "$MD_BIN/cloudflared" ;;
    *)
      install -m 0755 "$tmp/$asset" "$MD_BIN/cloudflared" ;;
  esac
  ok "edge client -> $MD_BIN/cloudflared"
}

# Prefer our own copies, fall back to whatever is on PATH.
md_core_bin()        { [ -x "$MD_BIN/xray" ] && printf '%s' "$MD_BIN/xray" || command -v xray; }
md_edge_bin() { [ -x "$MD_BIN/cloudflared" ] && printf '%s' "$MD_BIN/cloudflared" || command -v cloudflared; }

# qrencode has no portable static build, so use the platform package manager.
md_ensure_qrencode() {
  md_have qrencode && { ok "qrencode already present"; return 0; }
  info "installing qrencode (for terminal QR codes)"
  if   md_have brew && [ "$(id -u)" -ne 0 ]; then brew install qrencode >/dev/null 2>&1
  elif md_have apt-get; then apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq qrencode >/dev/null 2>&1
  elif md_have dnf;     then dnf install -y -q qrencode >/dev/null 2>&1
  elif md_have yum;     then yum install -y -q qrencode >/dev/null 2>&1
  elif md_have pacman;  then pacman -Sy --noconfirm --quiet qrencode >/dev/null 2>&1
  elif md_have apk;     then apk add --quiet libqrencode-tools >/dev/null 2>&1
  fi
  if md_have qrencode; then ok "qrencode installed"; return 0; fi
  warn "could not install qrencode — 'meridian-cli qr' will print the URI instead"
  return 1
}
