#!/usr/bin/env bash
# Service integration: systemd on Linux, launchd on macOS.
# The unit runs lib/run.sh, which supervises core + edge client together.

MD_SYSTEMD_UNIT="/etc/systemd/system/${MD_SERVICE_NAME}.service"
MD_PLIST="/Library/LaunchDaemons/${MD_PLIST_LABEL}.plist"

md_service_install() {
  case "$(md_service_kind)" in
    systemd)
      cat > "$MD_SYSTEMD_UNIT" <<UNIT
[Unit]
Description=meridian — local service behind an edge link
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment=MD_PREFIX=$MD_PREFIX
ExecStart=$MD_LIB/run.sh
Restart=always
RestartSec=5
KillMode=mixed
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
UNIT
      systemctl daemon-reload
      systemctl enable "$MD_SERVICE_NAME" >/dev/null 2>&1
      ok "systemd unit installed: $MD_SYSTEMD_UNIT"
      ;;
    launchd)
      mkdir -p "$MD_LOG"
      cat > "$MD_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$MD_PLIST_LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$MD_LIB/run.sh</string></array>
  <key>EnvironmentVariables</key>
  <dict><key>MD_PREFIX</key><string>$MD_PREFIX</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$MD_LOG/daemon.log</string>
  <key>StandardErrorPath</key><string>$MD_LOG/daemon.log</string>
</dict>
</plist>
PLIST
      chmod 644 "$MD_PLIST"
      ok "launchd daemon installed: $MD_PLIST"
      ;;
    *)
      warn "no supported service manager found — run '$MD_LIB/run.sh' manually"
      return 1
      ;;
  esac
}

md_service_start() {
  case "$(md_service_kind)" in
    systemd) systemctl start "$MD_SERVICE_NAME" ;;
    launchd)
      launchctl bootstrap system "$MD_PLIST" 2>/dev/null \
        || launchctl load -w "$MD_PLIST" 2>/dev/null \
        || die "could not start launchd job"
      ;;
    *) return 1 ;;
  esac
}

md_service_stop() {
  case "$(md_service_kind)" in
    systemd) systemctl stop "$MD_SERVICE_NAME" 2>/dev/null || true ;;
    launchd)
      launchctl bootout "system/$MD_PLIST_LABEL" 2>/dev/null \
        || launchctl unload -w "$MD_PLIST" 2>/dev/null || true
      ;;
  esac
}

md_service_restart() { md_service_stop; md_service_start; }

md_service_running() {
  case "$(md_service_kind)" in
    systemd) systemctl is-active --quiet "$MD_SERVICE_NAME" ;;
    launchd) launchctl print "system/$MD_PLIST_LABEL" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

md_service_uninstall() {
  md_service_stop
  case "$(md_service_kind)" in
    systemd)
      systemctl disable "$MD_SERVICE_NAME" >/dev/null 2>&1 || true
      rm -f "$MD_SYSTEMD_UNIT"
      systemctl daemon-reload
      ;;
    launchd) rm -f "$MD_PLIST" ;;
  esac
}
