"""Wait until every Windows host in the inventory has finished its first boot.

cloudbase-init reboots a host for the hostname change shortly after WinRM first answers, so WinRM
alone does not mean ready. Each host is polled on its own; being unreachable is normal here.
"""

import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import winrm
from winrm.exceptions import InvalidCredentialsError, WinRMOperationTimeoutError

INTERVAL = float(os.environ.get("CHECK_INTERVAL", 10))
TIMEOUT = float(os.environ.get("WINDOWS_TIMEOUT", 2700))
# Windows 11 locks an account after 10 failed logins: retry rarely, give up early
LOGIN_INTERVAL = float(os.environ.get("LOGIN_INTERVAL", 60))
LOGIN_ATTEMPTS = 4
REPORT_INTERVAL = 60
PROBE = Path(__file__).with_name("windows-ready.ps1").read_text()


def windows_hosts(inventory):
    """Address -> variables of all hosts in the windows group."""
    out = subprocess.run(
        ["ansible-inventory", "-i", inventory, "--list"], check=True, capture_output=True, text=True
    ).stdout
    data = json.loads(out)
    hosts, groups = [], ["windows"]
    while groups:
        group = data.get(groups.pop(), {})
        hosts += group.get("hosts", [])
        groups += group.get("children", [])
    return {h: data["_meta"]["hostvars"].get(h, {}) for h in sorted(set(hosts))}


def probe(host, v):
    session = winrm.Session(
        f"{v.get('ansible_winrm_scheme', 'http')}://{host}:{v.get('ansible_port', 5985)}/wsman",
        auth=(v["ansible_user"], str(v["ansible_password"])),
        transport=v.get("ansible_winrm_transport", "ntlm"),
        operation_timeout_sec=20,
        read_timeout_sec=30,
    )
    return session.run_ps(PROBE).std_out.decode(errors="replace").strip()


def watch(host, v, report):
    seen, rejected = False, 0
    while True:
        delay = INTERVAL
        try:
            state = probe(host, v)
        except InvalidCredentialsError:
            seen, rejected, delay = True, rejected + 1, LOGIN_INTERVAL
            if rejected == LOGIN_ATTEMPTS:
                return report(host, "failed", f"login as {v['ansible_user']} rejected {rejected} times")
            report(host, "waiting", "login rejected, trying again")
        except (OSError, WinRMOperationTimeoutError):  # refused, reset or timed out (requests errors are OSErrors)
            report(host, "waiting", "rebooting" if seen else "booting")
        except Exception as e:  # e.g. WinRM still starting up
            report(host, "waiting", f"{type(e).__name__}: {e}")
        else:
            seen, rejected = True, 0
            if state.startswith("READY"):
                return report(host, "ready", "ready")
            report(host, "waiting", state.removeprefix("WAIT: ") or "no answer from the check")
        time.sleep(delay)


def main():
    hosts = windows_hosts(sys.argv[1])
    if not hosts:
        return 0
    start, changed = time.monotonic(), threading.Condition()
    states = dict.fromkeys(hosts, ("waiting", "booting"))

    def log(text):
        minutes, seconds = divmod(int(time.monotonic() - start), 60)
        print(f"  [{minutes:02}:{seconds:02}] {text}", flush=True)

    def report(host, status, text):
        with changed:
            if states[host] != (status, text):
                states[host] = (status, text)
                ready = sum(s == "ready" for s, _ in states.values())
                log(f"{host:<15} {text}" + (f" ({ready}/{len(hosts)})" if status == "ready" else ""))
                changed.notify()

    print(f"Waiting for {len(hosts)} Windows hosts to finish their first boot...", flush=True)
    for host, v in hosts.items():
        threading.Thread(target=watch, args=(host, v, report), daemon=True).start()

    next_report = REPORT_INTERVAL
    with changed:
        while True:
            open_hosts = {h: text for h, (status, text) in states.items() if status != "ready"}
            if not open_hosts:
                print("All Windows hosts are ready", flush=True)
                return 0
            elapsed = time.monotonic() - start
            if elapsed >= TIMEOUT or any(s == "failed" for s, _ in states.values()):
                print("ERROR: Windows hosts not ready:", file=sys.stderr)
                for host, text in open_hosts.items():
                    print(f"  {host:<15} {text}", file=sys.stderr)
                return 1
            if elapsed >= next_report:
                log("still waiting for " + ", ".join(open_hosts))
                next_report += REPORT_INTERVAL
            changed.wait(max(0, min(next_report, TIMEOUT) - elapsed))


if __name__ == "__main__":
    sys.exit(main())
