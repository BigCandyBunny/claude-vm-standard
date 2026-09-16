"""Tests for files/lazy_lock.py — the LazyVim lock is held, and provably so.

The comparison is a pure function of two files, so every case builds its own
fixture: a lock naming a few plugins, and a lazy directory whose `.git/HEAD`
files say where each one is. The restore loop is driven with a stub nvim that
moves the checkouts on a schedule the test controls, because the behaviour
under test is "repeat until the lock holds, then stop" — measured on vm-420,
where the first restore on an empty tree left two plugins off the lock and
the second pinned them.

Author: Leif Naess
"""

from __future__ import annotations

import json
import os
import stat
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "files"))

import lazy_lock

A = "a" * 40
B = "b" * 40
C = "c" * 40


def write_lock(path: Path, entries: dict[str, str]) -> None:
    lock = {name: {"branch": "main", "commit": sha} for name, sha in entries.items()}
    path.write_text(json.dumps(lock))


def checkout(lazy_dir: Path, name: str, sha: str) -> None:
    git = lazy_dir / name / ".git"
    git.mkdir(parents=True, exist_ok=True)
    (git / "HEAD").write_text(sha + "\n")


# --- read_head --------------------------------------------------------------


def test_detached_head_is_the_sha(tmp_path: Path) -> None:
    checkout(tmp_path, "p", A)
    assert lazy_lock.read_head(tmp_path / "p") == A


def test_symbolic_head_resolves_through_loose_ref(tmp_path: Path) -> None:
    git = tmp_path / "p" / ".git"
    (git / "refs" / "heads").mkdir(parents=True)
    (git / "HEAD").write_text("ref: refs/heads/main\n")
    (git / "refs" / "heads" / "main").write_text(B + "\n")
    assert lazy_lock.read_head(tmp_path / "p") == B


def test_symbolic_head_resolves_through_packed_refs(tmp_path: Path) -> None:
    git = tmp_path / "p" / ".git"
    git.mkdir(parents=True)
    (git / "HEAD").write_text("ref: refs/heads/main\n")
    (git / "packed-refs").write_text(
        "# pack-refs with: peeled fully-peeled sorted\n"
        f"{C} refs/remotes/origin/main\n"
        f"{B} refs/heads/main\n"
    )
    assert lazy_lock.read_head(tmp_path / "p") == B


def test_missing_checkout_is_none(tmp_path: Path) -> None:
    assert lazy_lock.read_head(tmp_path / "absent") is None


def test_dangling_symbolic_head_is_none(tmp_path: Path) -> None:
    git = tmp_path / "p" / ".git"
    git.mkdir(parents=True)
    (git / "HEAD").write_text("ref: refs/heads/gone\n")
    assert lazy_lock.read_head(tmp_path / "p") is None


# --- compare ----------------------------------------------------------------


def test_every_plugin_at_its_commit_is_clean(tmp_path: Path) -> None:
    checkout(tmp_path, "one", A)
    checkout(tmp_path, "two", B)
    lock = {"one": {"commit": A}, "two": {"commit": B}}
    assert lazy_lock.compare(lock, tmp_path) == []


def test_a_missing_plugin_is_named(tmp_path: Path) -> None:
    checkout(tmp_path, "one", A)
    lock = {"one": {"commit": A}, "two": {"commit": B}}
    assert lazy_lock.compare(lock, tmp_path) == ["two: missing"]


def test_a_plugin_off_the_lock_is_named_with_both_commits(tmp_path: Path) -> None:
    checkout(tmp_path, "one", C)
    lock = {"one": {"commit": A}}
    assert lazy_lock.compare(lock, tmp_path) == [f"one: at {C[:12]}, locked {A[:12]}"]


def test_a_plugin_not_in_the_lock_is_ignored(tmp_path: Path) -> None:
    checkout(tmp_path, "one", A)
    checkout(tmp_path, "stray", C)
    assert lazy_lock.compare({"one": {"commit": A}}, tmp_path) == []


# --- check ------------------------------------------------------------------


def test_check_exits_0_when_clean(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    checkout(tmp_path / "lazy", "one", A)
    assert lazy_lock.main(["check", str(lock), str(tmp_path / "lazy")]) == 0
    assert "1 plugins at their locked commit" in capsys.readouterr().out


def test_check_exits_1_and_names_the_plugin(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A, "two": B})
    checkout(tmp_path / "lazy", "one", A)
    assert lazy_lock.main(["check", str(lock), str(tmp_path / "lazy")]) == 1
    assert "two: missing" in capsys.readouterr().out


def test_check_refuses_an_empty_lock(tmp_path: Path) -> None:
    lock = tmp_path / "lock.json"
    lock.write_text("{}")
    with pytest.raises(SystemExit, match="names no plugins"):
        lazy_lock.main(["check", str(lock), str(tmp_path / "lazy")])


