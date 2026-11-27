"""Tests for files/merge_settings.py — the merge the deploy runs on every host.

The merge was inline Jinja with no test until 2026-10-10. These pin the rules it
always had (standard wins, lists replaced, host-only keys survive) and the one it
gained: an explicit prune, because a merge that can only add left vm-222 with a
hook wired to a script that did not exist.

Author: Leif Naess
"""

from __future__ import annotations

import copy
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest
import yaml

FILES = Path(__file__).resolve().parents[1] / "files"
sys.path.insert(0, str(FILES))

import merge_settings

SCRIPT = FILES / "merge_settings.py"
STANDARD_FILE = FILES / "settings.standard.json"


def hook(command: str, **extra: Any) -> dict[str, Any]:
    return {"type": "command", "command": command, **extra}


STANDARD: dict[str, Any] = {
    "model": "claude-opus-5-5",
    "effortLevel": "medium",
    "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [hook("guard.py ci")]}]},
    "enabledPlugins": {"pyright-lsp@claude-plugins-official": True},
}

HERDR = "hooks/herdr-agent-state.sh"


def vm222() -> dict[str, Any]:
    """The shape measured on vm-222 on 2026-10-10."""
    return {
        "model": "claude-opus-5",
        "effortLevel": "high",
        "theme": "dark",
        "autoMode": {"allow": ["trade-flow ports"]},
        "extraKnownMarketplaces": {"x": {"source": "github"}},
        "enabledPlugins": {"mine@local": True},
        "hooks": {
            "PreToolUse": [{"matcher": "Bash", "hooks": [hook("my-own-hook")]}],
            "SessionStart": [{"hooks": [hook(f"sh ~/.claude/{HERDR}")]}],
            "Stop": [{"hooks": [hook("notify-send done")]}],
        },
    }


def test_standard_keys_win() -> None:
    out = merge_settings.merge(vm222(), STANDARD)
    assert out["model"] == "claude-opus-5-5"
    assert out["effortLevel"] == "medium"


def test_host_only_keys_survive() -> None:
    out = merge_settings.merge(vm222(), STANDARD)
    assert out["theme"] == "dark"
    assert out["extraKnownMarketplaces"] == {"x": {"source": "github"}}
    assert out["hooks"]["Stop"] == vm222()["hooks"]["Stop"]


def test_dicts_merge_key_by_key() -> None:
    out = merge_settings.merge(vm222(), STANDARD)
    assert out["enabledPlugins"] == {
        "mine@local": True,
        "pyright-lsp@claude-plugins-official": True,
    }


def test_lists_are_replaced_not_concatenated() -> None:
    out = merge_settings.merge(vm222(), STANDARD)
    assert out["hooks"]["PreToolUse"] == STANDARD["hooks"]["PreToolUse"]


def test_without_a_prune_list_nothing_is_removed() -> None:
    out = merge_settings.merge(vm222(), STANDARD)
    assert "autoMode" in out
    assert "SessionStart" in out["hooks"]


def test_prune_key_removes_it() -> None:
    out = merge_settings.merge(vm222(), STANDARD, prune_keys=["autoMode"])
    assert "autoMode" not in out
    assert out["theme"] == "dark"


def test_prune_key_takes_a_dotted_path() -> None:
    out = merge_settings.merge(
        vm222(), STANDARD, prune_keys=["enabledPlugins.mine@local"]
    )
    assert out["enabledPlugins"] == {"pyright-lsp@claude-plugins-official": True}


def test_prune_of_an_absent_key_is_a_no_op() -> None:
    host = {"theme": "dark"}
    out = merge_settings.merge(host, STANDARD, prune_keys=["autoMode", "a.b.c"])
    assert out == merge_settings.merge(host, STANDARD)


def test_prune_hook_removes_the_hook_and_the_event_it_emptied() -> None:
    out = merge_settings.merge(vm222(), STANDARD, prune_hooks=["herdr-agent-state.sh"])
    assert "SessionStart" not in out["hooks"]
    assert out["hooks"]["Stop"] == vm222()["hooks"]["Stop"]


