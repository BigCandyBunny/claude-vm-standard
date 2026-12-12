#!/usr/bin/env python3
"""No VM reaches the Proxmox node, nor another VM but over the links Leif approved.

The separation is made of keys, a tailnet policy, ufw and the Proxmox firewall,
each set in its own place. This asks the machines themselves whether it holds:

  keys     no VM, nor the Proxmox node, bb or the laptop, accepts a key a VM
           holds, unless that line is limited to one program (`restrict` and
           `command=`), with forwarding off or held to named loopback ports
  reach    each VM tries every port the others and the Proxmox node listen on, over
           the LAN and the tailnet, IPv4 and IPv6; only the approved links may
           answer, and they must
  Proxmox  every running guest is filtered and in the inventory, so a new VM
           without rules or without its tag is named
  Tailscale SSH is off: it ignores authorized_keys

The approved links are in ~/.config/vm-links.json on bb, not here, because the
repo is public and the list is a map of the estate:

  [{"from": "vm-1", "to": "vm-2", "port": 22, "net": "lan", "why": "…"}]

It does not see UDP, IPv6 link-local addresses, a key kept outside ~/.ssh, root's
logins on bb and the laptop (sudo needs a password there), the ports of any other
machine, what a `command=` program itself allows, or a port a container publishes
without a listener on the host. It leaves out the port tailscaled opens for its own traffic (Taildrop among
it): no policy closes that one, and it gives no login.

verify.yml runs it on bb, weekly, with the inventory on stdin. By hand:
ansible-playbook verify.yml --tags isolation

Author: Leif Naess
"""

from __future__ import annotations

import ipaddress
import json
import os
import re
import shlex
import subprocess
import sys
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import urlsplit

PROBE = Path(__file__).resolve().parents[1] / "files" / "isolation_probe.py"
LINKS = Path.home() / ".config" / "vm-links.json"
NETS = ("lan", "tailnet")
NODE = "the Proxmox node"
DNS = 53  # every VM asks its router for names
# What an option after `restrict` would hand back.
REOPENS = {"pty", "port-forwarding", "agent-forwarding", "x11-forwarding", "user-rc"}
LOOPBACK_PORT = re.compile(r"(localhost|127\.0\.0\.1|\[::1\]):\d+")
# ssh exits 255 for a refused login too; only these mean nobody is there.
AWAY = re.compile(
    r"timed out|no route to host|host is down|network is unreachable|could not resolve",
    re.IGNORECASE,
)

# One field of an authorized_keys line: quoted parts may hold spaces and \".
FIELD = re.compile(r'(?:"(?:\\.|[^"\\])*"|[^\s"])+')
OPTION = re.compile(r'(?:"(?:\\.|[^"\\])*"|[^,"])+')
KEY_TYPE = re.compile(r"(ssh|ecdsa|sk-ssh|sk-ecdsa)-[\w@.-]+")

Link = tuple[str, str, int, str]
Runner = Callable[..., object]


class Unreachable(RuntimeError):
    """Nobody is there: the machine is asleep or off. A refused login is not this."""


def parse_authorized(line: str) -> tuple[list[tuple[str, str]], str] | None:
    """([(option, value)], "type blob") of one authorized_keys line."""
    if line.lstrip().startswith("#"):
        return None
    fields = FIELD.findall(line)
    for at in (0, 1):
        if len(fields) > at + 1 and KEY_TYPE.fullmatch(fields[at]):
            options = []
            for option in OPTION.findall(fields[0]) if at else []:
                name, _, value = option.partition("=")
                options.append((name.lower(), value[1:-1]))
            return options, f"{fields[at]} {fields[at + 1]}"
    return None


def is_limited(options: list[tuple[str, str]]) -> bool:
    """One program and no way round it: no shell, no hop through this machine.

    Forwarding handed back after `restrict` counts as limited only when both
    directions name loopback ports: permitopen limits -L, permitlisten -R.
    """
    names = {name for name, _ in options}
    reopened = names & REOPENS
    both = {"permitopen", "permitlisten"}
    if both <= names and all(
        LOOPBACK_PORT.fullmatch(value) for name, value in options if name in both
    ):
        reopened -= {"port-forwarding"}
    return {"restrict", "command"} <= names and not reopened


def load_links(text: str, hosts: list[str]) -> list[Link]:
    """The approved links; ValueError if one is malformed or names no VM."""
    doc = json.loads(text)
    if not isinstance(doc, list):
        raise ValueError("it must be a list of links")
    links = []
    for item in doc:
        try:
            link = (item["from"], item["to"], item["port"], item["net"])
        except (KeyError, TypeError) as e:
            raise ValueError(f"a link lacks {e}: {item}") from None
        if link[0] == link[1]:
            raise ValueError(f"a link from a VM to itself: {item}")
        for name in link[:2]:
            if name not in hosts:
                raise ValueError(f"{name} is not in claude_vms: {item}")
        if type(link[2]) is not int or link[3] not in NETS:
            raise ValueError(f"port must be a number and net one of {NETS}: {item}")
        links.append(link)
    return links