def test_check_refuses_a_missing_lock(tmp_path: Path) -> None:
    with pytest.raises(SystemExit, match="cannot read lock"):
        lazy_lock.main(["check", str(tmp_path / "none.json"), str(tmp_path)])


# --- restore ----------------------------------------------------------------


def stub_nvim(tmp_path: Path, script: str) -> str:
    """A fake nvim: a shell script that runs `script` with $CALLS as the call count."""
    counter = tmp_path / "calls"
    counter.write_text("0")
    path = tmp_path / "nvim"
    path.write_text(
        "#!/bin/sh\n"
        f'CALLS=$(($(cat "{counter}") + 1)); echo "$CALLS" > "{counter}"\n'
        f"{script}\n"
    )
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return str(path)


def calls(tmp_path: Path) -> int:
    return int((tmp_path / "calls").read_text())


def test_restore_stops_after_the_first_clean_check(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    lazy = tmp_path / "lazy"
    nvim = stub_nvim(
        tmp_path, f'mkdir -p "{lazy}/one/.git"; echo {A} > "{lazy}/one/.git/HEAD"'
    )
    rc = lazy_lock.main(["restore", nvim, str(lock), str(lazy)])
    assert rc == 0
    assert calls(tmp_path) == 1
    assert "after 1 restore(s)" in capsys.readouterr().out


def test_restore_repeats_until_the_lock_holds(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    # The fleet case: the first restore leaves the plugin at the branch head
    # AND writes that into the lock, as lazy does. A later restore pins the
    # plugin only if the lock it reads says A again — so the script must put
    # the standard back between attempts, or every retry restores to C.
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    lazy = tmp_path / "lazy"
    head = f"{lazy}/one/.git/HEAD"
    lazy_rewrite = (
        f"""printf '{{"one": {{"branch": "main", "commit": "{C}"}}}}' > "{lock}\""""
    )
    nvim = stub_nvim(
        tmp_path,
        f'mkdir -p "{lazy}/one/.git"; '
        f'if [ "$CALLS" -eq 1 ]; then echo {C} > "{head}"; {lazy_rewrite}; '
        f'elif grep -q {A} "{lock}"; then echo {A} > "{head}"; '
        f'else echo {C} > "{head}"; fi',
    )
    rc = lazy_lock.main(["restore", nvim, str(lock), str(lazy)])
    assert rc == 0
    assert calls(tmp_path) == 2
    assert "after 2 restore(s)" in capsys.readouterr().out
    # The lock on disk is the standard again, not lazy's rewrite.
    assert json.loads(lock.read_text())["one"]["commit"] == A


def test_restore_gives_up_after_the_attempt_budget_and_names_what_is_off(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    lazy = tmp_path / "lazy"
    nvim = stub_nvim(
        tmp_path, f'mkdir -p "{lazy}/one/.git"; echo {C} > "{lazy}/one/.git/HEAD"'
    )
    rc = lazy_lock.main(["restore", nvim, str(lock), str(lazy), "--attempts", "2"])
    assert rc == 1
    assert calls(tmp_path) == 2
    assert f"one: at {C[:12]}, locked {A[:12]}" in capsys.readouterr().out


def test_restore_fails_when_nvim_fails_even_if_the_tree_looks_right(
    tmp_path: Path,
) -> None:
    # A restore that crashed after moving the checkouts is not a converged host.
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    lazy = tmp_path / "lazy"
    checkout(lazy, "one", A)
    nvim = stub_nvim(tmp_path, "exit 3")
    rc = lazy_lock.main(["restore", nvim, str(lock), str(lazy), "--attempts", "1"])
    assert rc == 1


def test_restore_reads_the_lock_before_nvim_can_rewrite_it(tmp_path: Path) -> None:
    # lazy rewrites lazy-lock.json after a restore. If the script re-read it
    # afterwards it would compare lazy's output with itself and pass.
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    lazy = tmp_path / "lazy"
    nvim = stub_nvim(
        tmp_path,
        f'mkdir -p "{lazy}/one/.git"; echo {C} > "{lazy}/one/.git/HEAD"; '
        f"""printf '{{"one": {{"branch": "main", "commit": "{C}"}}}}' > "{lock}\"""",
    )
    rc = lazy_lock.main(["restore", nvim, str(lock), str(lazy), "--attempts", "1"])
    assert rc == 1


def test_restore_passes_home_through(tmp_path: Path) -> None:
    lock = tmp_path / "lock.json"
    write_lock(lock, {"one": A})
    lazy = tmp_path / "lazy"
    checkout(lazy, "one", A)
    nvim = stub_nvim(tmp_path, f'echo "$HOME" > "{tmp_path}/seen-home"')
    rc = lazy_lock.main(["restore", nvim, str(lock), str(lazy), "--home", "/some/home"])
    assert rc == 0
    assert (tmp_path / "seen-home").read_text().strip() == "/some/home"
    assert os.environ.get("HOME") != "/some/home"
