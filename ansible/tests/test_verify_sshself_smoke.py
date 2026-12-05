"""verify.yml must prove guard.py sshself RUNS on a VM, and find the stop mode
in it -- not only that settings.json names them.

The mode assert compares settings.json with the standard, and guard.py's bytes
with golden. Both hold on a VM whose golden predates claude-config #33, and
there an unknown mode falls through to `return 0`: wired, green and doing
nothing (adversary, 2026-11-16). So verify fires sshself for real:
- refuses ssh to 127.0.0.1, to its own hostname, and to its own primary
  address -- the last is the only case that exercises the interface probe, the
  part that catches the Insights incident (.22 to its own address);
- allows a forwarded loopback port;
- and checks guard.py has a `stop` mode. That is a text check, not behaviour.

Author: Leif Naess
"""

from __future__ import annotations

import os
import socket
import subprocess
from pathlib import Path
from typing import Any

import pytest
import yaml

VERIFY = Path(__file__).resolve().parents[1] / "verify.yml"
NAME = "Fire guard.py sshself and look for the stop mode"
ASSERT = "Assert guard.py sshself refuses this host and stop is a mode"
# The guard VMs are deployed from is the golden checkout's, so that is the one
# fired here; ~/.claude may be on a branch. A CI runner has neither, and the
# tests that do not need one still run there.
GOLDEN = Path(
    os.environ.get("GOLDEN_SRC", Path.home() / "Claude-Workspace/sources/claude-config")
)
GUARD = GOLDEN / "hooks" / "guard.py"


def tasks() -> list[dict[str, Any]]:
    return yaml.safe_load(VERIFY.read_text())[0]["tasks"]


def smoke() -> dict[str, Any]:
    found = [t for t in tasks() if t.get("name") == NAME]
    assert len(found) == 1, f"verify.yml has {len(found)} tasks named {NAME!r}"
    return found[0]


def primary_address() -> str:
    """This machine's outbound address, as `ansible_default_ipv4` would be."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.connect(("192.0.2.1", 9))  # TEST-NET: no packet is sent for UDP connect
        return s.getsockname()[0]


def render(home: Path) -> str:
    cmd = smoke()["ansible.builtin.shell"]["cmd"]
    return cmd.replace("{{ claude_home | quote }}", str(home)).replace(
        "{{ ansible_default_ipv4.address }}", primary_address()
    )


def fire(tmp_path: Path, guard_source: str | None) -> subprocess.CompletedProcess:
    home = tmp_path / "claude"
    (home / "hooks").mkdir(parents=True)
    guard = home / "hooks" / "guard.py"
    guard.write_text(guard_source if guard_source else GUARD.read_text())
    return subprocess.run(
        ["/bin/bash", "-c", render(home)], capture_output=True, text=True, check=False
    )


def test_verify_fires_sshself_and_asserts_its_verdicts() -> None:
    task = smoke()
    assert task.get("register") == "sshself_smoke"
    assert task.get("changed_when") is False
    asserts = [t for t in tasks() if t.get("name") == ASSERT]
    assert len(asserts) == 1
    assert asserts[0]["ansible.builtin.assert"]["that"] == [
        "rc_self == '2'",
        "rc_forwarded == '0'",
        "rc_hostname == '2'",
        "rc_own_address == '2'",
        "has_stop == '1'",
    ]
    assert "sshself_smoke.stderr" in asserts[0]["ansible.builtin.assert"]["fail_msg"]


def test_the_smoke_ignores_the_vms_own_ssh_config() -> None:
    """A Host * ProxyJump or Port in a VM's ssh config made sshself rightly
    allow, and the smoke read that as broken. The smoke tests the guard."""
    assert "GUARD_SSH_CONFIG=/dev/null" in smoke()["ansible.builtin.shell"]["cmd"]


@pytest.mark.skipif(not GUARD.is_file(), reason=f"no golden guard.py at {GUARD}")
def test_the_smoke_gives_2_0_2_2_1_against_the_golden_guard(tmp_path: Path) -> None:
    done = fire(tmp_path, None)
    assert done.returncode == 0, done.stderr
    assert done.stdout.split() == ["2", "0", "2", "2", "1"], done.stdout + done.stderr


def test_the_smoke_catches_a_guard_without_the_modes(tmp_path: Path) -> None:
    """A guard.py from before #33: sshself falls through to 0, stop is absent."""
    done = fire(tmp_path, "import sys\nsys.exit(0)\n")
    assert done.stdout.split() == ["0", "0", "0", "0", "0"], done.stdout + done.stderr


def test_a_crashing_guard_shows_its_traceback(tmp_path: Path) -> None:
    done = fire(tmp_path, "raise RuntimeError('boom-in-guard')\n")
    assert done.stdout.split()[:4] == ["1", "1", "1", "1"], done.stdout
    assert "boom-in-guard" in done.stderr
