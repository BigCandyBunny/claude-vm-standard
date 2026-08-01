#!/usr/bin/env python3
"""Ansible dynamic inventory, derived from Proxmox tags.

Replaces the hand-maintained `inventory.ini`. That file silently lied the moment
reality diverged — dropping a VM from the fleet meant remembering to edit it.
Reading the `claude_vms` tag instead makes "which machines get the standard" a
fact about the estate.

The tag is the source of truth, not OpenTofu's state. That distinction earned
itself on 2026-08-01, when `ai` was renumbered 425 -> 225 to move it into the
prod VMID range: the fleet re-resolved on the next run with no edit anywhere,
because membership is asked for rather than recorded. Reading `tofu output`
would only have swapped one file for another.

Carried over from the inventory.ini this replaces, because a tag records *what*
but not *why*:

    vm-229 (prod, .29) is deliberately untagged. Claude Code is not installed
    there and its ~/.claude was a leftover husk, so there is nothing to keep in
    step. Tag it `claude_vms` only if prod is meant to run Claude Code.

    Note 229 and 225 are both prod-class: the leading VMID digit encodes class
    (2xx prod, 4xx dvlp), which is why `ai` moved out of 4xx.

Usage:
    ./proxmox_tag.py --list          # Ansible calls this
    ./proxmox_tag.py --host <name>   # required by the protocol; _meta makes it a no-op

Credentials come from the environment, or from ~/.config/pve-token:
    export PROXMOX_VE_API_TOKEN='user@realm!tokenid=secret'
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path
from typing import Any

import requests
import urllib3

ENDPOINT = os.environ.get("PROXMOX_VE_ENDPOINT", "https://192.0.2.11:8006")
NODE = os.environ.get("PROXMOX_VE_NODE", "pve")
TOKEN_FILE = Path.home() / ".config" / "pve-token"
TAG = "claude_vms"
SUBNET = "192.0.2"
ANSIBLE_USER = "leif"

# The PVE cluster CA is self-signed and not in the system trust store.
urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)


def address_for(vmid: int, config: dict[str, Any]) -> str:
    """Resolve a VM's address.

    A static cloud-init address is a fact and is preferred. Failing that, fall
    back to the estate's convention that the VMID's last two digits are the IP's
    last octet (420 -> .20). The guest agent would be a better source, but it is
    absent on every pre-existing VM — which is why template 8003 bakes it.
    """
    ipconfig = config.get("ipconfig0", "")
    match = re.search(r"(?:^|,)ip=(\d+\.\d+\.\d+\.\d+)", ipconfig)
    if match:
        return match.group(1)

    # No usable static address: ip=dhcp, ip6-only, or no cloud-init drive at all.
    if vmid < 100:
        raise ValueError(
            f"cannot derive an address for VMID {vmid}: the convention needs a "
            "VMID whose last two digits are the host octet. Give the VM a static "
            "cloud-init address, or install the guest agent."
        )
    return f"{SUBNET}.{vmid % 100}"


def hosts_with_tag(vms: list[dict[str, Any]], tag: str) -> list[dict[str, Any]]:
    """Select guests carrying an exact tag, excluding templates.

    Proxmox joins tags with ';'. Matching on substring would let `claude_vms_old`
    or `not_claude_vms` in, so split and compare exactly.
    """
    selected = []
    for vm in vms:
        if vm.get("template"):
            continue
        tags = [t.strip() for t in (vm.get("tags") or "").split(";") if t.strip()]
        if tag in tags:
            selected.append(vm)
    return selected


def build_inventory(addresses: dict[int, str]) -> dict[str, Any]:
    """Shape the result into Ansible's dynamic-inventory script schema.

    Host names stay `vm-<VMID>`, matching what the playbooks and their `--limit`
    invocations already use.
    """
    names = {vmid: f"vm-{vmid}" for vmid in sorted(addresses)}
    return {
        TAG: {
            "hosts": [names[v] for v in sorted(addresses)],
            "vars": {"ansible_python_interpreter": "/usr/bin/python3"},
        },
        "_meta": {
            "hostvars": {
                names[vmid]: {
                    "ansible_host": addresses[vmid],
                    "ansible_user": ANSIBLE_USER,
                }
                for vmid in sorted(addresses)
            }
        },
    }


def _token() -> str:
    token = os.environ.get("PROXMOX_VE_API_TOKEN")
    if token:
        return token
    if TOKEN_FILE.exists():
        return TOKEN_FILE.read_text().strip()
    raise SystemExit(
        f"No PVE credential. Set PROXMOX_VE_API_TOKEN or write {TOKEN_FILE} "
        "containing 'user@realm!tokenid=secret'."
    )


def _get(path: str) -> Any:
    response = requests.get(
        f"{ENDPOINT.rstrip('/')}/api2/json{path}",
        headers={"Authorization": f"PVEAPIToken={_token()}"},
        verify=False,
        timeout=15,
    )
    response.raise_for_status()
    return response.json()["data"]


def fetch_inventory() -> dict[str, Any]:
    tagged = hosts_with_tag(_get(f"/nodes/{NODE}/qemu"), TAG)
    if not tagged:
        # An empty group is almost certainly a broken credential or a lost tag,
        # not an empty fleet. Say so on stderr rather than deploying to nothing.
        print(
            f"warning: no guest on {NODE} carries the '{TAG}' tag — "
            "check the token's permissions and that the tags still exist.",
            file=sys.stderr,
        )
    addresses = {
        vm["vmid"]: address_for(
            vm["vmid"], _get(f"/nodes/{NODE}/qemu/{vm['vmid']}/config")
        )
        for vm in tagged
    }
    return build_inventory(addresses)


def main(argv: list[str]) -> int:
    if "--host" in argv:
        # All host vars are served from _meta, so per-host lookups are empty.
        print(json.dumps({}))
        return 0
    if "--list" not in argv:
        print(__doc__)
        return 2
    print(json.dumps(fetch_inventory(), indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