def test_prune_hook_keeps_its_neighbours() -> None:
    host = vm222()
    host["hooks"]["SessionStart"][0]["hooks"].append(hook("echo hello"))
    out = merge_settings.merge(host, STANDARD, prune_hooks=["herdr-agent-state.sh"])
    assert out["hooks"]["SessionStart"] == [{"hooks": [hook("echo hello")]}]


def test_a_prune_cannot_remove_what_the_standard_ships() -> None:
    """The standard is applied, then pruned — so a prune naming a standard key
    would silently unship it. That must be an error, not a quiet deletion."""
    with pytest.raises(ValueError, match="model"):
        merge_settings.merge(vm222(), STANDARD, prune_keys=["model"])
    with pytest.raises(ValueError, match="guard.py"):
        merge_settings.merge(vm222(), STANDARD, prune_hooks=["guard.py"])


def test_arguments_are_not_modified() -> None:
    host, standard = vm222(), copy.deepcopy(STANDARD)
    merge_settings.merge(host, standard, ["autoMode"], ["herdr-agent-state.sh"])
    assert host == vm222()
    assert standard == STANDARD


def test_a_second_run_changes_nothing() -> None:
    args = (STANDARD, ["autoMode"], ["herdr-agent-state.sh"])
    once = merge_settings.merge(vm222(), *args)
    assert merge_settings.merge(once, *args) == once


def run_cli(stdin: str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCRIPT), "--standard", str(STANDARD_FILE), *args],
        input=stdin,
        capture_output=True,
        text=True,
        check=False,
    )


def test_cli_merges_the_real_standard_and_prunes() -> None:
    proc = run_cli(
        json.dumps(vm222()),
        "--prune-key",
        "autoMode",
        "--prune-hook",
        "herdr-agent-state.sh",
    )
    assert proc.returncode == 0, proc.stderr
    out = json.loads(proc.stdout)
    assert out["model"] == json.loads(STANDARD_FILE.read_text())["model"]
    assert "autoMode" not in out
    assert "SessionStart" not in out["hooks"]
    assert out["theme"] == "dark"


# ── The env block ────────────────────────────────────────────────────────────
# Agents name ALIASES (`model: sonnet`), and an alias resolves per binary
# version. The fleet self-updates, so two hosts a few releases apart can run
# different models under a green `model` assert. The pins are what make an
# alias mean one thing; the two prunes remove the overrides that would beat them.

ALIAS_PINS = [
    "ANTHROPIC_DEFAULT_OPUS_MODEL",
    "ANTHROPIC_DEFAULT_SONNET_MODEL",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL",
    "ANTHROPIC_DEFAULT_FABLE_MODEL",
]
ENV_OVERRIDES = ["CLAUDE_CODE_SUBAGENT_MODEL", "ANTHROPIC_MODEL"]


def test_the_standard_pins_every_model_alias() -> None:
    env = json.loads(STANDARD_FILE.read_text()).get("env", {})
    missing = [name for name in ALIAS_PINS if not env.get(name)]
    assert not missing, f"settings.standard.json pins no model for: {missing}"


def test_the_standard_ships_no_override_that_flattens_the_agent_tiers() -> None:
    """CLAUDE_CODE_SUBAGENT_MODEL puts every subagent on one model, whatever its
    frontmatter says; ANTHROPIC_MODEL would compete with `model`."""
    env = json.loads(STANDARD_FILE.read_text()).get("env", {})
    assert not [name for name in ENV_OVERRIDES if name in env]


def test_env_merges_key_by_key() -> None:
    host = vm222() | {"env": {"MY_OWN": "1", "ANTHROPIC_DEFAULT_OPUS_MODEL": "old"}}
    standard = STANDARD | {"env": {"ANTHROPIC_DEFAULT_OPUS_MODEL": "claude-opus-5-5"}}
    out = merge_settings.merge(host, standard)
    assert out["env"] == {
        "MY_OWN": "1",
        "ANTHROPIC_DEFAULT_OPUS_MODEL": "claude-opus-5-5",
    }


