"""Replace only the managed cloudflared process in the selected systemd unit."""

import fcntl
import os
from pathlib import Path
import select
import signal
import sys
import time


def is_connector(process, group, managed_dir):
    try:
        if process.stat().st_uid != os.getuid():
            return False
        groups = [line.split(":", 2)[-1] for line in
                  (process / "cgroup").read_text().splitlines()]
        if not any(path == group or path.startswith(group + "/") for path in groups):
            return False
        exe = (process / "exe").readlink()
        return exe.name == "cloudflared" and managed_dir in exe.parents
    except (FileNotFoundError, ProcessLookupError, PermissionError):
        return False


def connectors(group, managed_dir):
    return [process for process in Path("/proc").iterdir()
            if process.name.isdecimal() and is_connector(process, group, managed_dir)]


def restart(group, timeout):
    if not hasattr(os, "pidfd_open") or not hasattr(signal, "pidfd_send_signal"):
        sys.exit("Tunnel restart requires Linux pidfds (Python 3.9+ and Linux 5.3+)")
    managed_dir = (Path.home() / ".t3/tools/cloudflared").resolve()
    lock = Path(os.environ["XDG_RUNTIME_DIR"]) / "t3ctl-connect-restart.lock"
    with lock.open("a") as lock_file:
        try:
            fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("A T3 Connect restart is already in progress")
        matching = connectors(group, managed_dir)
        if len(matching) != 1:
            sys.exit(f"Expected one managed cloudflared process in the T3 service, found {len(matching)}")
        process = matching[0]
        fd = os.pidfd_open(int(process.name))
        try:
            if not is_connector(process, group, managed_dir):
                sys.exit("Managed connector changed before it could be signaled")
            signal.pidfd_send_signal(fd, signal.SIGTERM)
            poll = select.poll()
            poll.register(fd, select.POLLIN)
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if poll.poll(0):
                    replacement = connectors(group, managed_dir)
                    if len(replacement) == 1 and replacement[0] != process:
                        return
                time.sleep(0.25)
            sys.exit("Timed out waiting for T3 to replace cloudflared")
        finally:
            os.close(fd)


if __name__ == "__main__":
    try:
        restart(sys.argv[1], int(sys.argv[2]))
    except OSError as error:
        sys.exit(f"Managed tunnel restart: {error.strerror}")