def key_findings(
    vm_keys: dict[str, dict], accepted: dict[str, list[list[str]]]
) -> list[str]:
    out = [
        f"{vm}: cannot tell which public key belongs to {path}, so nothing was compared with it"
        for vm, got in vm_keys.items()
        for path in got["unknown"]
    ]
    for machine, entries in accepted.items():
        for user, line in entries:
            parsed = parse_authorized(line)
            if parsed is None:
                continue
            options, key = parsed
            if is_limited(options):
                continue
            out += [
                f"{machine}: {user} accepts a login with {vm}'s key"
                for vm, got in vm_keys.items()
                if vm != machine and key in got["held"]
            ]
    return out


def blind_findings(
    keys: dict[str, dict], nets: dict[str, dict], vms: list[str]
) -> list[str]:
    """Answers that cannot be true: bb has just logged in there, with a key, over ssh.

    An empty answer would otherwise read as a well closed machine. `keys` holds
    every machine asked over ssh; only the VMs must have answered as root.
    """
    out = []
    for name, got in keys.items():
        if name in vms and not got["root"]:
            out.append(
                f"{name}: the probe did not run as root, so it read one account only"
            )
        if not got["accepts"]:
            out.append(f"{name}: lists no login key at all, though bb just used one")
    for vm, net in nets.items():
        if 22 not in net["ports"]:
            out.append(f"{vm}: does not list port 22 as open, though bb just used it")
    return out


def targets_for(source: str, nets: dict[str, dict], links: list[Link]) -> list[list]:
    """What one VM tries: its own router, then every other machine's every port."""
    router = nets[source]["router"]
    out: list[list] = [[router, DNS]] if router else []
    for vm, net in nets.items():
        if vm == source:
            continue
        approved = {p for a, b, p, _ in links if (a, b) == (source, vm)}
        ports = sorted({22, *net["ports"], *approved})
        out += [[a, p] for a in [*net["lan"], *net["tailnet"]] for p in ports]
    return out


def network_findings(
    nets: dict[str, dict],
    reached: dict[str, list[list]],
    links: list[Link],
) -> list[str]:
    out = []
    for vm, net in nets.items():
        if not net["lan"]:
            out.append(f"{vm}: no LAN address was found, so nobody tried to reach it")
        if net["run_ssh"]:
            out.append(
                f"{vm}: Tailscale SSH is on; it ignores authorized_keys. "
                "sudo tailscale set --ssh=false"
            )
        elif net["run_ssh"] is None and net["tailnet"]:
            out.append(
                f"{vm}: is on the tailnet, but its Tailscale SSH setting is unknown"
            )

    for source, rows in reached.items():
        answers = {(a, p) for a, p, answer in rows if answer != "silent"}
        # Without this, a VM with no network at all would pass as well isolated.
        online = (nets[source]["router"], DNS) in answers
        if not online:
            out.append(
                f"{source}: cannot reach even its own router, so its silence "
                "about the others proves nothing"
            )
        for vm, net in nets.items():
            if vm == source:
                continue
            for kind in NETS:
                got: dict[int, set[str]] = {}
                for addr, port in answers:
                    if addr in net[kind]:
                        family = f"IPv{ipaddress.ip_address(addr).version}"
                        got.setdefault(port, set()).add(family)
                approved = {
                    p for *pair, p, n in links if (*pair, n) == (source, vm, kind)
                }
                out += [
                    f"{vm}: answers {source} on port {port} over the {kind} "
                    f"({', '.join(sorted(got[port]))})"
                    for port in sorted(set(got) - approved)
                ]
                if online:
                    out += [
                        f"{vm}: does not answer {source} on port {port} over the {kind}, "
                        "which is an approved link: it is broken, or the list is out of date"
                        for port in sorted(approved - set(got))
                    ]
    return out


def pve_findings(doc: dict) -> list[str]:
    out = []
    if doc["service"] != "enabled/running":
        out.append(f"the Proxmox firewall: its service is {doc['service']}")
    if doc["cluster"].get("enable") != 1:
        out.append("the Proxmox firewall: it is switched off for the whole cluster")
    if not doc["guests"]:
        out.append("the Proxmox firewall: the node lists no running guest to check")
    for g in doc["guests"]:
        who = f"vm-{g['vmid']} ({g['name']})"
        if g["options"].get("enable") != 1:
            out.append(
                f"{who}: has no firewall rules switched on; "
                f"it needs /etc/pve/firewall/{g['vmid']}.fw"
            )
        elif g["options"].get("policy_in") == "ACCEPT":
            out.append(f"{who}: its firewall lets everything in that no rule stops")
        bare = [nic for nic, on in g["nics"].items() if not on]
        if bare:
            out.append(
                f"{who}: {', '.join(bare)} lacks firewall=1, so no rule applies to it"
            )
    return out