def test_the_play_prunes_the_env_overrides() -> None:
    play = next(p for p in yaml.safe_load(PLAYBOOK.read_text()) if p["hosts"] == "claude_vms")["vars"]
    host = vm222() | {"env": dict.fromkeys(ENV_OVERRIDES, "claude-haiku-5-5")}
    host["env"]["MY_OWN"] = "1"
    out = merge_settings.merge(
        host,
        json.loads(STANDARD_FILE.read_text()),
        play["settings_prune_keys"],
        play["settings_prune_hooks"],
    )
    assert not [name for name in ENV_OVERRIDES if name in out["env"]]
    assert out["env"]["MY_OWN"] == "1"


def test_verify_forbids_exactly_the_env_overrides_the_deploy_prunes() -> None:
    """One decision, two files: what the deploy removes and what verify refuses."""
    prunes = next(p for p in yaml.safe_load(PLAYBOOK.read_text()) if p["hosts"] == "claude_vms")["vars"]["settings_prune_keys"]
    verify = yaml.safe_load((FILES.parent / "verify.yml").read_text())[0]["vars"]
    pruned_env = sorted(p.removeprefix("env.") for p in prunes if p.startswith("env."))
    assert pruned_env == sorted(verify["model_override_env"]) == sorted(ENV_OVERRIDES)


def test_the_standard_wires_sshself_on_bash_and_stop_on_turn_end() -> None:
    """claude-config #33's two modes. The .22-from-.22 survey the Insights report
    cites happened on a VM, and VMs get their hooks only from this file."""
    hooks = json.loads(STANDARD_FILE.read_text())["hooks"]
    bash = [
        h["command"]
        for group in hooks["PreToolUse"]
        if group.get("matcher") == "Bash"
        for h in group["hooks"]
    ]
    assert "python3 ~/.claude/hooks/guard.py sshself" in bash
    stop = [h for group in hooks.get("Stop", []) for h in group["hooks"]]
    assert stop == [hook("python3 ~/.claude/hooks/guard.py stop", timeout=960)]


def test_verify_asserts_the_stop_event_survived_the_merge() -> None:
    verify = yaml.safe_load((FILES.parent / "verify.yml").read_text())[0]
    survived = [
        t
        for t in verify["tasks"]
        if t.get("name") == "Assert the standard's settings keys survived the merge"
    ]
    assert len(survived) == 1
    assert (
        "(vm_settings.hooks | default({})).Stop is defined"
        in (survived[0]["ansible.builtin.assert"]["that"])
    )


def test_cli_fails_on_settings_it_cannot_parse() -> None:
    """A truncated settings.json must stop the play, not be replaced by the
    standard alone — that would drop every host-only key and report success."""
    proc = run_cli('{"model": ')
    assert proc.returncode != 0
    assert proc.stdout == ""


def test_cli_fails_on_settings_that_are_not_an_object() -> None:
    proc = run_cli("[]")
    assert proc.returncode != 0
    assert proc.stdout == ""


def test_the_script_stays_stdlib_only() -> None:
    """It runs under whatever python3 the control node resolves."""
    allowed = {"__future__", "argparse", "collections", "copy", "json", "sys", "typing"}
    imported = {
        line.split()[1].split(".")[0]
        for line in SCRIPT.read_text().splitlines()
        if line.startswith(("import ", "from "))
    }
    assert imported <= allowed, imported - allowed


# ── The play's wiring ────────────────────────────────────────────────────────
# The function above is only half of it: the deploy hands a host's settings to
# the script through Jinja, stdin and back through from_json, and each of those
# can mangle JSON on its own (a templated string that looks like a dict is one
# `True` away from not being JSON). So these run the REAL tasks, lifted out of
# deploy-claude-standard.yml by name, against a fixture directory.

PLAYBOOK = FILES.parent / "deploy-claude-standard.yml"
SETTINGS_TASKS = [
    "Stat the VM's existing settings.json",
    "Read the VM's existing settings.json",
    "Parse the current and the merged settings",
    "Merge the standard into the VM's settings and prune what it retired",
    "Write the merged settings",
]


