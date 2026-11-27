"""The author hosts: in the inventory, and updated by git pull, never by the mirror.

bb-laptop's ~/.claude is a git clone of claude-config and holds skills of its own
(skills/omarchy, skills/diagnose-crash, kept out of git by .git/info/exclude).
The claude_vms play mirrors skills/ with rsync --delete, which would remove them,
so the laptop is in its own group and its deploy is `git pull --ff-only`.
Before 2026-11-27 it was in no inventory at all and every merge needed a hand pull.

The play is lifted out of deploy-claude-standard.yml by name, so the test runs
what the deploy runs, not a copy of it.

Author: Leif Naess
"""

from __future__ import annotations

import configparser
import json
import os
import subprocess
from pathlib import Path

import pytest
import yaml

ANSIBLE = Path(__file__).resolve().parents[1]
PLAYBOOK = ANSIBLE / "deploy-claude-standard.yml"
STATIC = ANSIBLE / "inventory" / "author_hosts.yml"
AUTHOR_PLAY = "Pull the standard on the author hosts (git, never the mirror)"


def git(cwd: Path, *args: str) -> str:
    """Run git in cwd and return stdout, stripped."""
    env = {
        **os.environ,
        "GIT_AUTHOR_NAME": "t",
        "GIT_AUTHOR_EMAIL": "t@t",
        "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@t",
    }
    return subprocess.run(
        ["git", *args], cwd=cwd, env=env, capture_output=True, text=True, check=True
    ).stdout.strip()


def commit(repo: Path, name: str) -> None:
    (repo / name).write_text(name + "\n")
    git(repo, "add", name)
    git(repo, "commit", "-qm", name)


@pytest.fixture
def estate(tmp_path: Path) -> Path:
    """A bare origin on master, an author clone of it, and a second writer."""
    git(tmp_path, "init", "-q", "--bare", "-b", "master", "origin.git")
    git(tmp_path, "clone", "-q", "origin.git", "writer")
    commit(tmp_path / "writer", "CLAUDE.md")
    git(tmp_path / "writer", "push", "-q", "origin", "HEAD:master")
    git(tmp_path, "clone", "-q", "origin.git", "claude")
    return tmp_path


def run_author_play(tmp_path: Path) -> subprocess.CompletedProcess[str]:
    """Run the deploy's author-host play against the fixture clone."""
    plays = yaml.safe_load(PLAYBOOK.read_text())
    by_name = {p.get("name"): p for p in plays}
    assert AUTHOR_PLAY in by_name, f"deploy-claude-standard.yml lost: {AUTHOR_PLAY}"
    play = {**by_name[AUTHOR_PLAY], "hosts": "localhost"}
    play["vars"] = {**play.get("vars", {}), "claude_home": str(tmp_path / "claude")}
    (tmp_path / "author.yml").write_text(yaml.safe_dump([play]))
    return subprocess.run(
        ["ansible-playbook", "-i", "localhost,", "-c", "local", "author.yml"],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
    )


def test_the_author_clone_is_fast_forwarded_and_reported(estate: Path) -> None:
    commit(estate / "writer", "skills.md")
    git(estate / "writer", "push", "-q", "origin", "HEAD:master")
    proc = run_author_play(estate)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert git(estate / "claude", "rev-parse", "HEAD") == git(
        estate / "writer", "rev-parse", "HEAD"
    )
    assert "changed=1" in proc.stdout, proc.stdout


def test_an_up_to_date_clone_reports_no_change(estate: Path) -> None:
    proc = run_author_play(estate)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "changed=0" in proc.stdout, proc.stdout


def test_local_untracked_skills_and_dirty_settings_survive(estate: Path) -> None:
    claude = estate / "claude"
    (claude / "skills" / "omarchy").mkdir(parents=True)
    (claude / "skills" / "omarchy" / "SKILL.md").write_text("# local\n")
    commit(estate / "writer", "settings.json")
    git(estate / "writer", "push", "-q", "origin", "HEAD:master")
    git(claude, "pull", "-q", "--ff-only")
    (claude / "settings.json").write_text("{local}\n")
    commit(estate / "writer", "house.md")
    git(estate / "writer", "push", "-q", "origin", "HEAD:master")
    proc = run_author_play(estate)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (claude / "skills" / "omarchy" / "SKILL.md").exists()
    assert (claude / "settings.json").read_text() == "{local}\n"
    assert (claude / "house.md").exists()


