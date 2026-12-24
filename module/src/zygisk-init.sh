#!/system/bin/sh
# ==============================================================================
# OnyxZygisk · Shared runtime bootstrap
#
# Sourced by post-fs-data.sh (normal start), by service.sh (late-start
# recovery) and by late-load.sh (KernelSU LKM late-load).
# The caller must define MODDIR before entering this file.
#
# Everything here is idempotent and safe to enter twice in one boot: when a
# monitor is already alive the function returns without touching the live
# session, because deleting its sockets or re-copying its libraries underneath
# it would break a working runtime.
# ==============================================================================

ONYX_DIR=${ONYX_DIR:-@WORK_DIRECTORY@}
ONYX_LOG=${ONYX_LOG:-$ONYX_DIR/onyxzygisk.log}
ONYX_TAG=${ONYX_TAG:-OnyxZygisk}
ONYX_STAGE=${ONYX_STAGE:-init}

mkdir -p "$ONYX_DIR" 2>/dev/null
# Reuse the caller's logger when it already defined one.
type onyx_log >/dev/null 2>&1 || onyx_log() {
  _line="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) [$ONYX_STAGE] $*"
  log -p i -t "$ONYX_TAG" "$*" 2>/dev/null
  printf '%s\n' "$_line" >> "$ONYX_LOG" 2>/dev/null
}

create_sys_perm() {
  mkdir -p "$1"
  chmod 555 "$1"
  chcon u:object_r:system_file:s0 "$1"
}

TMP_PATH=@WORK_DIRECTORY@

# ── Monitor detection ─────────────────────────────────────────────────────────
# True while the pid exists and has not become a zombie: a child that exited
# but was never reaped still answers `kill -0`.
onyx_pid_alive() {
  _state=$(sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f1)
  [ -n "$_state" ] && [ "$_state" != "Z" ]
}

# Prints the pid of a live monitor, or nothing. The recorded pid is checked
# first; the /proc scan then catches a monitor started by an earlier boot stage
# or by hand, and does not depend on `pidof` being present (it is missing from
# some minimal recoveries) or on the 15-character comm name being untruncated.
onyx_monitor_pid() {
  _pid=$(cat "$TMP_PATH/monitor.pid" 2>/dev/null)
  case "$_pid" in ''|*[!0-9]*) _pid="" ;; esac
  if [ -n "$_pid" ] && onyx_pid_alive "$_pid"; then
    echo "$_pid"
    return 0
  fi
  for _d in /proc/[0-9]*; do
    [ -r "$_d/cmdline" ] || continue
    # argv[0] only: a longer command line that merely mentions the binary name
    # (a shell running a script, an editor) must not count as a monitor.
    _argv0=$(tr '\0' '\n' < "$_d/cmdline" 2>/dev/null | head -n 1)
    case "$_argv0" in
      */zygisk-ptrace64|*/zygisk-ptrace32|zygisk-ptrace64|zygisk-ptrace32)
        _pid=${_d#/proc/}
        if onyx_pid_alive "$_pid"; then
          echo "$_pid"
          return 0
        fi
        ;;
    esac
  done
  return 1
}

if _running=$(onyx_monitor_pid); then
  onyx_log "monitor already running (pid $_running); leaving the live session untouched"
  return 0
fi