def run_settings_tasks(tmp_path: Path) -> subprocess.CompletedProcess[str]:
    """Run the deploy's settings tasks with claude_home = tmp_path/claude."""
    play = next(p for p in yaml.safe_load(PLAYBOOK.read_text()) if p["hosts"] == "claude_vms")
    by_name = {t.get("name"): t for t in play["tasks"] if isinstance(t, dict)}
    missing = [n for n in SETTINGS_TASKS if n not in by_name]
    assert not missing, f"deploy-claude-standard.yml no longer has: {missing}"

    work = tmp_path / "play"
    work.mkdir(exist_ok=True)
    if not (work / "files").exists():
        (work / "files").symlink_to(FILES)
    fixture = [
        {
            "hosts": "localhost",
            "gather_facts": False,
            "vars": {
                "claude_home": str(tmp_path / "claude"),
                "settings_prune_keys": play["vars"]["settings_prune_keys"],
                "settings_prune_hooks": play["vars"]["settings_prune_hooks"],
            },
            "tasks": [by_name[n] for n in SETTINGS_TASKS],
        }
    ]
    (work / "settings.yml").write_text(yaml.safe_dump(fixture))
    return subprocess.run(
        ["ansible-playbook", "-i", "localhost,", "-c", "local", "settings.yml"],
        cwd=work,
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
    )


def test_play_merges_and_prunes_a_real_host(tmp_path: Path) -> None:
    home = tmp_path / "claude"
    home.mkdir()
    host = vm222() | {"skipWorkflowUsageWarning": False, "nothing": None}
    (home / "settings.json").write_text(json.dumps(host))

    proc = run_settings_tasks(tmp_path)
    assert proc.returncode == 0, proc.stdout + proc.stderr

    out = json.loads((home / "settings.json").read_text())
    standard = json.loads(STANDARD_FILE.read_text())
    play = next(p for p in yaml.safe_load(PLAYBOOK.read_text()) if p["hosts"] == "claude_vms")["vars"]
    assert out == merge_settings.merge(
        host, standard, play["settings_prune_keys"], play["settings_prune_hooks"]
    )
    # The dangling hook goes; autoMode stays, because user settings are the only
    # scope Claude Code reads it from.
    assert "SessionStart" not in out["hooks"]
    assert out["autoMode"] == host["autoMode"]
    assert out["extraKnownMarketplaces"] == host["extraKnownMarketplaces"]
    assert out["nothing"] is None

    again = run_settings_tasks(tmp_path)
    assert again.returncode == 0, again.stdout + again.stderr
    assert "changed=0" in again.stdout, again.stdout


def test_play_writes_the_standard_where_there_was_no_settings(tmp_path: Path) -> None:
    (tmp_path / "claude").mkdir()
    proc = run_settings_tasks(tmp_path)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    out = json.loads((tmp_path / "claude" / "settings.json").read_text())
    assert out == json.loads(STANDARD_FILE.read_text())


def test_play_fails_on_a_truncated_settings_and_leaves_it_alone(tmp_path: Path) -> None:
    home = tmp_path / "claude"
    home.mkdir()
    (home / "settings.json").write_text('{"model": ')
    proc = run_settings_tasks(tmp_path)
    assert proc.returncode != 0, proc.stdout
    assert (home / "settings.json").read_text() == '{"model": '


def test_play_fails_on_a_settings_it_cannot_read_and_leaves_it_alone(
    tmp_path: Path,
) -> None:
    """Present but unreadable is not absent. Until 2026-10-10 any slurp failure
    became `{}`, so the standard alone would have been written over the host's
    own keys and reported as a clean change."""
    home = tmp_path / "claude"
    home.mkdir()
    settings = home / "settings.json"
    settings.write_text(json.dumps(vm222()))
    settings.chmod(0)
    try:
        proc = run_settings_tasks(tmp_path)
    finally:
        settings.chmod(0o644)
    assert proc.returncode != 0, proc.stdout
    assert "Read the VM's existing settings.json" in proc.stdout
    assert "Write the merged settings" not in proc.stdout
    assert json.loads(settings.read_text()) == vm222()
