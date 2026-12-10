"""The fleet's known_hosts file: every machine's key under its address and names.

2026-12-10: after the LAN renumber, yolo's report on vm-222 failed to reach
vm-225 with `Host key verification failed`; nothing managed host keys between
machines. `files/fleet_known_hosts.py` builds `~/.ssh/known_hosts.fleet` from
the keys Ansible reads, and refuses, rather than drops, a machine it cannot
name or a key that contradicts the one bb already trusts.

Addresses are 192.0.2.x (TEST-NET-1): the repo is public.

Author: Leif Naess
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

FILES = Path(__file__).resolve().parents[1] / "files"
sys.path.insert(0, str(FILES))

import fleet_known_hosts as fkh

PLAYBOOK = Path(__file__).resolve().parents[1] / "known-hosts.yml"
DEPLOY = Path(__file__).resolve().parents[1] / "deploy-claude-standard.yml"

K_AI = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAiAiAiAiAiAiAiAiAiAiAiAiAiAiAiAiAiAiAiAiAi"
K_VB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBvBvBvBvBvBvBvBvBvBvBvBvBvBvBvBvBvBvBvBvBv"
K_LT = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIClClClClClClClClClClClClClClClClClClClClCl"

PTR = {
    "192.0.2.22": "vbtpro.justresults.no",
    "192.0.2.25": "ai.justresults.no",
    "192.0.2.16": "bb-laptop.justresults.no",
}
FORWARD = {name: addr for addr, name in PTR.items()}


def _ptr(addr: str) -> str:
    if addr not in PTR:
        raise OSError(f"no PTR for {addr}")
    return PTR[addr]


def _forward(name: str) -> str:
    if name not in FORWARD:
        raise OSError(f"{name} does not resolve")
    return FORWARD[name]


def _none(_: str) -> set[str]:
    return set()


def test_each_machine_is_pinned_under_address_name_and_alias() -> None:
    out = fkh.build([("192.0.2.25", K_AI), ("192.0.2.22", K_VB)], _ptr, _forward, _none)
    assert out.splitlines() == [
        f"192.0.2.22,vbtpro.justresults.no,vbtpro.jrc {K_VB}",
        f"192.0.2.25,ai.justresults.no,ai.jrc {K_AI}",
    ]


def test_a_machine_given_by_name_is_resolved_and_checked_back() -> None:
    # the inventory names the laptop `bb-laptop`, not an address
    out = fkh.build([("bb-laptop", K_LT)], _ptr, _forward, _none)
    assert out.splitlines() == [
        f"192.0.2.16,bb-laptop.justresults.no,bb-laptop.jrc {K_LT}"
    ]


def test_addresses_sort_numerically_not_as_text() -> None:
    ptr = {"192.0.2.9": "a.justresults.no", "192.0.2.10": "b.justresults.no"}
    out = fkh.build(
        [("192.0.2.10", K_AI), ("192.0.2.9", K_VB)], ptr.__getitem__, _forward, _none
    )
    assert [line.split(",")[0] for line in out.splitlines()] == [
        "192.0.2.9",
        "192.0.2.10",
    ]


@pytest.mark.parametrize(
    ("machine", "match"),
    [
        (("192.0.2.25", ""), "no ed25519 key"),
        (("192.0.2.25", "ssh-rsa AAAAB3NzaC1yc2E"), "no ed25519 key"),
        (("192.0.2.99", K_AI), "PTR"),
        (("ghost", K_AI), "resolve"),
    ],
)
def test_a_machine_that_cannot_be_pinned_is_refused(
    machine: tuple[str, str], match: str
) -> None:
    with pytest.raises(fkh.FleetKeyError, match=match):
        fkh.build([machine], _ptr, _forward, _none)


def test_a_ptr_outside_the_domain_is_refused() -> None:
    ptr = {"192.0.2.25": "ai.home"}
    with pytest.raises(fkh.FleetKeyError, match="justresults.no"):
        fkh.build([("192.0.2.25", K_AI)], ptr.__getitem__, _forward, _none)


def test_a_name_whose_address_points_elsewhere_is_refused() -> None:
    forward = {"bb-laptop.justresults.no": "192.0.2.25"}  # PTR says ai
    with pytest.raises(fkh.FleetKeyError, match="bb-laptop"):
        fkh.build([("bb-laptop", K_LT)], _ptr, forward.__getitem__, _none)


@pytest.mark.parametrize(
    "anchored_as", ["192.0.2.25", "ai.justresults.no", "ai.jrc", "ai"]
)
def test_a_key_bb_already_trusts_otherwise_is_refused(anchored_as: str) -> None:
    def trusted(name: str) -> set[str]:
        return {K_VB} if name == anchored_as else set()

    with pytest.raises(fkh.FleetKeyError, match="differs"):
        fkh.build([("192.0.2.25", K_AI)], _ptr, _forward, trusted)


def test_a_key_bb_trusts_the_same_passes_and_other_types_are_ignored() -> None:
    def trusted(name: str) -> set[str]:
        return {K_AI, "ecdsa-sha2-nistp256 AAAAE2Vj"} if name == "ai" else set()

    out = fkh.build([("192.0.2.25", K_AI)], _ptr, _forward, trusted)
    assert out.splitlines() == [f"192.0.2.25,ai.justresults.no,ai.jrc {K_AI}"]


def test_a_key_bb_has_revoked_is_refused() -> None:
    def trusted(name: str) -> set[str]:
        return {f"@revoked {K_AI}"} if name == "192.0.2.25" else set()

    with pytest.raises(fkh.FleetKeyError, match="revoked"):
        fkh.build([("192.0.2.25", K_AI)], _ptr, _forward, trusted)


def test_the_same_machine_twice_is_refused() -> None:
    with pytest.raises(fkh.FleetKeyError, match="twice"):
        fkh.build([("192.0.2.25", K_AI), ("192.0.2.25", K_AI)], _ptr, _forward, _none)


def test_nothing_to_pin_is_refused() -> None:
    with pytest.raises(fkh.FleetKeyError, match="no machines"):
        fkh.build([], _ptr, _forward, _none)


def test_the_cli_exits_nonzero_with_the_reason_on_stderr(tmp_path: Path) -> None:
    kh = tmp_path / "known_hosts"
    kh.write_text("")
    r = subprocess.run(
        [sys.executable, str(FILES / "fleet_known_hosts.py"), "--trusted", str(kh)],
        input=json.dumps([["192.0.2.25", ""]]),
        capture_output=True,
        text=True,
        check=False,
    )
    assert r.returncode == 1
    assert "no ed25519 key" in r.stderr
    assert r.stdout == ""


def test_trusted_keys_are_read_through_ssh_keygen(tmp_path: Path) -> None:
    # ssh-keygen -F also finds hashed entries, which a text match would miss
    kh = tmp_path / "known_hosts"
    kh.write_text(f"ai.justresults.no {K_VB}\n")
    subprocess.run(["ssh-keygen", "-H", "-f", str(kh)], check=True, capture_output=True)
    assert "ai.justresults.no" not in kh.read_text()
    assert fkh.trusted_keys(kh)("ai.justresults.no") == {K_VB}
    assert fkh.trusted_keys(kh)("vbtpro.justresults.no") == set()


def test_a_revoked_key_is_marked_and_a_ca_key_is_not_a_host_key(tmp_path: Path) -> None:
    # Review of 17a30a9: split()[1:3] read `@revoked h ssh-ed25519 K` as
    # "h ssh-ed25519", which the ed25519 filter then dropped unseen.
    kh = tmp_path / "known_hosts"
    kh.write_text(f"@revoked 192.0.2.25 {K_AI}\n@cert-authority 192.0.2.25 {K_VB}\n")
    assert fkh.trusted_keys(kh)("192.0.2.25") == {f"@revoked {K_AI}"}


def _tasks(path: Path) -> list[dict[str, object]]:
    return [
        t for play in yaml.safe_load(path.read_text()) for t in play.get("tasks", [])
    ]


def test_the_playbook_reaches_every_machine_and_reads_every_key() -> None:
    plays = yaml.safe_load(PLAYBOOK.read_text())
    targets = {h for play in plays for h in str(play["hosts"]).split(":")}
    assert {"claude_vms", "author_hosts", "localhost"} <= targets
    gather = next(t for t in _tasks(PLAYBOOK) if "ansible.builtin.setup" in t)
    assert gather.get("delegate_facts") is True and gather.get("run_once") is True


def test_the_config_block_goes_first_and_names_both_files() -> None:
    block = next(t for t in _tasks(PLAYBOOK) if "ansible.builtin.blockinfile" in t)
    args = block["ansible.builtin.blockinfile"]
    assert isinstance(args, dict)
    assert args["insertbefore"] == "BOF"
    assert (
        "UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts.fleet"
        in args["block"]
    )
    assert "ssh -G" in args["validate"]


def test_the_deploy_does_not_import_it_so_the_author_play_stays_last() -> None:
    # a play whose every host fails ends the playbook: imported after the
    # author play, a bad laptop would skip the keys; before it, a failed build
    # (run_once) would skip the laptop. verify.yml catches drift instead.
    text = DEPLOY.read_text()
    assert "known-hosts.yml" not in text


def test_the_weekly_verify_checks_every_vm_is_pinned_and_read() -> None:
    plays = yaml.safe_load((PLAYBOOK.parent / "verify.yml").read_text())
    tagged = [p for p in plays if "known_hosts" in p.get("tags", [])]
    assert len(tagged) == 1, "verify.yml has no play tagged known_hosts"
    play = tagged[0]
    assert "claude_vms" in str(play["hosts"])
    text = yaml.safe_dump(play["tasks"])
    assert "known_hosts.fleet" in text
    assert "ssh -G" in text
    assert "ansible_ssh_host_key_ed25519_public" in text


def test_bb_is_read_on_its_own_never_in_the_delegated_loop() -> None:
    # 2026-12-10 canary: in one delegated setup loop, every item after
    # `localhost` got bb's own key (the local connection was reused); the
    # anchor refused bb-laptop's line before anything was written.
    setups = [t for t in _tasks(PLAYBOOK) if "ansible.builtin.setup" in t]
    alone = [t for t in setups if "loop" not in t]
    assert [t.get("delegate_to") for t in alone] == ["localhost"]
    assert all(t.get("delegate_facts") is True for t in setups)


def test_a_sleeping_laptop_cannot_end_the_play_but_a_silent_vm_does() -> None:
    # Review of 17a30a9: an unreachable item in a run_once task marks every
    # host failed unless ignore_errors is set (ignore_unreachable is not
    # enough), so a laptop in the VMs' loop ended the play before the warning.
    setups = [t for t in _tasks(PLAYBOOK) if "ansible.builtin.setup" in t]
    by_loop = {t["loop"]: t for t in setups if "loop" in t}
    assert set(by_loop) == {"{{ groups['claude_vms'] }}", "{{ groups['author_hosts'] }}"}
    assert by_loop["{{ groups['author_hosts'] }}"].get("ignore_errors") is True
    assert "ignore_errors" not in by_loop["{{ groups['claude_vms'] }}"]
