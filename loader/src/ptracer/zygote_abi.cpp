#include "zygote_abi.hpp"

#include <sys/wait.h>
#include <unistd.h>

#include <csignal>

#include "daemon.hpp"
#include "logging.hpp"
#include "monitor.hpp"
#include "utils.hpp"

ZygoteAbiManager::ZygoteAbiManager(AppMonitor& monitor, bool is_64bit)
    : abi_name_(is_64bit ? "64" : "32"),
      program_path_(is_64bit ? "/system/bin/app_process64" : "/system/bin/app_process32"),
      tracer_path_(is_64bit ? "./bin/zygisk-ptrace64" : "./bin/zygisk-ptrace32"),
      monitor_(monitor) {}

const Status& ZygoteAbiManager::get_status() const { return status_; }

void ZygoteAbiManager::notify_injected() {
    status_.zygote_injected = true;
    // A successful injection is proof that the *previous* zygote generation
    // was healthy. Reset the crash-loop counter so a later, genuinely faulty
    // zygote starts counting from 1 instead of inheriting the accumulated
    // count from normal fork activity (app crashes, system_server restarts,
    // hot-plug restarts, etc.) — which previously pushed the count past the
    // threshold and made `is_in_crash_loop` stop monitoring a perfectly
    // healthy device.
    counter.count = 0;
    counter.last_start_time = {.tv_sec = 0, .tv_nsec = 0};
}

void ZygoteAbiManager::set_daemon_info(std::string_view info) { status_.daemon_info = info; }

void ZygoteAbiManager::set_daemon_crashed(std::string_view error) {
    status_.daemon_running = false;
    status_.daemon_error_info = error;
}

bool ZygoteAbiManager::is_in_crash_loop() {
    struct timespec now{};
    clock_gettime(CLOCK_MONOTONIC, &now);

    // Count *consecutive attempts that did not end in a working zygote*, not
    // restarts inside a time window. The old windowed counter could never trip
    // on the failure that matters here: when injection keeps failing, each
    // zygote respawn takes longer than the window, the count resets, and the
    // device stays on the boot screen forever. `zygote_injected` is the only
    // success signal (notify_injected sets it and zeroes the counter), so an
    // attempt that starts while it is clear is a retry after a failure.
    if (status_.zygote_injected) {
        // The previous attempt produced a working zygote; this is a new
        // generation (system_server restart, hot-plug) and starts a new series.
        counter.count = 1;
    } else {
        counter.count++;
    }
    counter.last_start_time = now;

    if (counter.count > ZygoteAbiManager::CRASH_LOOP_RETRY_COUNT) {
        LOGE("giving up after %d injection attempts with no working zygote; "
             "leaving zygote un-injected so the device can finish booting",
             counter.count - 1);
        return true;
    }
    return false;
}

bool ZygoteAbiManager::ensure_daemon_created() {
    // Only clear the injection flag when starting a brand-new zygote
    // generation (i.e. first time, or after the daemon died and is being
    // re-created). Clearing it unconditionally on every call previously
    // destroyed the `is_in_crash_loop` signal: a successful injection set
    // the flag, then the next `check_and_prepare_injection` call cleared
    // it before `is_in_crash_loop` could see it, so the crash counter
    // never incremented even during a real crash loop.
    if (status_.daemon_pid == -1) {
        status_.zygote_injected = false;
        auto pid = fork();
        if (pid < 0) {
            PLOGE("create daemon (abi=%s)", abi_name_);
            return false;
        }
        if (pid == 0) {
            std::string daemon_name = "./bin/zygiskd";
            daemon_name += abi_name_;
            execl(
                daemon_name.c_str(),
                daemon_name.c_str(),
                "--workdir",
                zygiskd::GetTmpPath().c_str(),
                nullptr
            );
            PLOGE("exec daemon %s", daemon_name.c_str());
            exit(1);
        }
        status_.supported = true;
        status_.daemon_pid = pid;
        status_.daemon_running = true;
    }
    return status_.daemon_running;
}

const char* ZygoteAbiManager::check_and_prepare_injection() {
    if (is_in_crash_loop()) {
        monitor_.request_stop("zygote crashed");
        return nullptr;
    }
    if (!ensure_daemon_created()) {
        monitor_.request_stop("daemon not running");
        return nullptr;
    }
    return tracer_path_;
}

bool ZygoteAbiManager::handle_daemon_exit_if_match(int pid, int process_status) {
    if (status_.supported && pid == status_.daemon_pid) {
        auto status_str = parse_status(process_status);
        LOGW("ZygoteAbiManager: daemon%s (pid %d) exited: %s", abi_name_, pid, status_str.c_str());
        status_.daemon_running = false;
        // Reset daemon_pid so a future ensure_daemon_created() can fork a
        // replacement instead of treating the dead PID as still alive.
        status_.daemon_pid = -1;
        if (status_.daemon_error_info.empty()) {
            status_.daemon_error_info = status_str;
        }
        monitor_.update_status();
        return true;
    }
    return false;
}
