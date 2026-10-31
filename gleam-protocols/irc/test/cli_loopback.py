"""Exercise the real daemon and interactive client entry points locally."""

import os
import ctypes
import queue
import signal
import subprocess
import tempfile
import threading
import time
from pathlib import Path


def until(process, expected, timeout=15):
    if not hasattr(process, "output_lines"):
        process.output_lines = queue.Queue()

        def read_output():
            for line in process.stdout:
                process.output_lines.put(line)
            process.output_lines.put(None)

        threading.Thread(target=read_output, daemon=True).start()
    deadline = time.monotonic() + timeout
    lines = []
    while time.monotonic() < deadline:
        try:
            line = process.output_lines.get(timeout=max(0, deadline - time.monotonic()))
        except queue.Empty:
            break
        if line is None:
            break
        lines.append(line)
        if expected in line:
            return line
    raise AssertionError(f"Missing {expected!r}: {lines!r}")


def group_alive(pgid):
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False


def signal_group(pgid, sig):
    try:
        os.killpg(pgid, sig)
    except ProcessLookupError:
        pass


def stop(process):
    # The wrapper may exit before Erlang, so always clean its private process group.
    signal_group(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        signal_group(process.pid, signal.SIGKILL)
        process.wait(timeout=5)
    for force in (False, True):
        if force:
            signal_group(process.pid, signal.SIGKILL)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                while os.waitpid(-process.pid, os.WNOHANG)[0]:
                    pass
            except ChildProcessError:
                pass
            if not group_alive(process.pid):
                return
            time.sleep(0.05)
    raise AssertionError("CLI process group survived cleanup")


def main():
    # Linux subreaping lets this test adopt and reap launcher descendants.
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.prctl(36, 1, 0, 0, 0) != 0:
        raise OSError(ctypes.get_errno(), "Cannot enable child subreaping")
    with tempfile.TemporaryDirectory(prefix="irc-cli-") as directory:
        config = Path(directory) / "irc.toml"
        config.write_text(
            "name = 'test'\nport = 0\npassword_env = 'IRC_TEST_PASSWORD'\n"
            "[accounts]\naccount = 'IRC_TEST_PASSWORD'\n"
            "[operators]\nadmin = 'IRC_TEST_PASSWORD'\n"
        )
        env = dict(os.environ, IRC_CONFIG=str(config), IRC_TEST_PASSWORD="secret")
        daemon = subprocess.Popen(
            ["gleam", "run", "-m", "gleam_irc/ircd"],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
            start_new_session=True,
        )
        try:
            line = until(daemon, "IRC loopback listener started on 127.0.0.1:")
            port = line.strip().rsplit(":", 1)[1]
            client = subprocess.Popen(
                ["gleam", "run", "-m", "gleam_irc/ircx"],
                env=dict(
                    env,
                    IRC_HOST="127.0.0.1",
                    IRC_PORT=port,
                    IRC_NICK="cli",
                    IRC_TLS="false",
                    IRC_PASSWORD="secret",
                ),
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                bufsize=1,
                start_new_session=True,
            )
            try:
                until(client, "001 cli")
                client.stdin.write("PING cli-token\n")
                client.stdin.flush()
                until(client, "PONG cli-token")
                client.stdin.write("OPER admin secret\n")
                client.stdin.flush()
                until(client, "381 cli")
                client.stdin.write("STATS u\n")
                client.stdin.flush()
                until(client, "242 cli")
                client.stdin.write("QUIT :done\n")
                client.stdin.flush()
                assert client.wait(timeout=5) == 0
            finally:
                stop(client)
        finally:
            stop(daemon)
        print(
            "CLI loopback: TOML accounts/operators, authenticated registration, PING, OPER, STATS, QUIT and process-group cleanup passed"
        )


if __name__ == "__main__":
    main()
