"""Structural tests for update.yml's package-manager guards.

update.yml targets `linux_vms`, which is *every* running Linux guest — not the
`claude_vms` tag. On 2026-08-29 vm-326 (omarchy, 192.0.2.26) joined that group:
an Arch box in an otherwise Ubuntu fleet. The playbook called
`ansible.builtin.apt` unconditionally, so the monthly run could only ever error
on it. The apt tasks were guarded to Debian and an Arch branch added; vm-326 left
the standard on 2026-09-25 and the Arch branch with it. The Debian guards stay,
so a non-Debian guest is reported as errored rather than run apt against.

The task graph is the artifact under test. Running the play for real needs a
fleet, so these assert against the YAML the control node actually executes —
which is why they load update.yml itself rather than a copy of its shape.
"""

import yaml
from pathlib import Path

import pytest

PLAYBOOK = Path(__file__).resolve().parents[1] / "update.yml"

APT = "ansible.builtin.apt"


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


class TestReporting:
    def test_was_upgraded_reads_the_apt_register(self, update_tasks):
        """Without it every patched host reports 'nothing to do'."""
        recorders = [
            t["ansible.builtin.set_fact"]["was_upgraded"]
            for t, _ in update_tasks
            if "ansible.builtin.set_fact" in t
            and "was_upgraded" in t["ansible.builtin.set_fact"]
        ]
        assert recorders, "no task records was_upgraded"
        assert any("apt_upgrade" in str(r) for r in recorders), recorders


class TestNoCommunityGeneral:
    def test_no_playbook_uses_community_general(self):
        """requirements.yml dropped community.general on 2026-09-25.

        It was there only for the pacman branch that patched vm-326 (Omarchy),
        which left the standard that day. A playbook that uses the collection
        again without re-declaring it fails at run time on a fresh control node.
        """
        users = [
            p.name
            for p in PLAYBOOK.parent.glob("*.yml")
            if "community.general." in p.read_text()
        ]
        assert not users, f"playbooks using community.general: {users}"
