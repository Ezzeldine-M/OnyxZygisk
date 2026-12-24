#!/system/bin/sh
# ==============================================================================
# OnyxZygisk · post-fs-data stage
#
# Starts the runtime and mirrors the lifecycle scripts of classic Zygisk
# modules when Magisk's built-in Zygisk is not driving them.
#
# Every branch below logs before it acts. A module that exited at the guard, a
# missing monitor binary and a monitor that died on exec all used to look
# identical from the outside: no process, nothing in logcat, nothing in the
# WebUI. The log file is the only durable record of which of those happened,
# so it is opened before anything else can fail.
# ==============================================================================

MODDIR=${0%/*}
ONYX_DIR=@WORK_DIRECTORY@
ONYX_LOG="$ONYX_DIR/onyxzygisk.log"
ONYX_TAG=OnyxZygisk
ONYX_STAGE=post-fs-data

mkdir -p "$ONYX_DIR" 2>/dev/null
# One rotation per boot keeps the file small enough to read in the WebUI.
if [ -f "$ONYX_LOG" ]; then
  _size=$(wc -c < "$ONYX_LOG" 2>/dev/null | tr -d " ")
  case "$_size" in ''|*[!0-9]*) _size=0 ;; esac
  [ "$_size" -gt 262144 ] && mv -f "$ONYX_LOG" "$ONYX_LOG.1" 2>/dev/null
fi

onyx_log() {
  _line="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) [$ONYX_STAGE] $*"
  log -p i -t "$ONYX_TAG" "$*" 2>/dev/null
  printf '%s\n' "$_line" >> "$ONYX_LOG" 2>/dev/null
}

onyx_log "---- boot: post-fs-data start (pid $$) ----"
onyx_log "module dir: $MODDIR"
onyx_log "env: ZYGISK_ENABLED=${ZYGISK_ENABLED:-<unset>} MAGISK_VER_CODE=${MAGISK_VER_CODE:-<unset>} KSU=${KSU:-<unset>} APATCH=${APATCH:-<unset>} API=${API:-<unset>} ARCH=${ARCH:-<unset>}"
onyx_log "cwd: $(pwd 2>/dev/null) · magisk: $(command -v magisk 2>/dev/null || echo '<not in PATH>')"

# Magisk drives zygote itself when its built-in Zygisk is enabled, and then
# exports ZYGISK_ENABLED=1 to module scripts (native/src/core/scripting.cpp).
# Running this ptrace runtime on top of that would inject twice, so we stand
# down. Test the value rather than mere non-emptiness: a stray "0" or "false"
# in the environment must not be able to switch the whole module off silently.
if [ "$ZYGISK_ENABLED" = "1" ]; then
  onyx_log "built-in Zygisk is enabled (ZYGISK_ENABLED=1): standing down, Magisk already drives zygote"
  exit 0
fi

cd "$MODDIR" 2>/dev/null || onyx_log "WARN: cannot cd to $MODDIR"

if [ "$(command -v magisk 2>/dev/null)" ]; then
  for file in ../*; do
    if [ -d "$file" ] && [ -d "$file/zygisk" ] && ! [ -f "$file/disable" ]; then
      if [ -f "$file/post-fs-data.sh" ]; then
        cd "$file"
        onyx_log "mirroring post-fs-data.sh of $(basename "$file")"
        sh "$(realpath ./post-fs-data.sh)" >>"$ONYX_LOG" 2>&1
        cd "$MODDIR"
      fi
    fi
  done
else
  onyx_log "no 'magisk' in PATH: skipping the classic-module post-fs-data mirror"
fi

onyx_log "entering the shared bootstrap (zygisk-init.sh)"

# Enter the shared bootstrap used by both normal and late-load startup.
. "$MODDIR/zygisk-init.sh"