def check(
    hosts: dict[str, dict],
    author_hosts: dict[str, dict],
    links_text: str,
    endpoint: str,
    run: Runner,
) -> tuple[list[str], list[str], str]:
    """(findings, notes, what was tried). ValueError when there is nothing to ask."""
    if len(hosts) < 2:
        raise ValueError(f"the inventory has {len(hosts)} VM(s); it takes at least two")
    url = urlsplit(endpoint)
    if not url.hostname:
        raise ValueError("PROXMOX_VE_ENDPOINT names no host; is .env loaded?")
    links = load_links(links_text, list(hosts))

    errors: list[str] = []
    notes: list[str] = []
    where = {
        name: f"{h['user']}@{h['addr']}"
        for name, h in {**hosts, **author_hosts}.items()
    }

    def ask(name: str, target: str, mode: str, arg: list | None = None) -> object:
        try:
            return run(target, mode, arg)
        except Unreachable as e:
            if name in author_hosts:
                notes.append(
                    f"{name}: not reachable now, so its logins were not checked"
                )
                return None
            reason = e
        except Exception as e:  # noqa: BLE001 — every failure must become a finding
            reason = e
        line = f"{name}: could not be checked: {reason}"
        if line not in errors:
            errors.append(line)
        return None

    def ask_all(names: list[str], mode: str, args: dict | None = None) -> dict:
        with ThreadPoolExecutor(8) as pool:
            got = pool.map(
                lambda n: ask(n, where[n], mode, args[n] if args else None), names
            )
            return {n: doc for n, doc in zip(names, got) if doc is not None}

    keys = ask_all([*hosts, *author_hosts], "keys")
    node = f"root@{url.hostname}"
    for name, target in (("this machine", "local"), (NODE, node)):
        got = ask(name, target, "keys")
        if got is not None:
            keys[name] = got
    vm_keys = {n: k for n, k in keys.items() if n in hosts}
    over_ssh = {n: k for n, k in keys.items() if n != "this machine"}
    nets = ask_all(list(hosts), "net")
    # The node is a target only: what it reaches is not asked.
    node_net = ask(NODE, node, "net")
    machines = {**nets, NODE: node_net} if isinstance(node_net, dict) else nets
    targets = {n: targets_for(n, machines, links) for n in nets}
    reached = ask_all(list(nets), "reach", targets)
    pve = ask("the Proxmox firewall", node, "pve")

    if not author_hosts:
        errors.append(
            "author_hosts: the inventory names none, so no laptop's logins were checked"
        )
    notes += [
        f"{vm}: Tailscale is installed but has no address, so its tailnet side was not tried"
        for vm, net in machines.items()
        if net["has_tailscale"] and not net["tailnet"]
    ]
    findings = [
        *errors,
        *blind_findings(over_ssh, machines, list(hosts)),
        *key_findings(vm_keys, {n: k["accepts"] for n, k in keys.items()}),
        *network_findings(machines, reached, links),
    ]
    if isinstance(pve, dict):
        findings += pve_findings(pve)
        findings += [
            f"vm-{g['vmid']} ({g['name']}): runs outside claude_vms, so its logins "
            "and ports were not checked"
            for g in pve["guests"]
            if f"vm-{g['vmid']}" not in hosts
        ]
    controls = sum(1 for net in nets.values() if net["router"])
    tried = sum(map(len, targets.values())) - controls
    summary = (
        f"{len(nets)} VMs asked, {tried} connections tried to each other and the node, "
        f"{len(links)} approved links"
    )
    return findings, notes, summary


def ssh_runner(sudo: set[str]) -> Runner:
    """Runs the probe on a target over ssh, as root where the target is in sudo."""
    probe = PROBE.read_text()

    def run(where: str, mode: str, arg: list | None = None) -> object:
        tail = [mode] + ([json.dumps(arg)] if arg is not None else [])
        if where == "local":
            cmd = [sys.executable, "-", *tail]
        else:
            remote = ["sudo", "-n"] if where in sudo else []
            cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
            if key := os.environ.get("ANSIBLE_PRIVATE_KEY_FILE"):
                cmd += ["-i", os.path.expanduser(key)]
            cmd += [where, shlex.join([*remote, "python3", "-", *tail])]
        done = subprocess.run(
            cmd, input=probe, capture_output=True, text=True, timeout=180, check=False
        )
        if done.returncode != 0:
            last = (done.stderr.strip().splitlines() or ["no message"])[-1]
            away = done.returncode == 255 and AWAY.search(last)
            error = Unreachable if away else RuntimeError
            raise error(f"{last} (exit {done.returncode})")
        return json.loads(done.stdout)

    return run


def main() -> int:
    links = Path(os.environ.get("VM_ISOLATION_LINKS") or LINKS)
    try:
        doc = json.load(sys.stdin)
        hosts = doc["claude_vms"]
        findings, notes, summary = check(
            hosts,
            doc["author_hosts"],
            links.read_text(),
            os.environ.get("PROXMOX_VE_ENDPOINT", ""),
            ssh_runner({f"{h['user']}@{h['addr']}" for h in hosts.values()}),
        )
    except (OSError, ValueError) as e:
        print(f"FAIL  nothing was checked ({links}): {e}")
        return 1
    for note in notes:
        print(f"note  {note}")
    for finding in findings:
        print(f"FAIL  {finding}")
    print(f"{'FAIL' if findings else 'ok'}  {summary}")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
