"""The deploy's memory sync never overwrites a note a host already has.

2026-12-01 on vm-222: "Sync projects/ memory additively" ran rsync with
--checksum, so every note whose content differed from the golden checkout was
REPLACED by the golden copy. The golden copy of trade-flow's resume note was from
2026-10-22; the host's was from that morning. The deploy rolled the host's
resume note and memory index back six weeks and reported `changed`.

A host writes its own notes and the golden checkout only harvests them, so on a
host its own copy is the truth. The sync adds notes a host lacks and never
touches one it has.

The rsync options are lifted out of deploy-claude-standard.yml by task name, so
this runs the options the deploy passes, through plain rsync. It does not need
ansible-playbook, which not every author host has.

Author: Leif Naess
"""

from __future__ import annotations

import os
import shutil
import subprocess
import time
from pathlib import Path

import pytest
import yaml

PLAYBOOK = Path(__file__).resolve().parents[1] / "deploy-claude-standard.yml"
MEMORY_TASK = "Sync projects/ memory additively (leaves each VM's own notes in place)"
KEY = "-home-leif-projects-trade-flow"


def _memory_opts() -> list[str]:
    play = next(
        p for p in yaml.safe_load(PLAYBOOK.read_text()) if p["hosts"] == "claude_vms"
    )
    by_name = {t.get("name"): t for t in play["tasks"] if isinstance(t, dict)}
    assert MEMORY_TASK in by_name, f"deploy-claude-standard.yml lost: {MEMORY_TASK}"
    sync = by_name[MEMORY_TASK]["ansible.posix.synchronize"]
    assert sync.get("delete") is not True, (
        "a memory sync that deletes erases host notes"
    )
    return list(sync["rsync_opts"])


def _sync(tmp_path: Path) -> None:
    rsync = shutil.which("rsync")
    if rsync is None:
        pytest.skip("no rsync on this machine")  # silent-ok: nothing to run it with
    subprocess.run(
        [
            rsync,
            # What ansible.posix.synchronize builds: archive mode with
            # times: false turning -t off, plus --delay-updates.
            "-rlpgoD",
            "--no-times",
            "--delay-updates",
            *_memory_opts(),
            f"{tmp_path / 'golden'}/",
            f"{tmp_path / 'host'}/",
        ],
        check=True,
        capture_output=True,
    )


def _note(root: Path, name: str, text: str) -> Path:
    path = root / KEY / "memory" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


def test_a_note_the_host_has_is_never_overwritten(tmp_path: Path) -> None:
    """Sizes differ and the golden copy is newer, as after a git pull.

    Equal sizes and one mtime second let rsync's quick check skip the file with
    no flag at all, which made the first version of this test unable to fail
    (adversary review, 2026-12-01).
    """
    golden = _note(
        tmp_path / "golden", "current-state.md", "RESUME - 2026-10-22, old\n"
    )
    host = _note(tmp_path / "host", "current-state.md", "RESUME HERE - 2026-12-01\n")
    later = time.time() + 3600
    os.utime(golden, (later, later))

    _sync(tmp_path)

    assert host.read_text() == "RESUME HERE - 2026-12-01\n"


def test_a_note_the_host_lacks_is_added(tmp_path: Path) -> None:
    _note(tmp_path / "golden", "new-lesson.md", "lesson\n")
    _note(tmp_path / "host", "current-state.md", "mine\n")

    _sync(tmp_path)

    assert (
        tmp_path / "host" / KEY / "memory" / "new-lesson.md"
    ).read_text() == "lesson\n"


def test_a_host_only_note_survives(tmp_path: Path) -> None:
    _note(tmp_path / "golden", "shared.md", "shared\n")
    own = _note(tmp_path / "host", "host-only.md", "mine\n")

    _sync(tmp_path)

    assert own.read_text() == "mine\n"
