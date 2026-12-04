#!/usr/bin/env bash
# meridian installer — core service behind an edge link.
#
# One-liner (no clone needed):
#   bash <(curl -Ls https://raw.githubusercontent.com/afi3tsfe33gffd/quickproject/main/install.sh)
#
# From a clone:
#   sudo ./install.sh                 interactive
#   sudo ./install.sh --yes           non-interactive, defaults
#   sudo ./install.sh --mode fixed --hostname link.example.com --link-name meridian --yes
#
# Everything lands under $MD_PREFIX (default /usr/local/meridian) and is
# managed afterwards with `meridian-cli`.
set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || SRC=''
MD_PREFIX="${MD_PREFIX:-/usr/local/meridian}"

MD_REPO="${MD_REPO:-afi3tsfe33gffd/quickproject}"
MD_REF="${MD_REF:-main}"

# ---------------------------------------------------------------- bootstrap ---
# Run as `bash <(curl -Ls .../install.sh)` this script is /dev/fd/63 with no
# lib/ beside it, so fetch the repo and hand off to the unpacked copy. From a
# clone lib/ is present and this block is skipped. MD_BOOTSTRAPPED guards
# against looping on a malformed archive.
if [ -z "${MD_BOOTSTRAPPED:-}" ] && { [ -z "$SRC" ] || [ ! -f "$SRC/lib/common.sh" ]; }; then
  _b_die() { printf 'fail %s\n' "$*" >&2; exit 1; }
  for _t in curl tar; do
    command -v "$_t" >/dev/null 2>&1 || _b_die "missing required tool: $_t"
  done

  printf '\n  meridian installer\n  source: github.com/%s @ %s\n\n' "$MD_REPO" "$MD_REF"

  _tmp="$(mktemp -d)"
  # Not exec below, so this trap still runs and the unpacked tree is removed.
  trap 'rm -rf "$_tmp"' EXIT

  printf '==> fetching %s@%s\n' "$MD_REPO" "$MD_REF"
  curl -fsSL "https://codeload.github.com/$MD_REPO/tar.gz/$MD_REF" \
    | tar -xz -C "$_tmp" --strip-components=1 \
    || _b_die "could not download $MD_REPO@$MD_REF — check the repo name and ref"
  [ -f "$_tmp/lib/common.sh" ] || _b_die "archive is missing lib/ — wrong repo or ref?"
  chmod +x "$_tmp/install.sh" "$_tmp/lib/run.sh" 2>/dev/null || true

  # Elevate only the install itself. Mirrors the rule further down: a
  # --no-service install into a writable prefix needs no privileges, so do not
  # ask for a password it will never use.
  _run=(bash)
  if [ "$(id -u)" -ne 0 ]; then
    _need_root=1
    case " $* " in
      *" --no-service "*)
        _prefix="$MD_PREFIX"; _prev=''
        for _a in "$@"; do [ "$_prev" = --prefix ] && _prefix="$_a"; _prev="$_a"; done
        if mkdir -p "$_prefix" 2>/dev/null && [ -w "$_prefix" ]; then _need_root=0; fi ;;
    esac
    if [ "$_need_root" -eq 1 ]; then
      command -v sudo >/dev/null 2>&1 || _b_die "this needs root and sudo is not available"
      # -E so MD_BOOTSTRAPPED and MD_PREFIX survive into the elevated run.
      _run=(sudo -E bash)
    fi
  fi

  # `bash <(curl ...)` keeps a real tty on stdin and needs nothing. Under
  # `curl ... | bash` stdin is the spent pipe the script arrived on, so point it
  # back at the terminal. The probe opens /dev/tty rather than testing -r: under
  # CI, cron or a daemon the node exists and passes -r but opening fails ENXIO.
  if [ -t 0 ]; then
    MD_BOOTSTRAPPED=1 "${_run[@]}" "$_tmp/install.sh" "$@"
  elif ( : < /dev/tty ) 2>/dev/null; then
    MD_BOOTSTRAPPED=1 "${_run[@]}" "$_tmp/install.sh" "$@" < /dev/tty
  else
    case " $* " in
      *" --yes "*|*" -y "*) ;;
      *) _b_die "no terminal available for the setup wizard — re-run with --yes" ;;
    esac
    MD_BOOTSTRAPPED=1 "${_run[@]}" "$_tmp/install.sh" "$@"
  fi
  exit $?
