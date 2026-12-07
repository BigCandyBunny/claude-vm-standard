"""Structural tests for update.yml's package-manager guards.

update.yml targets `linux_vms`, which is *every* running Linux guest — not the
`claude_vms` tag. On 2026-08-29 vm-326 (omarchy, <lan>.26) joined that group:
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


SCRIPT = "ansible.builtin.script"


def _purge(update_tasks, mode):
    hits = [
        (t, conds)
        for t, conds in update_tasks
        if SCRIPT in t and f"purge-caches.sh {mode}" in str(t[SCRIPT])
    ]
    assert len(hits) == 1, f"expected one purge-caches.sh {mode} task, got {len(hits)}"
    return hits[0]


class TestCachePurges:
    """files/purge-caches.sh, added 2026-12-07 (tests/purge-caches-tests.sh)."""

    def test_uv_is_pruned_as_the_user_not_root(self, update_tasks):
        """uv's cache is the login user's; as root it would prune root's, empty."""
        task, conds = _purge(update_tasks, "uv")
        assert not task.get("become"), task
        assert guarded_by(conds, "ansible_check_mode"), conds

    def test_apt_and_journal_run_as_root_on_debian_only(self, update_tasks):
        task, conds = _purge(update_tasks, "system")
        assert task.get("become") is True, task
        assert guarded_by(conds, "Debian"), conds
        assert guarded_by(conds, "ansible_check_mode"), conds

    def test_a_failed_purge_never_lands_in_rescue(self, update_tasks):
        """A failure in the block would erase the host's patch record."""
        for mode in ("uv", "system"):
            task, _ = _purge(update_tasks, mode)
            assert task.get("failed_when") is False, (mode, task)

    def test_nothing_freed_is_not_a_change(self, update_tasks):
        """The script prints nothing on a quiet month; that must read unchanged."""
        for mode in ("uv", "system"):
            task, _ = _purge(update_tasks, mode)
            assert "stdout" in str(task.get("changed_when")), (mode, task)

    def test_a_purge_that_printed_nothing_but_failed_is_still_reported(self, update_tasks):
        """A script that dies before printing must not read as 'nothing to reclaim'."""
        recorder = next(
            t["ansible.builtin.set_fact"]["caches_freed"]
            for t, _ in update_tasks
            if "caches_freed" in t.get("ansible.builtin.set_fact", {})
        )
        assert "uv_purge.rc" in recorder and "system_purge.rc" in recorder, recorder

    def test_what_was_freed_reaches_the_summary(self):
        plays = yaml.safe_load(PLAYBOOK.read_text())
        text = PLAYBOOK.read_text()
        assert "caches_freed" in text
        report = next(p for p in plays if p.get("name") == "Report")
        summary = next(t for t in report["tasks"] if t.get("name") == "Summary")
        assert any("caches freed" in m for m in summary["ansible.builtin.debug"]["msg"])
