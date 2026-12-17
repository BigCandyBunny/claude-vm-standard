"""The deploy's skills and profile mirrors, run for real against a fixture.

Two facts from 2026-10-23 on vm-222. With macOS's openrsync the mirror deleted
15 retired skill dirs and reported `ok`, because openrsync prints deletions
without the --out-format prefix ansible.posix.synchronize counts; the deploy now
pins `ansible_rsync_path`. And once removals were reported, the next check run
showed `changed` again: Claude Code had recreated `skills/synced/`, its own copy
of the account's claude.ai skills, which the mirror deletes on every run. That
directory is Claude Code's, never the standard's (claude-config's .gitignore and
commit allowlist keep it out), so the mirror must leave it alone.

The task is lifted out of deploy-claude-standard.yml by name, so the test runs
what the deploy runs, not a copy of it.

Author: Leif Naess
"""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest
import yaml

PLAYBOOK = Path(__file__).resolve().parents[1] / "deploy-claude-standard.yml"
SKILLS_TASK = "Mirror the user-global skills/ (project-local skills untouched)"


def _rsync(play_vars: dict) -> str:
    """The pinned rsync where it exists (bb), else PATH's (a CI runner: GNU)."""
    pinned = play_vars.get("ansible_rsync_path", "")
    if pinned and Path(pinned).exists():
        return pinned
    found = shutil.which("rsync")
    if found is None:
        pytest.skip("no rsync on this machine")  # silent-ok: nothing to run it with
    return found


def run_skills_mirror(
    tmp_path: Path, task: str = SKILLS_TASK
) -> subprocess.CompletedProcess[str]:
    """Run one of the deploy's mirrors with golden_src and claude_home in tmp_path.

    Args:
        tmp_path: Fixture root holding `golden/` and `claude/`.
        task: The deploy task's name; the skills mirror unless given.

    Returns:
        The finished ansible-playbook run.

    Author: Leif Naess
    """
    play = next(
        p for p in yaml.safe_load(PLAYBOOK.read_text()) if p["hosts"] == "claude_vms"
    )
    by_name = {t.get("name"): t for t in play["tasks"] if isinstance(t, dict)}
    assert task in by_name, f"deploy-claude-standard.yml lost: {task}"
    fixture = [
        {
            "hosts": "localhost",
            "gather_facts": False,
            "vars": {
                "golden_src": str(tmp_path / "golden"),
                "claude_home": str(tmp_path / "claude"),
                "ansible_rsync_path": _rsync(play["vars"]),
            },
            "tasks": [by_name[task]],
        }
    ]
    (tmp_path / "mirror.yml").write_text(yaml.safe_dump(fixture))
    return subprocess.run(
        ["ansible-playbook", "-i", "localhost,", "-c", "local", "mirror.yml"],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
    )


def _skill(root: Path, name: str) -> Path:
    path = root / name / "SKILL.md"
    path.parent.mkdir(parents=True)
    path.write_text(f"# {name}\n")
    return path


@pytest.fixture
def estate(tmp_path: Path) -> Path:
    """A golden checkout with one skill, a host with a retired one and synced/."""
    _skill(tmp_path / "golden" / "skills", "adversary")
    host = tmp_path / "claude" / "skills"
    _skill(host, "adversary")
    _skill(host, "vbt-basics")
    _skill(host / "synced", "account-skill")
    return tmp_path


def test_a_retired_skill_is_removed_and_the_removal_is_reported(estate: Path) -> None:
    proc = run_skills_mirror(estate)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert not (estate / "claude" / "skills" / "vbt-basics").exists()
    assert "changed=1" in proc.stdout, proc.stdout


def test_claude_codes_synced_skills_are_left_alone(estate: Path) -> None:
    proc = run_skills_mirror(estate)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (
        estate / "claude" / "skills" / "synced" / "account-skill" / "SKILL.md"
    ).exists()


def test_a_host_with_only_synced_extra_reports_no_change(estate: Path) -> None:
    shutil.rmtree(estate / "claude" / "skills" / "vbt-basics")
    proc = run_skills_mirror(estate)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "changed=0" in proc.stdout, proc.stdout


PROFILE_TASK = "Tier 0 profile — mirror me/ (removals propagate)"


def test_the_profile_mirror_delivers_me_and_drops_a_retired_file(
    tmp_path: Path,
) -> None:
    """CLAUDE.md imports @~/.claude/me/profile.md; a VM without it imports nothing.

    Author: Leif Naess
    """
    golden = tmp_path / "golden" / "me"
    golden.mkdir(parents=True)
    (golden / "profile.md").write_text("# profile\n")
    (golden / "background.md").write_text("# background\n")
    retired = tmp_path / "claude" / "me" / "retired.md"
    retired.parent.mkdir(parents=True)
    retired.write_text("# gone from the standard\n")
    proc = run_skills_mirror(tmp_path, PROFILE_TASK)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    host = tmp_path / "claude" / "me"
    assert sorted(p.name for p in host.iterdir()) == ["background.md", "profile.md"]
