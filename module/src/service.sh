#!/system/bin/sh
# ==============================================================================
# OnyxZygisk · late-start service stage
#
# Mirrors service.sh for classic Zygisk modules when their lifecycle is not
# already managed by Magisk's built-in Zygisk implementation, and recovers a
# monitor that never started at post-fs-data.
# ==============================================================================

DEBUG=@DEBUG@

MODDIR=${0%/*}
ONYX_DIR=${ONYX_DIR:-@WORK_DIRECTORY@}
ONYX_LOG=${ONYX_LOG:-$ONYX_DIR/onyxzygisk.log}
ONYX_TAG=${ONYX_TAG:-OnyxZygisk}
ONYX_STAGE=service

mkdir -p "$ONYX_DIR" 2>/dev/null
onyx_log() {
  _line="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) [$ONYX_STAGE] $*"
  log -p i -t "$ONYX_TAG" "$*" 2>/dev/null
  printf '%s\n' "$_line" >> "$ONYX_LOG" 2>/dev/null
}

onyx_log "---- boot: service (late_start) start (pid $$) ----"
onyx_log "env: ZYGISK_ENABLED=${ZYGISK_ENABLED:-<unset>} MAGISK_VER_CODE=${MAGISK_VER_CODE:-<unset>} KSU=${KSU:-<unset>} API=${API:-<unset>} ARCH=${ARCH:-<unset>}"

if [ "$ZYGISK_ENABLED" = "1" ]; then
  onyx_log "built-in Zygisk is enabled (ZYGISK_ENABLED=1): standing down, Magisk already drives zygote"
  exit 0
fi

# ── Boot-loop fail-safe: health witness ───────────────────────────────────────
# zygisk-init.sh increments a counter once per kernel boot.  Reset it as soon
# as Android reports boot completion.  The old unconditional 120-second delay
# falsely counted perfectly healthy boots when the user applied another
# hot-plug change shortly after reaching the launcher.  The window is five
# minutes: long enough for a slow boot on a custom kernel, short enough that a
# real loop latches injection off within three boots instead of thirty minutes.
(
  waited=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$waited" -lt 300 ]; do
    sleep 2
    waited=$((waited + 2))
  done
  if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
    rm -f "@WORK_DIRECTORY@/boot_fail_count" \
      "@WORK_DIRECTORY@/boot_fail_boot_id"
    onyx_log "boot health confirmed after ${waited}s; consecutive-failure counter cleared"
  else
    onyx_log "boot health NOT confirmed within ${waited}s; the fail-safe counter keeps its value"
  fi
) &

cd "$MODDIR"

if [ "$(command -v magisk 2>/dev/null)" ]; then
  for file in ../*; do
    if [ -d "$file" ] && [ -d "$file/zygisk" ] && ! [ -f "$file/disable" ]; then
      if [ -f "$file/service.sh" ]; then
        cd "$file"
        onyx_log "mirroring service.sh of $(basename "$file")"
        sh "$(realpath ./service.sh)" >>"$ONYX_LOG" 2>&1 &
        cd "$MODDIR"
      fi
    fi
  done
else
  onyx_log "no 'magisk' in PATH: skipping the classic-module service mirror"
fi

# The monitor has exactly one start path: post-fs-data.sh. An earlier revision
# of this fork also re-entered the bootstrap here at late start; that is gone on
# purpose. A second entry point means a second monitor (or a second daemon) can
# appear after boot, and a zygote runtime that starts twice is exactly how a
# working device turns into a boot loop.
onyx_log "late-start done; the monitor is started only from post-fs-data.sh"
