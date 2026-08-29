"""Structural tests for update.yml's package-manager branching.

update.yml targets `linux_vms`, which is *every* running Linux guest — not the
`claude_vms` tag. On 2026-08-29 vm-326 (omarchy, 192.0.2.26) joined that group:
an Arch box in an otherwise Ubuntu fleet. The playbook called
`ansible.builtin.apt` unconditionally, so the monthly run could only ever error
on it.

The task graph is the artifact under test. Running the play for real needs a
fleet, so these assert against the YAML the control node actually executes —
which is why they load update.yml itself rather than a copy of its shape.
"""

import yaml
from pathlib import Path

import pytest

PLAYBOOK = Path(__file__).resolve().parents[1] / "update.yml"

APT = "ansible.builtin.apt"
PACMAN = "community.general.pacman"


def walk(tasks, inherited=()):
    """Yield (task, conditions) for every task, carrying enclosing block `when`s."""
    for task in tasks or []:
        if not isinstance(task, dict):
            continue
        here = list(inherited)
        if "when" in task:
            w = task["when"]
            here += w if isinstance(w, list) else [w]
        nested = False
        for key in ("block", "rescue", "always"):
            if key in task:
                nested = True
                yield from walk(task[key], here)
        if not nested:
            yield task, here


@pytest.fixture(scope="module")
def update_tasks():
    plays = yaml.safe_load(PLAYBOOK.read_text())
    play = next(p for p in plays if p.get("hosts") == "linux_vms" and "tasks" in p)
    return list(walk(play["tasks"]))


def guarded_by(conditions, fact_value):
    return any(fact_value in str(c) for c in conditions)


class TestPackageManagerBranching:
    def test_every_apt_task_is_guarded_to_debian(self, update_tasks):
        """An unguarded apt task cannot do anything but fail on Arch."""
        unguarded = [
            t.get("name", "<unnamed>")
            for t, conds in update_tasks
            if APT in t and not guarded_by(conds, "Debian")
        ]
        assert not unguarded, f"apt tasks with no Debian guard: {unguarded}"

    def test_an_arch_branch_exists_and_is_guarded(self, update_tasks):
        """Guarding apt alone would leave Arch hosts silently unpatched."""
        arch = [t for t, conds in update_tasks if PACMAN in t and guarded_by(conds, "Archlinux")]
        assert arch, "no Archlinux-guarded pacman task in update.yml"

    def test_arch_branch_refreshes_and_upgrades(self, update_tasks):
        """Both halves, or the box drifts while reporting success."""
        pac = [t[PACMAN] for t, _ in update_tasks if PACMAN in t]
        assert any(p.get("update_cache") for p in pac), "no pacman index refresh"
        assert any(p.get("upgrade") for p in pac), "no pacman upgrade"


class TestReportingCoversBothBranches:
    def test_was_upgraded_reads_the_arch_register(self, update_tasks):
        """The silent-success case: pacman upgrades, the report says it did not.

        `was_upgraded: {{ apt_upgrade.changed | default(false) }}` is false on an
        Arch host no matter what pacman did, so a patched box is reported as
        'nothing to do' for ever.
        """
        recorders = [
            t["ansible.builtin.set_fact"]
            for t, _ in update_tasks
            if "ansible.builtin.set_fact" in t
            and "was_upgraded" in t["ansible.builtin.set_fact"]
        ]
        assert recorders, "no task records was_upgraded"
        in_block = [r["was_upgraded"] for r in recorders if "apt_upgrade" in str(r["was_upgraded"])]
        assert in_block, "was_upgraded never reads apt_upgrade"
        assert any("pacman" in str(expr) for expr in in_block), (
            "was_upgraded ignores the pacman register — an upgraded Arch host "
            f"reports as not upgraded: {in_block}"
        )
