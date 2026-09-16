#!/usr/bin/env python3
"""Hold a LazyVim plugin tree to its lock file, and prove that it is held.

Two commands, one comparison:

    lazy_lock.py check LOCK LAZYDIR
        Compare every plugin the lock names with the commit checked out under
        LAZYDIR. Exit 0 when all match, 1 otherwise, naming each mismatch.

    lazy_lock.py restore NVIM LOCK LAZYDIR [--attempts N]
        Run `NVIM --headless "+Lazy! restore" +qa`, then `check`, up to N times
        (default 3), stopping at the first clean check. Exit 1 if it never comes
        clean, naming what is still off.

Why a loop. Measured on vm-420 on 2026-09-16: on a host with no plugin tree at
all, the first restore left two `main`-branch plugins (gitsigns.nvim and
nvim-treesitter) at their branch heads instead of the locked commits, and wrote
that into the lock; a second restore pinned both. The play cannot tell a
converged host from a half-converged one by lazy's exit code — it was 0 both
times — so the commit comparison is the verdict and the restore repeats until
it holds.

Why read `.git/HEAD` rather than call git. lazy.nvim checks plugins out
detached, so HEAD holds the sha directly; a symbolic ref is resolved through
`refs/` and `packed-refs` for completeness. That keeps the comparison a pure
function of two files, which is what makes it testable without a fleet.

The lock is read ONCE, before any restore runs, and written back before every
retry. lazy rewrites the lock file after a restore — on a fresh tree it wrote
the two branch heads it had just checked out — so a retry that re-read the file
would "restore" to lazy's own output and pass by construction. Measured on all
seven fleet hosts on 2026-09-16: three retries, the same two plugins off every
time, until the lock was put back between attempts.

Standard library only: this runs on every VM under whatever python3 is there.

Author: Leif Naess
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path


def read_head(plugin_dir: Path) -> str | None:
    """Return the commit a plugin checkout is at, or None if unreadable.

    Args:
        plugin_dir: The plugin's directory under lazy's root.

    Returns:
        The 40-character sha, or None when the directory, HEAD or the ref it
        points at is missing.
    """
    head = plugin_dir / ".git" / "HEAD"
    try:
        text = head.read_text().strip()
    except OSError:
        return None
    if not text.startswith("ref: "):
        return text or None
    ref = text[len("ref: ") :].strip()
    loose = plugin_dir / ".git" / ref
    try:
        return loose.read_text().strip() or None
    except OSError:
        pass
    packed = plugin_dir / ".git" / "packed-refs"
    try:
        for line in packed.read_text().splitlines():
            if line.startswith("#") or line.startswith("^"):
                continue
            parts = line.split()
            if len(parts) == 2 and parts[1] == ref:
                return parts[0]
    except OSError:
        pass
    return None


def compare(lock: dict[str, dict[str, str]], lazy_dir: Path) -> list[str]:
    """Name every plugin that is not at its locked commit.

    Args:
        lock: The parsed lazy-lock.json, plugin name -> {"branch", "commit"}.
        lazy_dir: lazy's plugin root, normally ~/.local/share/nvim/lazy.

    Returns:
        One line per mismatch, "name: missing" or "name: at X, locked Y";
        empty when every plugin is at its locked commit.
    """
    problems: list[str] = []
    for name in sorted(lock):
        want = lock[name].get("commit", "")
        have = read_head(lazy_dir / name)
        if have is None:
            problems.append(f"{name}: missing")
        elif have != want:
            problems.append(f"{name}: at {have[:12]}, locked {want[:12]}")
    return problems


def load_lock(path: Path) -> dict[str, dict[str, str]]:
    """Parse a lazy-lock.json, refusing an empty one.

    Args:
        path: The lock file.

    Returns:
        The parsed lock.

    Raises:
        SystemExit: When the file is missing, malformed, or names no plugins —
            an empty lock would make `compare` pass vacuously.
    """
    try:
        lock = json.loads(path.read_text())
    except (OSError, ValueError) as exc:
        sys.exit(f"cannot read lock {path}: {exc}")
    if not isinstance(lock, dict) or not lock:
        sys.exit(f"lock {path} names no plugins; refusing to check nothing")
    return lock


def run_restore(nvim: str, home: str | None) -> int:
    """Run lazy's restore headless and return its exit status.

    Args:
        nvim: Path to the nvim binary.
        home: HOME to run under, or None to inherit.

    Returns:
        nvim's exit status.
    """
    env = dict(os.environ)
    if home:
        env["HOME"] = home
    proc = subprocess.run(
        [nvim, "--headless", "+Lazy! restore", "+qa"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        print(proc.stdout[-2000:], file=sys.stderr)
    return proc.returncode


def main(argv: list[str] | None = None) -> int:
    """Entry point.

    Args:
        argv: Arguments without the program name; None means sys.argv.

    Returns:
        0 when the tree is at its lock, 1 otherwise.
    """
    parser = argparse.ArgumentParser(
        description="Hold a LazyVim plugin tree to its lock file, and prove it."
    )
    sub = parser.add_subparsers(dest="command", required=True)

    check = sub.add_parser("check")
    check.add_argument("lock", type=Path)
    check.add_argument("lazy_dir", type=Path)

    restore = sub.add_parser("restore")
    restore.add_argument("nvim")
    restore.add_argument("lock", type=Path)
    restore.add_argument("lazy_dir", type=Path)
    restore.add_argument("--attempts", type=int, default=3)
    restore.add_argument("--home", default=None)

    args = parser.parse_args(argv)
    lock = load_lock(args.lock)
    lock_text = args.lock.read_text()

    if args.command == "check":
        problems = compare(lock, args.lazy_dir)
        if problems:
            print("not at the locked commit: " + "; ".join(problems))
            return 1
        print(f"{len(lock)} plugins at their locked commit")
        return 0

    if args.attempts < 1:
        sys.exit("--attempts must be at least 1")
    problems: list[str] = []
    rc = 1
    for attempt in range(1, args.attempts + 1):
        if attempt > 1:
            # Put the standard back: lazy rewrote it after the last attempt.
            args.lock.write_text(lock_text)
        rc = run_restore(args.nvim, args.home)
        problems = compare(lock, args.lazy_dir)
        if rc == 0 and not problems:
            print(f"{len(lock)} plugins at their locked commit after {attempt} restore(s)")
            return 0
        print(
            f"restore {attempt}/{args.attempts}: rc={rc}, "
            f"{len(problems)} plugin(s) off the lock",
            file=sys.stderr,
        )
    print("not at the locked commit: " + ("; ".join(problems) or f"nvim exited {rc}"))
    return 1


if __name__ == "__main__":
    sys.exit(main())
