"""The deploy refuses a fleet the inventory did not resolve.

Ansible counts "no hosts matched" as success, so a deploy run without a Proxmox
credential, or under a python3 that parses the inventory script as INI (seen on
bb on 2026-10-23 with /usr/bin first on PATH), reported a clean recap and
deployed nothing. monthly-update.sh has refused fewer than 5 hosts since
2026-08-01; the deploy had no floor at all.

The floor play is lifted out of deploy-claude-standard.yml by name and run
against fixture inventories, so the test runs what the deploy runs.

The same play refuses an inventory that disagrees with host_contract.json, the
watchdog's host list (2026-12-08): a VM tagged claude_vms and missing from the
contract would otherwise be deployed to and never watched.

Author: Leif Naess
"""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import yaml

PLAYBOOK = Path(__file__).resolve().parents[1] / "deploy-claude-standard.yml"
SCRIPTS = PLAYBOOK.parent / "scripts"
FLOOR_PLAY = "Refuse a fleet the inventory did not resolve"


def run_floor(
    tmp_path: Path,
    hosts: int,
    env: dict[str, str] | None = None,
    contract: dict[str, object] | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run the deploy's floor play against an inventory of `hosts` claude_vms.

    Args:
        tmp_path: Where the fixture inventory and playbook are written.
        hosts: How many hosts the fixture puts in claude_vms, vm-1 at .1 on.
        env: Extra environment for ansible-playbook.
        contract: The host contract to compare with; by default one that names
            exactly the fixture's hosts.

    Returns:
        The finished ansible-playbook run.

    Author: Leif Naess
    """
    plays = yaml.safe_load(PLAYBOOK.read_text())
    by_name = {p.get("name"): p for p in plays}
    assert FLOOR_PLAY in by_name, f"deploy-claude-standard.yml lost: {FLOOR_PLAY}"
    (tmp_path / "floor.yml").write_text(yaml.safe_dump([by_name[FLOOR_PLAY]]))
    lines = [
        "[claude_vms]",
        *(f"vm-{n} ansible_host=192.0.2.{n}" for n in range(1, hosts + 1)),
    ]
    (tmp_path / "hosts.ini").write_text("\n".join(lines) + "\n")
    if contract is None:
        contract = {"hosts": {f"vm-{n}": _host(n) for n in range(1, hosts + 1)}}
    (tmp_path / "contract.json").write_text(json.dumps(contract))
    return subprocess.run(
        [
            "ansible-playbook",
            "-i",
            "hosts.ini",
            "-c",
            "local",
            "-e",
            f"host_contract_script={SCRIPTS / 'host_contract.py'}",
            "-e",
            f"host_contract_file={tmp_path / 'contract.json'}",
            "floor.yml",
        ],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
        env={**os.environ, **(env or {})},
    )


def _host(octet: int) -> dict[str, object]:
    return {"octet": octet, "user": "leif", "reason": "fixture"}


def test_the_floor_is_the_first_play() -> None:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    assert plays[0]["name"] == FLOOR_PLAY
    assert plays[0]["hosts"] == "localhost"


def test_an_empty_fleet_is_refused(tmp_path: Path) -> None:
    proc = run_floor(tmp_path, 0)
    assert proc.returncode != 0, proc.stdout
    assert "resolved 0" in proc.stdout, proc.stdout


def test_four_hosts_are_refused(tmp_path: Path) -> None:
    proc = run_floor(tmp_path, 4)
    assert proc.returncode != 0, proc.stdout
    assert "resolved 4" in proc.stdout, proc.stdout


def test_five_hosts_pass(tmp_path: Path) -> None:
    proc = run_floor(tmp_path, 5)
    assert proc.returncode == 0, proc.stdout + proc.stderr


def test_the_floor_reads_fleet_min_hosts(tmp_path: Path) -> None:
    proc = run_floor(tmp_path, 2, {"FLEET_MIN_HOSTS": "2"})
    assert proc.returncode == 0, proc.stdout + proc.stderr


def test_a_host_the_contract_lacks_is_refused(tmp_path: Path) -> None:
    contract = {"hosts": {f"vm-{n}": _host(n) for n in range(1, 5)}}
    proc = run_floor(tmp_path, 5, contract=contract)
    assert proc.returncode != 0, proc.stdout
    assert "vm-5: in the inventory, not in the contract" in proc.stdout, proc.stdout


def test_an_octet_that_disagrees_is_refused(tmp_path: Path) -> None:
    contract = {"hosts": {f"vm-{n}": _host(n) for n in range(1, 6)}}
    contract["hosts"]["vm-3"] = _host(30)
    proc = run_floor(tmp_path, 5, contract=contract)
    assert proc.returncode != 0, proc.stdout
    assert "vm-3: the inventory says .3, the contract .30" in proc.stdout


def test_an_unreadable_contract_is_refused(tmp_path: Path) -> None:
    proc = run_floor(tmp_path, 5, contract={"hosts": {}})
    assert proc.returncode != 0, proc.stdout
    assert "host_contract" in proc.stdout, proc.stdout


def test_the_deploy_reads_the_watchdogs_own_contract() -> None:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    floor = {p.get("name"): p for p in plays}[FLOOR_PLAY]["vars"]
    assert floor["host_contract_file"].endswith("/scripts/host_contract.json")
    assert floor["host_contract_script"].endswith("/scripts/host_contract.py")
