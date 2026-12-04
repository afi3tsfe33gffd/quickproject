#!/usr/bin/env bash
# Interactive setup wizard, shared by install.sh and 'meridian-cli reconfigure'.
# Every prompt is pre-filled with the current value (on reconfigure) or a
# sensible default, so pressing Enter through the whole thing is valid.

md_gen_uuid() {
  local xb
  xb="$(md_core_bin 2>/dev/null || true)"
  if [ -n "$xb" ] && [ -x "$xb" ]; then "$xb" uuid; return; fi
  if command -v uuidgen >/dev/null 2>&1; then uuidgen | tr 'A-Z' 'a-z'; return; fi
  # Last resort: build a v4 UUID out of urandom.
  od -An -tx1 -N16 /dev/urandom | tr -d ' \n' | awk '{
    printf "%s-%s-4%s-a%s-%s\n", substr($0,1,8), substr($0,9,4),
           substr($0,14,3), substr($0,18,3), substr($0,21,12) }'
}

md_wizard() {
  local c

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Link mode" "$C_RESET"
  log ""
  printf '  %sInstant%s  — free, no account, random *.trycloudflare.com name.\n' "$C_BOLD" "$C_RESET"
  printf '           The hostname changes on EVERY restart, so clients must be\n'
  printf '           re-imported each time. The provider gives it no uptime guarantee.\n'
  log ""
  printf '  %sFixed%s  — fixed hostname on a domain you already have with the edge provider.\n' "$C_BOLD" "$C_RESET"
  printf '           Requires a one-time login and DNS route (see README).\n'
  log ""

  case "${MD_MODE:-instant}" in fixed) c=2 ;; *) c=1 ;; esac
  c="$(ask_choice "Which mode?" "$c" "instant link (no account)" "fixed link (stable hostname)")"
  case "$c" in
    1) MD_MODE=instant ;;
    2) MD_MODE=fixed ;;
  esac

  if [ "$MD_MODE" = fixed ]; then
    log ""
    printf '  %sBefore this works, run once:%s\n' "$C_DIM" "$C_RESET"
    printf '    cloudflared tunnel login\n'
    printf '    cloudflared tunnel create <name>\n'
    printf '    cloudflared tunnel route dns <name> <hostname>\n'
    log ""
    MD_LINK_NAME="$(ask 'Link name' "${MD_LINK_NAME:-meridian}")"
    MD_HOSTNAME="$(ask 'Public hostname' "${MD_HOSTNAME:-}" valid_host)"
  else
    MD_HOSTNAME=''
    MD_LINK_NAME=''
  fi

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Transport" "$C_RESET"
  log ""
  printf '  %sws%s           101 upgrade to a raw pipe. Works everywhere, the safe default.\n' "$C_BOLD" "$C_RESET"
  printf '  %shttpupgrade%s  Same upgrade, no WebSocket framing or masking, so measurably\n' "$C_BOLD" "$C_RESET"
  printf '               faster. Needs a core build with the Sec-WebSocket-Key handshake fix;\n'
  printf '               older builds are rejected by the edge.\n'
  printf '               No heartbeat, so idle connections drop after ~126s.\n'
  if [ "$MD_MODE" = fixed ]; then
    printf '  %sxhttp%s        Pure HTTP, no upgrade. packet-up only.\n' "$C_BOLD" "$C_RESET"
  else
    log ""
    printf '  %sxhttp is not offered in instant mode: an instant link withholds a response\n' "$C_DIM"
    printf '  body until 128 KiB accumulates and never streams small writes, which\n'
    printf '  deadlocks its downlink. It works in fixed mode.%s\n' "$C_RESET"
  fi
  log ""
  printf '  %sOther transports (raw TCP, mKCP, QUIC, handshake-based) cannot be offered at all:\n' "$C_DIM"
  printf '  The edge terminates TLS, so their handshakes never reach\n'
  printf '  this server. Measured: "tls: handshake failure", origin saw no connection.%s\n' "$C_RESET"
  log ""

  case "${MD_TRANSPORT:-ws}" in httpupgrade) c=2 ;; xhttp) c=3 ;; *) c=1 ;; esac
  if [ "$MD_MODE" = fixed ]; then
    c="$(ask_choice "Which transport?" "$c" "ws (recommended)" "httpupgrade (faster, needs patched core)" "xhttp (packet-up)")"
    case "$c" in 1) MD_TRANSPORT=ws ;; 2) MD_TRANSPORT=httpupgrade ;; 3) MD_TRANSPORT=xhttp ;; esac
  else
    [ "$c" = 3 ] && c=1
    c="$(ask_choice "Which transport?" "$c" "ws (recommended)" "httpupgrade (faster, needs patched core)")"
    case "$c" in 1) MD_TRANSPORT=ws ;; 2) MD_TRANSPORT=httpupgrade ;; esac
  fi

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Core version" "$C_RESET"
  log ""
  printf '  %sUpstream flags nearly every build as a GitHub pre-release, so the "stable"\n' "$C_DIM"
  printf '  channel lags months behind the project'"'"'s current version.%s\n' "$C_RESET"
  log ""
  case "${MD_CORE_CHANNEL:-stable}" in prerelease) c=2 ;; *) c=1 ;; esac
  c="$(ask_choice "Which core channel?" "$c" "stable (older, conservative)" "pre-release (current, recommended)")"
  case "$c" in 1) MD_CORE_CHANNEL=stable ;; 2) MD_CORE_CHANNEL=prerelease ;; esac

  # httpupgrade through the edge needs the Sec-WebSocket-Key handshake, which
  # only exists in builds newer than the current stable tag.
  if [ "$MD_TRANSPORT" = httpupgrade ] && [ "$MD_CORE_CHANNEL" = stable ]; then
    log ""
    warn "httpupgrade needs the Sec-WebSocket-Key handshake fix,"
    warn "which is not in the current stable build — the edge will answer 500."
    ask_yn "Switch to the pre-release channel?" y && MD_CORE_CHANNEL=prerelease
  fi

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Ports" "$C_RESET"
  log ""
  while :; do
    MD_PORT="$(ask 'Local origin port (edge -> core, loopback only)' "${MD_PORT:-8080}" valid_port)"
    if port_in_use "$MD_PORT" && ! md_self_running; then
      warn "port $MD_PORT is already in use by another process"
      ask_yn "Use it anyway?" n && break
    else
      break
    fi
  done
  MD_LOCAL_PORT="$(ask 'Local port to put in the generated client config' "${MD_LOCAL_PORT:-10808}" valid_port)"

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Credentials" "$C_RESET"
  log ""
  if [ -n "${MD_UUID:-}" ]; then
    printf '  current UUID: %s\n' "$MD_UUID"
    ask_yn "Generate a NEW UUID? (invalidates existing clients)" n && MD_UUID="$(md_gen_uuid)"
  else
    MD_UUID="$(md_gen_uuid)"
    printf '  generated UUID: %s\n' "$MD_UUID"
    ask_yn "Use a custom UUID instead?" n && MD_UUID="$(ask 'UUID' "$MD_UUID" valid_uuid)"
  fi

  if [ -n "${MD_WSPATH:-}" ]; then
    printf '  current path: %s\n' "$MD_WSPATH"
    ask_yn "Generate a NEW path?" n && MD_WSPATH="$(rand_path)"
  else
    MD_WSPATH="$(rand_path)"
    printf '  generated path: %s\n' "$MD_WSPATH"
    ask_yn "Use a custom path instead?" n && MD_WSPATH="$(ask 'Transport path' "$MD_WSPATH" valid_path)"
  fi

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Label" "$C_RESET"
  log ""
  printf '  %sShown as the config name in client apps, and used as the URI fragment.\n' "$C_DIM"
  printf '  Keep it short — it goes into the QR code.%s\n' "$C_RESET"
  MD_REMARK="$(ask 'Config remark' "${MD_REMARK:-meridian}")"

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Tuning" "$C_RESET"
  log ""
  printf '  %sThe edge drops idle WebSockets after 100s. A ping below that keeps\n' "$C_DIM"
  printf '  long-lived idle sessions (SSH, RDP) from dying silently.%s\n' "$C_RESET"
  if [ "$MD_TRANSPORT" = ws ]; then
    MD_HEARTBEAT="$(ask 'WebSocket heartbeat seconds (0 disables)' "${MD_HEARTBEAT:-30}")"
  else
    printf '  %s(only ws has a heartbeat; %s has none)%s\n' "$C_DIM" "$MD_TRANSPORT" "$C_RESET"
    MD_HEARTBEAT="${MD_HEARTBEAT:-30}"
  fi
  [[ "$MD_HEARTBEAT" =~ ^[0-9]+$ ]] || MD_HEARTBEAT=30
  if [ "$MD_HEARTBEAT" -ge 100 ]; then
    warn "heartbeat >= 100s will not beat the edge's idle timeout"
  fi

  MD_METRICS="${MD_METRICS:-127.0.0.1:20241}"
  if ask_yn "Change edge metrics address (advanced)?" n; then
    MD_METRICS="$(ask 'Metrics listen address' "$MD_METRICS")"
  fi

  log ""
  printf '%s%s%s\n' "$C_BOLD" "Summary" "$C_RESET"
  log ""
  printf '  mode        %s\n' "$MD_MODE"
  printf '  transport   %s\n' "$MD_TRANSPORT"
  printf '  core        %s channel\n' "$MD_CORE_CHANNEL"
  [ "$MD_MODE" = fixed ] && printf '  hostname    %s (link: %s)\n' "$MD_HOSTNAME" "$MD_LINK_NAME"
  printf '  origin      127.0.0.1:%s\n' "$MD_PORT"
  printf '  local       127.0.0.1:%s\n' "$MD_LOCAL_PORT"
  printf '  uuid        %s\n' "$MD_UUID"
  printf '  ws path     %s\n' "$MD_WSPATH"
  printf '  remark      %s\n' "$MD_REMARK"
  printf '  heartbeat   %ss\n' "$MD_HEARTBEAT"
  log ""
  ask_yn "Proceed with these settings?" y || die "cancelled"
}
