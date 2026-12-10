#!/usr/bin/env python3
"""Build ~/.ssh/known_hosts.fleet: each machine's ed25519 key under its names.

Runs on the control node (known-hosts.yml). Reads a JSON list of
`[host, "ssh-ed25519 AAAA..."]` on stdin, where host is an address or a name,
and prints one line per machine:

    <address>,<name>.justresults.no,<name>.jrc ssh-ed25519 AAAA...

Every refusal is a failed run, never a dropped line: a machine missing from
the file fails only later, at the next push between machines, which is the
failure this file exists to prevent (vm-222 -> vm-225, 2026-12-10).

Ansible reads the keys with host_key_checking off, so the keys bb already
trusts in its own known_hosts are the anchor: a key that differs from one bb
holds for the same address or name is refused.

Stdlib only, like the inventory script: it runs under whatever python3 the
control node resolves.

Author: Leif Naess
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import socket
import subprocess
import sys
from collections.abc import Callable, Sequence
from pathlib import Path

DOMAIN = "justresults.no"
ALIAS = "jrc"
KEY_TYPE = "ssh-ed25519"
REVOKED = "@revoked"


class FleetKeyError(ValueError):
    """A machine that cannot be pinned, with the reason.

    Author: Leif Naess
    """


def _is_address(host: str) -> bool:
    try:
        ipaddress.ip_address(host)
    except ValueError:
        return False
    return True


def _qualified(host: str) -> str:
    return host if host.endswith(f".{DOMAIN}") else f"{host}.{DOMAIN}"


def _place(
    host: str, ptr: Callable[[str], str], forward: Callable[[str], str]
) -> tuple[str, str]:
    """(address, fully qualified name) of one machine, each checked by the other."""
    if _is_address(host):
        address = host
    else:
        try:
            address = forward(_qualified(host))
        except (OSError, KeyError) as e:
            raise FleetKeyError(f"{_qualified(host)} does not resolve: {e}") from e
    try:
        fqdn = ptr(address).rstrip(".").lower()
    except (OSError, KeyError) as e:
        raise FleetKeyError(f"{host}: no PTR record for {address}: {e}") from e
    short, _, domain = fqdn.partition(".")
    if domain != DOMAIN or not short:
        raise FleetKeyError(f"{host}: PTR {fqdn} is not a name in {DOMAIN}")
    if not _is_address(host) and fqdn != _qualified(host):
        raise FleetKeyError(f"{host} resolves to {address}, whose PTR is {fqdn}")
    return address, fqdn


def build(
    machines: Sequence[tuple[str, str]],
    ptr: Callable[[str], str],
    forward: Callable[[str], str],
    trusted: Callable[[str], set[str]],
) -> str:
    """The known_hosts.fleet text, one line per machine, by address.

    Args:
        machines: (address or name, "ssh-ed25519 AAAA...") per machine.
        ptr: Address to its PTR name.
        forward: Name to its address.
        trusted: Name or address to the keys bb already trusts for it.

    Returns:
        The file's text, newline-terminated.

    Raises:
        FleetKeyError: On no machines, a machine listed twice, a machine with no
            ed25519 key, one with no PTR in `DOMAIN` or whose name and address
            disagree, or a key that differs from one bb trusts for its names
            or that bb has revoked (`@revoked ssh-ed25519 AAAA...` from `trusted`).

    Author: Leif Naess
    """
    if not machines:
        raise FleetKeyError("no machines to pin")
    lines: dict[str, str] = {}
    for host, key in machines:
        if not key.startswith(f"{KEY_TYPE} ") or len(key.split()) < 2:
            raise FleetKeyError(f"{host}: no ed25519 key ({key[:20]!r})")
        address, fqdn = _place(host, ptr, forward)
        if address in lines:
            raise FleetKeyError(f"{address} ({host}) is listed twice")
        short = fqdn.partition(".")[0]
        for name in (address, fqdn, f"{short}.{ALIAS}", short):
            held = trusted(name)
            if f"{REVOKED} {key}" in held:
                raise FleetKeyError(f"{host}: bb has revoked its key for {name}")
            known = {k for k in held if k.startswith(f"{KEY_TYPE} ")}
            # silent-ok: a name bb never connected to has nothing to contradict
            if known and key not in known:
                raise FleetKeyError(
                    f"{host}: its key differs from the one bb trusts for {name}"
                )
        lines[address] = f"{address},{fqdn},{short}.{ALIAS} {key}"
    order = sorted(lines, key=ipaddress.ip_address)
    return "".join(f"{lines[a]}\n" for a in order)


def trusted_keys(known_hosts: Path) -> Callable[[str], set[str]]:
    """A lookup of the keys a known_hosts file holds for a name, hashed or not.

    Through `ssh-keygen -F`, which matches hashed entries a text search misses.
    A revoked key comes back as `@revoked ssh-ed25519 AAAA...`; a
    `@cert-authority` line is skipped, being a CA key and not a host's.

    Author: Leif Naess
    """

    def lookup(name: str) -> set[str]:
        r = subprocess.run(
            ["ssh-keygen", "-F", name, "-f", str(known_hosts)],
            capture_output=True,
            text=True,
            check=False,
        )
        # ssh-keygen -F exits 1 when the name is absent; anything else failed
        if r.returncode not in (0, 1):
            raise FleetKeyError(f"ssh-keygen -F {name} failed: {r.stderr.strip()}")
        keys: set[str] = set()
        for line in r.stdout.splitlines():
            if not line or line.startswith("#"):
                continue
            fields = line.split()
            if fields[0] == REVOKED:
                keys.add(" ".join([REVOKED, *fields[2:4]]))
            elif not fields[0].startswith("@"):  # @cert-authority signs, not a host key
                keys.add(" ".join(fields[1:3]))
        return keys

    return lookup


def _ptr(address: str) -> str:
    return socket.gethostbyaddr(address)[0]


def main(argv: Sequence[str] | None = None) -> int:
    """Read [[host, key], ...] on stdin, print the file; exit 1 with the reason.

    Author: Leif Naess
    """
    parser = argparse.ArgumentParser(description="Build ~/.ssh/known_hosts.fleet.")
    parser.add_argument(
        "--trusted",
        type=Path,
        default=Path.home() / ".ssh" / "known_hosts",
        help="the known_hosts whose keys anchor the file (bb's own)",
    )
    args = parser.parse_args(argv)
    if not args.trusted.is_file():
        print(f"{args.trusted}: no such known_hosts to anchor on", file=sys.stderr)
        return 1
    machines = [(str(h), str(k)) for h, k in json.load(sys.stdin)]
    try:
        text = build(machines, _ptr, socket.gethostbyname, trusted_keys(args.trusted))
    except FleetKeyError as e:
        print(f"fleet_known_hosts: {e}", file=sys.stderr)
        return 1
    sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