fi

# shellcheck disable=SC1091
. "$SRC/lib/common.sh"
# shellcheck disable=SC1091
. "$SRC/lib/deps.sh"
# shellcheck disable=SC1091
. "$SRC/lib/config.sh"
# shellcheck disable=SC1091
. "$SRC/lib/qr.sh"
# shellcheck disable=SC1091
. "$SRC/lib/service.sh"
# shellcheck disable=SC1091
. "$SRC/lib/wizard.sh"

ASSUME_YES=0
NO_SERVICE=0

while [ $# -gt 0 ]; do
  case "$1" in
    -y|--yes)        ASSUME_YES=1 ;;
    --prefix)        MD_PREFIX="$2"; shift ;;
    --mode)          MD_MODE="$2"; shift ;;
    --hostname)      MD_HOSTNAME="$2"; shift ;;
    --link-name)     MD_LINK_NAME="$2"; shift ;;
    --port)          MD_PORT="$2"; shift ;;
    --local-port)    MD_LOCAL_PORT="$2"; shift ;;
    --uuid)          MD_UUID="$2"; shift ;;
    --ws-path)       MD_WSPATH="$2"; shift ;;
    --remark)        MD_REMARK="$2"; shift ;;
    --transport)     MD_TRANSPORT="$2"; shift ;;
    --core-channel)  MD_CORE_CHANNEL="$2"; shift ;;
    --pre-release)   MD_CORE_CHANNEL=prerelease ;;
    --core-version)  MD_CORE_VERSION="$2"; shift ;;
    --heartbeat)     MD_HEARTBEAT="$2"; shift ;;
    --no-service)    NO_SERVICE=1 ;;
    -h|--help)
      sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
  shift
done

# Re-derive the paths in case --prefix moved them.
MD_CONF="$MD_PREFIX/etc/meridian.conf"
MD_BIN="$MD_PREFIX/bin"; MD_ETC="$MD_PREFIX/etc"
MD_LOG="$MD_PREFIX/log"; MD_RUN="$MD_PREFIX/run"; MD_LIB="$MD_PREFIX/lib"
MD_SYSTEMD_UNIT="/etc/systemd/system/${MD_SERVICE_NAME}.service"
MD_PLIST="/Library/LaunchDaemons/${MD_PLIST_LABEL}.plist"

# Root is only genuinely needed for the service manager and for writing under
# /usr/local. A --no-service install into a writable prefix runs unprivileged,
# which also makes the installer testable without touching the system.
md_writable() { mkdir -p "$1" 2>/dev/null && [ -w "$1" ]; }
if [ "$NO_SERVICE" -eq 0 ] || ! md_writable "$MD_PREFIX"; then
  need_root
fi
md_need_tools

log ""
printf '%s  meridian%s — local service over an edge link\n' "$C_BOLD" "$C_RESET"
printf '  %s%s / %s -> %s%s\n' "$C_DIM" "$(md_os)" "$(md_arch)" "$MD_PREFIX" "$C_RESET"
log ""

# Carry forward an existing install so re-running is an upgrade, not a reset.
if [ -f "$MD_CONF" ]; then
  info "existing install found — current settings will be offered as defaults"
  # shellcheck disable=SC1090
  . "$MD_CONF"
fi

mkdir -p "$MD_BIN" "$MD_ETC" "$MD_LOG" "$MD_RUN" "$MD_LIB"

info "installing scripts"
install -m 0644 "$SRC"/lib/common.sh "$SRC"/lib/deps.sh "$SRC"/lib/config.sh \
                "$SRC"/lib/qr.sh "$SRC"/lib/service.sh "$SRC"/lib/wizard.sh "$MD_LIB/"
