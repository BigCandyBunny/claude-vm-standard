"""The user-scope MCP servers the standard registers on every VM.

They live in ~/.claude.json, which is per-machine state Claude Code rewrites
itself, so the deploy registers them through the CLI (probe, then add when
absent) and verify.yml reads each one back. These tests pin the wiring: one
list, declared in both plays, that must agree.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import yaml

ANSIBLE = Path(__file__).resolve().parents[1]
DEPLOY = ANSIBLE / "deploy-claude-standard.yml"
VERIFY = ANSIBLE / "verify.yml"

EXPECTED = [{"name": "context7", "url": "https://mcp.context7.com/mcp"}]


def deploy_play() -> dict[str, Any]:
    return next(p for p in yaml.safe_load(DEPLOY.read_text()) if p["hosts"] == "claude_vms")


def verify_play() -> dict[str, Any]:
    return yaml.safe_load(VERIFY.read_text())[0]


def tasks_running(play: dict[str, Any], needle: str) -> list[dict[str, Any]]:
    """Every task whose command (string or cmd:) contains needle."""
    found = []
    for task in play.get("tasks", []):
        cmd = task.get("ansible.builtin.command")
        text = cmd.get("cmd", "") if isinstance(cmd, dict) else (cmd or "")
        if needle in text:
            found.append(task)
    return found


def test_the_deploy_declares_context7() -> None:
    assert deploy_play()["vars"].get("mcp_servers") == EXPECTED


def test_verify_declares_the_same_servers_as_the_deploy() -> None:
    assert verify_play()["vars"].get("mcp_servers") == deploy_play()["vars"].get(
        "mcp_servers"
    )


def test_the_deploy_probes_without_changing_anything() -> None:
    probes = tasks_running(deploy_play(), "mcp get")
    assert len(probes) == 1
    probe = probes[0]
    assert probe.get("changed_when") is False
    assert probe.get("check_mode") is False
    assert probe.get("failed_when") is False
    assert probe.get("loop") == "{{ mcp_servers }}"
    assert probe.get("when") == "tools.claude | length > 0"


def test_the_deploy_adds_only_what_is_absent_and_never_in_check_mode() -> None:
    adds = tasks_running(deploy_play(), "mcp add")
    assert len(adds) == 1
    add = adds[0]
    cmd = add["ansible.builtin.command"]
    assert "--scope user" in cmd and "--transport http" in cmd
    # Exact, in order: `item is not skipped` must come first, or a host without
    # the CLI evaluates the undefined item.rc.
    assert add.get("when") == [
        "item is not skipped",
        "item.rc != 0",
        "not ansible_check_mode",
    ]
    assert add.get("failed_when") == "mcp_add.rc != 0"


def test_a_dry_run_names_each_server_it_would_register() -> None:
    # The add is skipped in check mode, so without this a --check on a host
    # missing a server reports changed=0 -- indistinguishable from "all present".
    notes = [
        t
        for t in deploy_play()["tasks"]
        if "ansible.builtin.debug" in t and t.get("loop") == "{{ mcp_probe.results }}"
    ]
    assert len(notes) == 1
    note = notes[0]
    assert note.get("when") == [
        "ansible_check_mode",
        "item is not skipped",
        "item.rc != 0",
    ]
    # A debug task is `ok`, so without this the PLAY RECAP of a --check still
    # reads changed=0 on a host missing a server.
    assert note.get("changed_when") is True
    assert "would register" in note["ansible.builtin.debug"]["msg"]
    assert "{{ item.item.name }}" in note["ansible.builtin.debug"]["msg"]


def test_verify_reads_each_server_back_and_asserts_its_url() -> None:
    play = verify_play()
    probes = tasks_running(play, "mcp get")
    assert len(probes) == 1
    assert probes[0].get("changed_when") is False
    assert probes[0].get("loop") == "{{ mcp_servers }}"
    asserts = [
        t
        for t in play["tasks"]
        if "MCP" in t.get("name", "") and "ansible.builtin.assert" in t
    ]
    assert len(asserts) == 1
    # Exact: a loosened term (`or true`, `is defined`) turns the only runtime
    # guard for drift into a no-op. The URL is matched as a whole line, so
    # .../mcp/v2 does not pass for .../mcp.
    assert asserts[0]["ansible.builtin.assert"]["that"] == [
        "item.rc == 0",
        "'User config' in item.stdout",
        "('URL: ' ~ item.item.url) in (item.stdout_lines | map('trim') | list)",
    ]
