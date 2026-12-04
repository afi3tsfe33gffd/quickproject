#!/usr/bin/env bash
# Supervisor: runs core and edge client together and keeps the published
# connection details in sync. This is what the service unit executes.
#
# In instant mode the *.trycloudflare.com hostname is re-issued on every start,
# so the client config and share URI are regenerated here rather than at
# install time.
set -uo pipefail

MD_PREFIX="${MD_PREFIX:-/usr/local/meridian}"
# shellcheck disable=SC1091
. "$MD_PREFIX/lib/common.sh"
# shellcheck disable=SC1091
. "$MD_PREFIX/lib/deps.sh"
# shellcheck disable=SC1091
. "$MD_PREFIX/lib/config.sh"

md_load_conf
mkdir -p "$MD_LOG" "$MD_RUN"

CORE_BIN="$(md_core_bin)"; EDGE_BIN="$(md_edge_bin)"
[ -x "$CORE_BIN" ] || die "core not found at $MD_BIN/xray"
[ -x "$EDGE_BIN" ]  || die "edge client not found at $MD_BIN/cloudflared"

CORE_PID=''; EDGE_PID=''
cleanup() {
  [ -n "$CORE_PID" ] && kill "$CORE_PID" 2>/dev/null
  [ -n "$EDGE_PID" ]  && kill "$EDGE_PID"  2>/dev/null
  rm -f "$MD_RUN/hostname"
  wait 2>/dev/null
}
trap cleanup EXIT INT TERM

md_gen_server

log "$(date -u '+%Y-%m-%dT%H:%M:%SZ') starting core on 127.0.0.1:$MD_PORT"
"$CORE_BIN" run -c "$MD_ETC/server.json" >>"$MD_LOG/core.log" 2>&1 &
CORE_PID=$!

if [ "$MD_MODE" = fixed ]; then
  log "$(date -u '+%Y-%m-%dT%H:%M:%SZ') starting fixed link '$MD_LINK_NAME' -> $MD_HOSTNAME"
  "$EDGE_BIN" tunnel --no-autoupdate --url "http://127.0.0.1:$MD_PORT" \
    --metrics "$MD_METRICS" run "$MD_LINK_NAME" >>"$MD_LOG/edge.log" 2>&1 &
  EDGE_PID=$!
  HOST="$MD_HOSTNAME"
else
  log "$(date -u '+%Y-%m-%dT%H:%M:%SZ') starting instant link"
  "$EDGE_BIN" tunnel --no-autoupdate --url "http://127.0.0.1:$MD_PORT" \
    --metrics "$MD_METRICS" >>"$MD_LOG/edge.log" 2>&1 &
  EDGE_PID=$!
  # The edge client publishes the assigned hostname on its metrics server; this is
  # far more robust than scraping the startup banner out of stderr.
  HOST="$(curl -sf --retry 40 --retry-delay 1 --retry-connrefused --retry-all-errors \
           --max-time 90 "http://$MD_METRICS/quicktunnel" \
           | sed 's/.*"hostname":"\([^"]*\)".*/\1/')"
  if [ -z "$HOST" ]; then
    log "ERROR: could not obtain link hostname; see $MD_LOG/edge.log"
    exit 1
  fi
fi

md_gen_client "$HOST"
md_write_state "$HOST"
log "$(date -u '+%Y-%m-%dT%H:%M:%SZ') up: https://$HOST"

# If either process dies, exit so the service manager restarts the whole pair.
# A lone core with no link (or vice versa) is useless, and in instant mode an
# edge client restart means a new hostname that must be republished.
while :; do
  if ! kill -0 "$CORE_PID" 2>/dev/null; then log "core exited"; exit 1; fi
  if ! kill -0 "$EDGE_PID"  2>/dev/null; then log "edge client exited"; exit 1; fi
  sleep 5
done