install -m 0755 "$SRC"/lib/run.sh "$MD_LIB/run.sh"
install -m 0755 "$SRC"/bin/meridian-cli "$MD_BIN/meridian-cli"
if mkdir -p /usr/local/bin 2>/dev/null && [ -w /usr/local/bin ]; then
  ln -sf "$MD_BIN/meridian-cli" /usr/local/bin/meridian-cli
  ok "meridian-cli -> /usr/local/bin/meridian-cli"
else
  warn "/usr/local/bin not writable — call $MD_BIN/meridian-cli directly"
fi

# Binaries first: the wizard uses `core uuid` when it is available.
[ -x "$MD_BIN/xray" ]        || md_fetch_core
[ -x "$MD_BIN/cloudflared" ] || md_fetch_edge
md_ensure_qrencode || true

if [ "$ASSUME_YES" -eq 1 ]; then
  MD_MODE="${MD_MODE:-instant}"
  MD_PORT="${MD_PORT:-8080}"
  MD_LOCAL_PORT="${MD_LOCAL_PORT:-10808}"
  MD_HEARTBEAT="${MD_HEARTBEAT:-30}"
  MD_METRICS="${MD_METRICS:-127.0.0.1:20241}"
  MD_UUID="${MD_UUID:-$(md_gen_uuid)}"
  MD_WSPATH="${MD_WSPATH:-$(rand_path)}"
  MD_REMARK="${MD_REMARK:-meridian}"
  MD_TRANSPORT="${MD_TRANSPORT:-ws}"
  MD_CORE_CHANNEL="${MD_CORE_CHANNEL:-stable}"
  case "$MD_TRANSPORT" in
    ws|httpupgrade) ;;
    xhttp) [ "$MD_MODE" = fixed ] || die "--transport xhttp requires --mode fixed (an instant link cannot carry it)" ;;
    *) die "unknown transport: $MD_TRANSPORT (ws, httpupgrade, xhttp)" ;;
  esac
  case "$MD_CORE_CHANNEL" in
    stable|prerelease) ;;
    *) die "unknown core channel: $MD_CORE_CHANNEL (stable, prerelease)" ;;
  esac
  MD_HOSTNAME="${MD_HOSTNAME:-}"
  MD_LINK_NAME="${MD_LINK_NAME:-}"
  [ "$MD_MODE" = fixed ] && [ -z "$MD_HOSTNAME" ] && die "--mode fixed requires --hostname"
else
  md_wizard
fi

md_save_conf
md_gen_server
ok "config written to $MD_CONF"

if [ "$NO_SERVICE" -eq 1 ]; then
  warn "skipping service installation (--no-service)"
  log ""
  log "run it manually with:  sudo $MD_LIB/run.sh"
  exit 0
fi

info "installing service ($(md_service_kind))"
md_service_install || { warn "no service manager — start manually: sudo $MD_LIB/run.sh"; exit 0; }

info "starting"
md_service_stop
md_service_start

# In instant mode the hostname only exists once the edge client has registered.
printf '  waiting for the link'
HOST=''
for _ in $(seq 1 60); do
  if [ -s "$MD_RUN/hostname" ]; then HOST="$(cat "$MD_RUN/hostname")"; break; fi
  printf '.'; sleep 1
done
printf '\n'

if [ -z "$HOST" ]; then
  warn "the link did not come up in 60s"
  log "check:  meridian-cli log edge"
  exit 1
fi

ok "link up: https://$HOST"
md_show_link_and_qr

cat <<DONE
  ${C_BOLD}next${C_RESET}
    meridian-cli status      service state and hostname
    meridian-cli qr          show the QR code again
    meridian-cli client      print the client config JSON

DONE

if [ "$MD_MODE" = instant ]; then
  printf '  %sInstant mode: the hostname changes on every restart, so re-scan the QR\n' "$C_YELLOW"
  printf '  after each restart. Use fixed mode for a stable address.%s\n\n' "$C_RESET"
fi
