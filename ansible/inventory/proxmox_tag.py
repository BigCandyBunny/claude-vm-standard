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
import ssl
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

NODE = os.environ.get("PROXMOX_VE_NODE", "pve")
TOKEN_FILE = Path.home() / ".config" / "pve-token"
TAG = "claude_vms"
# The LAN's first three octets: a fact about the control node, not the repo,
# which is public. Shared with proxmox-estate, which reads the same file.
PREFIX_FILE = Path.home() / ".config" / "lan-prefix"
_THREE_OCTETS = re.compile(r"\d{1,3}\.\d{1,3}\.\d{1,3}")
ANSIBLE_USER = "leif"
# Linux guests that are NOT part of the VM standard: no shell/devtools
# provisioning, no verify, no monthly patching. vm-326 runs Omarchy, a desktop
# distro with its own update flow (2026-09-25).
EXCLUDED_VMIDS = frozenset({326})

# Standard library only, deliberately. The shebang is `#!/usr/bin/env python3`,
# so the interpreter is whichever python3 PATH resolves first — and this Mac has
# six. `requests` is installed under some of them and not others, which on
# 2026-08-01 made the launchd patch run parse zero hosts and exit 0.

# The PVE cluster CA is self-signed and not in the system trust store. Scoped to
# our own requests rather than disabled process-wide.
_TLS = ssl.create_default_context()
_TLS.check_hostname = False
_TLS.verify_mode = ssl.CERT_NONE


def endpoint() -> str:
    """PROXMOX_VE_ENDPOINT, else the single PVE node at octet 11 under the prefix."""
    return os.environ.get("PROXMOX_VE_ENDPOINT") or f"https://{lan_prefix()}.11:8006"


def lan_prefix() -> str:
    """The first three octets: LAN_PREFIX (load_env exports it), else PREFIX_FILE.

    No fallback. A guessed prefix would hand Ansible addresses nobody answers on,
    or someone else's — and an inventory that cannot resolve must exit non-zero,
    never print an empty or wrong fleet (2026-08-01).
    """
    value = os.environ.get("LAN_PREFIX", "").strip()
    if not value:
        try:
            value = PREFIX_FILE.read_text().strip()
        except FileNotFoundError:
            value = ""
    if not _THREE_OCTETS.fullmatch(value):
        raise SystemExit(
            f"no usable LAN prefix ({value!r}): write exactly three octets to "
            f"{PREFIX_FILE}, or set LAN_PREFIX"
        )
    return value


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
    return f"{lan_prefix()}.{vmid % 100}"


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


def environment_of(vmid: int) -> str:
    """Class from the VMID range: 2xx/3xx prod, 4xx dvlp.

    Deliberately not from the description prefix — descriptions rot. 420 and 421
    still read `temp-nfs-ubuntu206`, inherited from template 8001 and never
    updated. The leading digit is structural, and `ai` was renumbered 425 -> 225
    on 2026-08-01 precisely so this would be true of it.

    Anything unrecognised returns "other" rather than defaulting to dvlp: the
    dvlp group is the one that gets rebooted unattended, so an unknown VMID must
    fall outside it, not into it.
    """
    if 200 <= vmid < 400:
        return "prod"
    if 400 <= vmid < 500:
        return "dvlp"
    return "other"


