"""The deploy refuses a fleet the inventory did not resolve.

Ansible counts "no hosts matched" as success, so a deploy run without a Proxmox
credential, or under a python3 that parses the inventory script as INI (seen on
bb on 2026-10-23 with /usr/bin first on PATH), reported a clean recap and
deployed nothing. monthly-update.sh has refused fewer than 5 hosts since
2026-08-01; the deploy had no floor at all.

The floor play is lifted out of deploy-claude-standard.yml by name and run
against fixture inventories, so the test runs what the deploy runs.

The deploy also refuses an inventory that disagrees with host_contract.json,
the watchdog's host list (2026-12-08): a VM tagged claude_vms and missing from
the contract would otherwise be deployed to and never watched. Those tasks
live in the deploy play, delegated and run once, not in the floor play:
`--limit vm-new` filters the localhost play away too, and that is exactly how a
new VM is first deployed. The fixture plays below lift both by name.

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
DEPLOY_PLAY = "Deploy standard Claude Code config + house modules + hooks to VMs"
CONTRACT_TASKS = (
    "Compare claude_vms with the watchdog's host contract",
    "Assert the inventory and the host contract name the same hosts",
)


def _contract_play(plays: list[dict]) -> dict:
    """The deploy play cut down to its contract tasks, plus a marker task.

    Author: Leif Naess
    """
    deploy = {p.get("name"): p for p in plays}[DEPLOY_PLAY]
    tasks = {t.get("name"): t for t in deploy.get("pre_tasks", [])}
    lifted = [tasks[n] for n in CONTRACT_TASKS if n in tasks]
    keys = ("host_contract_script", "host_contract_file")
    return {
        "name": "contract",
        "hosts": "claude_vms",
        "gather_facts": False,
        "vars": {k: deploy["vars"][k] for k in keys if k in deploy["vars"]},
        "tasks": [
            *lifted,
            {"name": "marker", "ansible.builtin.debug": {"msg": "WOULD DEPLOY"}},
        ],
    }


def run_floor(
    tmp_path: Path,
    hosts: int,
    env: dict[str, str] | None = None,
    contract: dict[str, object] | None = None,
    limit: str | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run the deploy's floor play against an inventory of `hosts` claude_vms.

    Args:
        tmp_path: Where the fixture inventory and playbook are written.
        hosts: How many hosts the fixture puts in claude_vms, vm-1 at .1 on.
        env: Extra environment for ansible-playbook.
        contract: The host contract to compare with; by default one that names
            exactly the fixture's hosts.
        limit: A --limit, as a single-host deploy passes one.

    Returns:
        The finished ansible-playbook run.

    Author: Leif Naess
    """
    plays = yaml.safe_load(PLAYBOOK.read_text())
    by_name = {p.get("name"): p for p in plays}
    assert FLOOR_PLAY in by_name, f"deploy-claude-standard.yml lost: {FLOOR_PLAY}"
    fixture = [by_name[FLOOR_PLAY], _contract_play(plays)]
    (tmp_path / "floor.yml").write_text(yaml.safe_dump(fixture))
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
            *(["--limit", limit] if limit else []),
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
    assert "the contract names no host" in proc.stdout, proc.stdout


def test_a_single_host_deploy_of_a_host_the_contract_lacks_is_refused(
    tmp_path: Path,
) -> None:
    contract = {"hosts": {f"vm-{n}": _host(n) for n in range(1, 6)}}
    proc = run_floor(tmp_path, 6, contract=contract, limit="vm-6")
    assert proc.returncode != 0, proc.stdout
    assert "vm-6: in the inventory, not in the contract" in proc.stdout
    assert "WOULD DEPLOY" not in proc.stdout


def test_a_single_host_deploy_still_compares_the_whole_fleet(tmp_path: Path) -> None:
    contract = {"hosts": {f"vm-{n}": _host(n) for n in range(1, 6)}}
    proc = run_floor(tmp_path, 6, contract=contract, limit="vm-2")
    assert proc.returncode != 0, proc.stdout
    assert "vm-6: in the inventory, not in the contract" in proc.stdout


def test_a_matching_single_host_deploy_proceeds(tmp_path: Path) -> None:
    proc = run_floor(tmp_path, 5, limit="vm-2")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "WOULD DEPLOY" in proc.stdout


def test_the_contract_check_runs_once_on_the_control_node_in_the_deploy_play() -> None:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    deploy = {p.get("name"): p for p in plays}[DEPLOY_PLAY]
    first = deploy["pre_tasks"][: len(CONTRACT_TASKS)]
    assert [t["name"] for t in first] == list(CONTRACT_TASKS)
    assert all(t.get("run_once") is True for t in first)
    assert first[0].get("delegate_to") == "localhost"


def test_the_deploy_reads_the_watchdogs_own_contract() -> None:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    deploy = {p.get("name"): p for p in plays}[DEPLOY_PLAY]["vars"]
    assert deploy["host_contract_file"].endswith("/scripts/host_contract.json")
    assert deploy["host_contract_script"].endswith("/scripts/host_contract.py")
