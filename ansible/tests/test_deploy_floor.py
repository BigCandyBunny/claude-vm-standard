"""The deploy refuses a fleet the inventory did not resolve.

Ansible counts "no hosts matched" as success, so a deploy run without a Proxmox
credential, or under a python3 that parses the inventory script as INI (seen on
bb on 2026-10-23 with /usr/bin first on PATH), reported a clean recap and
deployed nothing. monthly-update.sh has refused fewer than 5 hosts since
2026-08-01; the deploy had no floor at all.

The floor play is lifted out of deploy-claude-standard.yml by name and run
against fixture inventories, so the test runs what the deploy runs.

Author: Leif Naess
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import yaml

PLAYBOOK = Path(__file__).resolve().parents[1] / "deploy-claude-standard.yml"
FLOOR_PLAY = "Refuse a fleet the inventory did not resolve"


def run_floor(
    tmp_path: Path, hosts: int, env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    """Run the deploy's floor play against an inventory of `hosts` claude_vms.

    Args:
        tmp_path: Where the fixture inventory and playbook are written.
        hosts: How many hosts the fixture puts in claude_vms.
        env: Extra environment for ansible-playbook.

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
        *(f"vm-{n} ansible_host=192.0.2.{n}" for n in range(hosts)),
    ]
    (tmp_path / "hosts.ini").write_text("\n".join(lines) + "\n")
    return subprocess.run(
        ["ansible-playbook", "-i", "hosts.ini", "-c", "local", "floor.yml"],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
        env={**os.environ, **(env or {})},
    )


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