# ── Workspace ─────────────────────────────────────────────────────────────────
# Runtime sockets share this directory with persistent user preferences such
# as hot-plug flags and mount mode. Preserve the directory across reboots and
# remove only stale IPC endpoints from the previous session.
#
# hotplug_restart_guard is deliberately NOT deleted here: it is the hot-plug
# circuit breaker's crash evidence. If the previous session ended while a
# restart was armed/observed, the daemon unplugs the named module at startup
# (see resolve_stale_restart_guard). Deleting the file here would destroy
# that evidence and let a system_server-crashing module loop every boot.
create_sys_perm "$TMP_PATH"
rm -f "$TMP_PATH"/*.sock "$TMP_PATH/init_monitor" \
  "$TMP_PATH"/hotplug_activated/*.applying

# ── Boot-loop fail-safe ───────────────────────────────────────────────────────
# Count consecutive kernel boots that never proved healthy. service.sh clears
# the counter as soon as Android reports boot completion; reaching the threshold
# means our injection itself is implicated in a boot loop, so latch the kill
# switch and let the monitor skip all ptrace/injection for the coming boots
# until the user clears the flag.
FAIL_COUNT_FILE="$TMP_PATH/boot_fail_count"
FAIL_BOOT_FILE="$TMP_PATH/boot_fail_boot_id"
FAILSAFE_FLAG="$TMP_PATH/injection_disabled"
fail_count=0
[ -f "$FAIL_COUNT_FILE" ] && fail_count=$(cat "$FAIL_COUNT_FILE" 2>/dev/null)
case "$fail_count" in ''|*[!0-9]*) fail_count=0 ;; esac
boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
counted_boot=$(cat "$FAIL_BOOT_FILE" 2>/dev/null)
if [ -z "$boot_id" ] || [ "$counted_boot" != "$boot_id" ]; then
  fail_count=$((fail_count + 1))
  echo "$fail_count" > "$FAIL_COUNT_FILE"
  [ -n "$boot_id" ] && echo "$boot_id" > "$FAIL_BOOT_FILE"
fi
if [ "$fail_count" -ge 3 ] && [ ! -f "$FAILSAFE_FLAG" ]; then
  touch "$FAILSAFE_FLAG"
  onyx_log "Boot-loop fail-safe: $fail_count consecutive unhealthy boots; injection latched OFF until $FAILSAFE_FLAG is removed"
fi
if [ -f "$FAILSAFE_FLAG" ]; then
  onyx_log "injection_disabled is present: the monitor refuses to inject until it is deleted (rm $FAILSAFE_FLAG), or until this module is reinstalled/updated, which clears it"
fi

# ── Runtime libraries ─────────────────────────────────────────────────────────
if [ -f "$MODDIR/lib64/libzygisk.so" ]; then
  create_sys_perm "$TMP_PATH/lib64"
  cp "$MODDIR/lib64/libzygisk.so" "$TMP_PATH/lib64/libzygisk.so"
  chcon u:object_r:system_file:s0 "$TMP_PATH/lib64/libzygisk.so"
fi

if [ -f "$MODDIR/lib/libzygisk.so" ]; then
  create_sys_perm "$TMP_PATH/lib"
  cp "$MODDIR/lib/libzygisk.so" "$TMP_PATH/lib/libzygisk.so"
  chcon u:object_r:system_file:s0 "$TMP_PATH/lib/libzygisk.so"
fi

[ "$DEBUG" = true ] && export RUST_BACKTRACE=1

# ── Zygote monitor ────────────────────────────────────────────────────────────
onyx_start_monitor() {
  if _running=$(onyx_monitor_pid); then
    onyx_log "monitor already running (pid $_running); not starting a second one"
    return 0
  fi

  _mon=""
  if [ -f "$MODDIR/bin/zygisk-ptrace64" ]; then
    _mon="$MODDIR/bin/zygisk-ptrace64"
  elif [ -f "$MODDIR/bin/zygisk-ptrace32" ]; then
    _mon="$MODDIR/bin/zygisk-ptrace32"
  fi
  if [ -z "$_mon" ]; then
    onyx_log "FATAL: no monitor binary under $MODDIR/bin (expected zygisk-ptrace64 on arm64)"
    onyx_log "bin/ contains: $(ls -1 "$MODDIR/bin" 2>&1 | tr '\n' ' ')"
    return 1
  fi
  if [ ! -x "$_mon" ]; then
    onyx_log "monitor $_mon was not executable; restoring mode 0755"
    chmod 0755 "$_mon" 2>/dev/null
  fi

  # The monitor resolves ./bin/zygiskd64, ./module.prop and the module
  # directory ("..") relative to its working directory, so it has to be
  # started from $MODDIR. Started anywhere else it exits at startup after
  # "open original prop" and reports nothing else.
  cd "$MODDIR" 2>/dev/null || onyx_log "WARN: cannot cd to $MODDIR; the monitor may not find its own files"

  onyx_log "starting monitor: $_mon monitor (cwd $(pwd 2>/dev/null), workdir $TMP_PATH)"
  "$_mon" monitor >>"$ONYX_LOG" 2>&1 &
  _pid=$!
  echo "$_pid" > "$TMP_PATH/monitor.pid" 2>/dev/null

  # Give it one second to fail. Everything it prints lands in the log above,
  # so a crash here is readable instead of invisible.
  sleep 1
  if onyx_pid_alive "$_pid"; then
    onyx_log "monitor running (pid $_pid)"
  else
    wait "$_pid" 2>/dev/null
    _rc=$?
    onyx_log "FATAL: monitor exited immediately (status $_rc); its output is in this log"
    onyx_log "runtime status file: $([ -s "$TMP_PATH/module.prop" ] && echo present || echo 'missing or empty')"
    return 1
  fi
}

onyx_start_monitor
