#!/usr/bin/env python3
"""The half of the isolation check that runs on the machine being asked.

scripts/vm_isolation.py sends this file over ssh on stdin, so nothing is
installed, and it prints one JSON document:

    python3 - keys                     the private keys held, the logins accepted
    python3 - net                      listening ports, addresses, router, Tailscale SSH
    python3 - reach '[["addr", 22]]'   which of these answer from here
    python3 - pve                      on the Proxmox node: the firewall's cover

It reports; it does not judge. Standard library only, and read-only.

Author: Leif Naess
"""

from __future__ import annotations

import ipaddress
import json
import os
import pwd
import re
import shutil
import socket
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit

TAILNET = (
    ipaddress.ip_network("100.64.0.0/10"),
    ipaddress.ip_network("fd7a:115c:a1e0::/48"),
)
BRIDGE = re.compile(r"docker\d|br-[0-9a-f]{12}$|veth|virbr")


def _run(*cmd: str) -> str:
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout


def _key(text: str) -> str:
    return " ".join(text.split()[:2])


def held_keys(ssh_dir: str) -> dict[str, list[str]]:
    """The public half of every private key in or below a .ssh directory.

    Read from the private file, because a .pub lying there may be anyone's. A key
    behind a passphrase falls back to its .pub, on trust; without one it is named.
    """
    held: list[str] = []
    unknown: list[str] = []
    paths = sorted(
        os.path.join(top, name) for top, _, names in os.walk(ssh_dir) for name in names
    )
    for path in paths:
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as f:
            if b"PRIVATE KEY-----" not in f.readline():
                continue
        got = subprocess.run(
            ["ssh-keygen", "-y", "-P", "", "-f", path],
            capture_output=True,
            text=True,
            check=False,
        )
        if got.returncode == 0:
            held.append(_key(got.stdout))
        elif os.path.isfile(path + ".pub"):
            with open(path + ".pub") as f:
                held.append(_key(f.read()))
        else:
            unknown.append(path)
    return {"held": held, "unknown": unknown}


def authorized_lines(ssh_dir: str) -> list[str]:
    """Every entry in the two files sshd reads by default."""
    lines: list[str] = []
    for name in ("authorized_keys", "authorized_keys2"):
        path = os.path.join(ssh_dir, name)
        if os.path.isfile(path):
            with open(path, errors="replace") as f:
                lines += [s for s in map(str.strip, f) if s and not s.startswith("#")]
    return lines


def keys() -> dict:
    """Both of the above for every account: all of them as root, else our own."""
    me = os.geteuid()
    out: dict = {"held": [], "unknown": [], "accepts": [], "root": me == 0}
    seen: set[str] = set()
    for user in pwd.getpwall():
        ssh_dir = os.path.join(user.pw_dir, ".ssh")
        if (me != 0 and user.pw_uid != me) or ssh_dir in seen:
            continue
        seen.add(ssh_dir)
        got = held_keys(ssh_dir)
        out["held"] += got["held"]
        out["unknown"] += got["unknown"]
        out["accepts"] += [[user.pw_name, line] for line in authorized_lines(ssh_dir)]
    return out


def tailscale_ports(status: str) -> set[int]:
    """The ports tailscaled opens for its own traffic, from `tailscale status --json`."""
    urls = json.loads(status)["Self"].get("PeerAPIURL") or []
    return {port for url in urls if (port := urlsplit(url).port)}


def listening_ports(
    ss_output: str, own: set[int] | frozenset[int] = frozenset()
) -> list[int]:
    """TCP ports bound to anything but loopback, from `ss -Htln`, less `own`."""
    ports = set()
    for line in ss_output.splitlines():
        host, _, port = line.split()[3].rpartition(":")
        host = host.split("%")[0].strip("[]").removeprefix("::ffff:")
        if host == "*" or not ipaddress.ip_address(host).is_loopback:
            ports.add(int(port))
    return sorted(ports - own)


def addresses(addr_json: list[dict]) -> dict[str, list[str]]:
    """Global addresses, on the tailnet and on every other card.

    Except the container bridges: no other machine has a route to those.
    """
    out: dict[str, list[str]] = {"lan": [], "tailnet": []}
    for dev in addr_json:
        for info in dev.get("addr_info", []):
            if info.get("scope") != "global":
                continue
            addr = ipaddress.ip_address(info["local"])
            if any(addr in net for net in TAILNET):
                out["tailnet"].append(str(addr))
            elif not BRIDGE.match(dev["ifname"]):
                out["lan"].append(str(addr))
    return out


def net() -> dict:
    run_ssh, own = None, set()
    has_tailscale = shutil.which("tailscale") is not None
    if has_tailscale:
        try:
            run_ssh = json.loads(_run("tailscale", "debug", "prefs")).get("RunSSH")
            own = tailscale_ports(_run("tailscale", "status", "--json"))
        except subprocess.CalledProcessError:
            pass  # tailscaled is down; run_ssh stays None, and the judge says so
    routes = json.loads(_run("ip", "-j", "route", "show", "default"))
    return {
        "router": routes[0].get("gateway") if routes else None,
        "ports": listening_ports(_run("ss", "-Htln"), own),
        **addresses(json.loads(_run("ip", "-j", "addr"))),
        "run_ssh": run_ssh,
        "has_tailscale": has_tailscale,
    }


def _answer(addr: str, port: int, timeout: float) -> str:
    try:
        socket.create_connection((addr, port), timeout).close()
    except ConnectionRefusedError:
        return "refused"
    except OSError:
        return "silent"
    return "open"


def reach(targets: list[list], timeout: float = 3.0) -> list[list]:
    """Three seconds is two SYNs, so one lost packet does not read as closed."""
    with ThreadPoolExecutor(64) as pool:
        got = pool.map(lambda t: _answer(t[0], t[1], timeout), targets)
        return [[addr, port, answer] for (addr, port), answer in zip(targets, got)]


def firewalled_nics(config: dict) -> dict[str, bool]:
    return {
        k: "firewall=1" in v.split(",")
        for k, v in config.items()
        if re.fullmatch(r"net\d+", k)
    }


def _pvesh(path: str, *args: str) -> list | dict:
    return json.loads(_run("pvesh", "get", path, *args, "--output-format", "json"))


def pve() -> dict:
    guests = []
    for g in _pvesh("/cluster/resources", "--type", "vm"):
        if g["status"] != "running":
            continue
        base = f"/nodes/{g['node']}/{g['type']}/{g['vmid']}"
        guests.append(
            {
                "vmid": g["vmid"],
                "name": g["name"],
                "options": _pvesh(f"{base}/firewall/options"),
                "nics": firewalled_nics(_pvesh(f"{base}/config")),
            }
        )
    return {
        "service": _run("pve-firewall", "status").removeprefix("Status:").strip(),
        "cluster": _pvesh("/cluster/firewall/options"),
        "guests": guests,
    }


def main(argv: list[str]) -> int:
    mode = argv[0] if argv else ""
    if mode == "reach":
        doc = reach(json.loads(argv[1]))
    else:
        doc = {"keys": keys, "net": net, "pve": pve}[mode]()
    print(json.dumps(doc))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