def linux_guests(vms: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Running, non-template, Linux guests — everything apt can be run against.

    Stopped guests are excluded: they cannot be patched, and listing them makes
    every run report unreachable hosts, which trains people to ignore the output.
    """
    return [
        vm
        for vm in vms
        if vm.get("ostype") == "l26"
        and vm.get("vmid") not in EXCLUDED_VMIDS
        and not vm.get("template")
        and vm.get("status", "running") == "running"
    ]


def build_inventory(
    addresses: dict[int, str],
    claude_vmids: set[int] | None = None,
    linux_vmids: set[int] | None = None,
    addresses_all: dict[int, str] | None = None,
) -> dict[str, Any]:
    """Shape the result into Ansible's dynamic-inventory script schema.

    Host names stay `vm-<VMID>`, matching what the playbooks and their `--limit`
    invocations already use.

    Groups:
      claude_vms  carries the Claude standard (tag-derived)
      linux_vms   every running Linux guest — what the monthly update targets
      prod/dvlp   class, from the VMID range; the update playbook reboots only
                  dvlp unattended
    """
    claude_vmids = {
        int(v) for v in (claude_vmids if claude_vmids is not None else addresses)
    }
    all_addr = dict(addresses_all if addresses_all is not None else addresses)
    all_addr.update(addresses)
    linux_vmids = {
        int(v) for v in (linux_vmids if linux_vmids is not None else claude_vmids)
    }

    def name(vmid: int) -> str:
        return f"vm-{vmid}"

    def group(vmids: set[int]) -> dict[str, Any]:
        return {"hosts": [name(v) for v in sorted(vmids)]}

    inventory: dict[str, Any] = {
        TAG: {
            **group(claude_vmids),
            "vars": {"ansible_python_interpreter": "/usr/bin/python3"},
        },
        "linux_vms": {
            **group(linux_vmids),
            "vars": {"ansible_python_interpreter": "/usr/bin/python3"},
        },
    }
    for env in ("prod", "dvlp"):
        inventory[env] = group({v for v in linux_vmids if environment_of(v) == env})

    inventory["_meta"] = {
        "hostvars": {
            name(vmid): {"ansible_host": all_addr[vmid], "ansible_user": ANSIBLE_USER}
            for vmid in sorted(claude_vmids | linux_vmids)
            if vmid in all_addr
        }
    }
    return inventory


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
    request = urllib.request.Request(
        f"{endpoint().rstrip('/')}/api2/json{path}",
        headers={"Authorization": f"PVEAPIToken={_token()}"},
    )
    try:
        with urllib.request.urlopen(request, timeout=15, context=_TLS) as response:
            return json.load(response)["data"]
    except urllib.error.HTTPError as exc:
        # urlopen raises on 4xx/5xx, so this is the raise_for_status equivalent.
        # 401 here means the token is wrong or its ACL was changed; say which
        # request failed, or the caller only sees "no hosts matched".
        raise SystemExit(
            f"PVE API {exc.code} on {path}: {exc.reason}. "
            f"Check the token in {TOKEN_FILE} and its permissions."
        ) from exc
    except urllib.error.URLError as exc:
        raise SystemExit(f"cannot reach {endpoint()}: {exc.reason}") from exc


def fetch_inventory() -> dict[str, Any]:
    guests = _get(f"/nodes/{NODE}/qemu")
    tagged = hosts_with_tag(guests, TAG)

    # The list endpoint carries status and tags but NOT ostype — that lives only
    # in the per-VM config. Enrich before classifying, or linux_guests() filters
    # on a key that is never present and every group comes back empty.
    configs = {
        vm["vmid"]: _get(f"/nodes/{NODE}/qemu/{vm['vmid']}/config")
        for vm in guests
        if not vm.get("template")
    }
    enriched = [{**vm, **configs.get(vm["vmid"], {})} for vm in guests]
    linux = linux_guests(enriched)
    if not tagged:
        # An empty group is almost certainly a broken credential or a lost tag,
        # not an empty fleet. Say so on stderr rather than deploying to nothing.
        print(
            f"warning: no guest on {NODE} carries the '{TAG}' tag — "
            "check the token's permissions and that the tags still exist.",
            file=sys.stderr,
        )
    wanted = {vm["vmid"] for vm in tagged} | {vm["vmid"] for vm in linux}
    addresses = {
        vmid: address_for(vmid, configs.get(vmid, {})) for vmid in sorted(wanted)
    }
    return build_inventory(
        {v: a for v, a in addresses.items() if v in {vm["vmid"] for vm in tagged}},
        claude_vmids={vm["vmid"] for vm in tagged},
        linux_vmids={vm["vmid"] for vm in linux},
        addresses_all=addresses,
    )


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