def test_a_clone_on_a_feature_branch_fails_loudly(estate: Path) -> None:
    git(estate / "claude", "switch", "-q", "-c", "feat/x")
    proc = run_author_play(estate)
    assert proc.returncode != 0, proc.stdout
    assert "feat/x" in proc.stdout, proc.stdout


def test_a_diverged_clone_fails_loudly(estate: Path) -> None:
    commit(estate / "claude", "local.md")
    commit(estate / "writer", "remote.md")
    git(estate / "writer", "push", "-q", "origin", "HEAD:master")
    proc = run_author_play(estate)
    assert proc.returncode != 0, proc.stdout


def test_a_sleeping_author_host_warns_and_does_not_fail(tmp_path: Path) -> None:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    play = {p.get("name"): p for p in plays}[AUTHOR_PLAY]
    (tmp_path / "author.yml").write_text(yaml.safe_dump([play]))
    (tmp_path / "hosts.ini").write_text(
        "[author_hosts]\n"
        "asleep ansible_host=192.0.2.1 "
        'ansible_ssh_common_args="-o ConnectTimeout=2 -o BatchMode=yes"\n'
    )
    proc = subprocess.run(
        ["ansible-playbook", "-i", "hosts.ini", "author.yml"],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "unreachable" in proc.stdout.lower(), proc.stdout
    assert "failed=0" in proc.stdout, proc.stdout


def test_the_author_play_is_last_so_a_bad_laptop_cannot_cancel_the_vms() -> None:
    # A play whose every host fails ends the playbook. As the second play, a laptop
    # on a feature branch skipped all nine VMs (adversary probe, 2026-11-27).
    plays = yaml.safe_load(PLAYBOOK.read_text())
    assert plays[-1]["name"] == AUTHOR_PLAY, [p["name"] for p in plays]


def test_bb_laptop_enforces_its_host_key() -> None:
    host = yaml.safe_load(STATIC.read_text())["all"]["children"]["author_hosts"]
    args = host["hosts"]["bb-laptop"]["ansible_ssh_common_args"]
    assert "StrictHostKeyChecking=yes" in args, args


def test_the_static_inventory_puts_bb_laptop_in_author_hosts_only() -> None:
    proc = subprocess.run(
        ["ansible-inventory", "-i", str(STATIC), "--list"],
        capture_output=True,
        text=True,
        check=True,
    )
    inv = json.loads(proc.stdout)
    groups = {g for g in inv if g not in ("_meta", "all", "ungrouped")}
    assert groups == {"author_hosts"}, groups
    assert inv["author_hosts"]["hosts"] == ["bb-laptop"]


def test_ansible_cfg_reads_both_inventory_sources() -> None:
    cfg = configparser.ConfigParser(inline_comment_prefixes=("#",))
    cfg.read(ANSIBLE / "ansible.cfg")
    sources = [s.strip() for s in cfg["defaults"]["inventory"].split(",")]
    assert sources == ["inventory/proxmox_tag.py", "inventory/author_hosts.yml"]


def test_no_play_sends_the_mirror_or_apt_to_author_hosts() -> None:
    for book in ANSIBLE.glob("*.yml"):
        if book.name == "requirements.yml":
            continue
        for play in yaml.safe_load(book.read_text()) or []:
            hosts = str(play.get("hosts", ""))
            if play.get("name") == AUTHOR_PLAY:
                continue
            assert "author_hosts" not in hosts and "bb-laptop" not in hosts, (
                f"{book.name}: {play.get('name')} targets {hosts}"
            )
            assert hosts not in ("all", "*"), f"{book.name}: {play.get('name')}"
