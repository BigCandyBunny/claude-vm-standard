"""Structural tests for claude-update.yml: each VM updates Claude Code itself.

Until 2026-09-25 the fleet was updated by one launchd firing a week on bb,
which needed bb awake, the Proxmox API up and ansible to resolve. On 2026-09-21
04:30 the Proxmox API was unreachable, the inventory resolved 0 hosts, the job
refused, and the next attempt was a week away -- the fleet fell 12 releases
behind upstream. The playbook now installs a crontab entry on every VM, so an
update needs nothing but the VM itself and a VM that was down catches up hours
later, not a week later.

The task graph is the artifact under test, loaded from the real YAML.
"""

from pathlib import Path

import pytest
import yaml

ANSIBLE = Path(__file__).resolve().parents[1]
PLAYBOOK = ANSIBLE / "claude-update.yml"
CRON = "ansible.builtin.cron"


@pytest.fixture(scope="module")
def play() -> dict:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    return next(p for p in plays if p.get("hosts") == "claude_vms")


@pytest.fixture(scope="module")
def cron_task(play: dict) -> dict:
    tasks = [t for t in play["tasks"] if CRON in t]
    assert len(tasks) == 1, f"expected one {CRON} task, found {len(tasks)}"
    return tasks[0][CRON]


def test_cron_runs_claude_update_in_a_login_shell(cron_task: dict) -> None:
    """A bare `claude` does not resolve under cron; ~/.local/bin comes from .zprofile."""
    job = cron_task["job"]
    assert "zsh -lc" in job
    assert "claude update" in job


def test_cron_logs_somewhere_readable(cron_task: dict) -> None:
    """cron mails output nobody reads; the log is the only local record of a failure."""
    assert ">>" in cron_task["job"] and "2>&1" in cron_task["job"]


def test_cron_fires_several_times_a_day(cron_task: dict) -> None:
    """Daily at one minute recreates the one-shot problem for a VM that is off then."""
    hour = str(cron_task.get("hour", "*"))
    assert hour == "*" or hour.startswith("*/"), f"hour={hour!r} fires too rarely"


def test_cron_minute_is_spread_per_host(cron_task: dict) -> None:
    """Nine hosts hitting the release server in the same second is avoidable."""
    assert "inventory_hostname" in str(cron_task["minute"])


def test_cron_entry_is_named_so_it_can_be_removed(cron_task: dict) -> None:
    assert cron_task.get("name") == "claude-update"


def test_play_still_asserts_a_parseable_version(play: dict) -> None:
    """Installing the cron must not replace the check that claude works at all."""
    asserts = [t for t in play["tasks"] if "ansible.builtin.assert" in t]
    assert any("[0-9]+" in str(t["ansible.builtin.assert"]["that"]) for t in asserts)


def test_the_central_launchd_updater_is_gone() -> None:
    """Two updaters is one too many: the weekly bb job must not come back."""
    scripts = ANSIBLE / "scripts"
    assert not (scripts / "claude-update.sh").exists()
    assert not (scripts / "no.justresults.claude-update.plist").exists()
