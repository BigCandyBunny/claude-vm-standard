"""gh on every machine: the provisioning play's order, and bb's monthly upgrade.

Ubuntu 24.04's archive has its own `gh`, 2.45.0. So every way of half-adding
GitHub's apt repo ends in a green install of the wrong version, and that is
what these tests hold shut. verify.yml's side is driven against stub binaries in
devtools-negative-tests.sh; the play itself needs a VM.
"""

import os
import re
import subprocess
from pathlib import Path

import pytest
import yaml

ANSIBLE = Path(__file__).resolve().parents[1]
APT = "ansible.builtin.apt"
REPO_FILE = "/etc/apt/sources.list.d/github-cli.list"
KEYRING = "/etc/apt/keyrings/githubcli-archive-keyring.gpg"
UNATTENDED = "/etc/apt/apt.conf.d/52github-cli"


@pytest.fixture(scope="module")
def play():
    plays = yaml.safe_load((ANSIBLE / "provision-devtools.yml").read_text())
    return next(p for p in plays if "pre_tasks" in p)


@pytest.fixture(scope="module")
def tasks(play):
    return play["tasks"][0]["block"]


def index_of(tasks, what, predicate):
    hits = [i for i, t in enumerate(tasks) if predicate(t)]
    assert len(hits) == 1, f"expected exactly one task that {what}, found {len(hits)}"
    return hits[0]


def writes(path):
    modules = ("ansible.builtin.copy", "ansible.builtin.get_url")
    return lambda t: any(t.get(m, {}).get("dest") == path for m in modules)


def installs_gh(t):
    return isinstance(t.get(APT), dict) and t[APT].get("name") == "gh"


def asserts_floor(t):
    return "gh_min_version" in str(t.get("ansible.builtin.assert", {}).get("that"))


def forces_refresh(t):
    apt = t.get(APT)
    return isinstance(apt, dict) and apt.get("update_cache") and "cache_valid_time" not in apt


class TestProvision:
    def test_keyring_is_pinned_by_sha256(self, play, tasks):
        t = tasks[index_of(tasks, "writes the keyring", writes(KEYRING))]
        assert t["ansible.builtin.get_url"]["checksum"] == "sha256:{{ gh_keyring_sha256 }}"
        assert re.fullmatch(r"[0-9a-f]{64}", play["vars"]["gh_keyring_sha256"])

    def test_repo_is_signed_by_that_keyring_only(self, tasks):
        t = tasks[index_of(tasks, "writes the repo", writes(REPO_FILE))]
        assert f"signed-by={KEYRING}" in t["ansible.builtin.copy"]["content"]

    def test_the_index_is_refreshed_on_what_apt_offers_not_on_a_change(self, tasks):
        """`when: repo is changed` loses the refresh for good if one run dies after
        the repo file landed: the next run sees no change and a fresh cache."""
        t = tasks[index_of(tasks, "refreshes with no cache window", forces_refresh)]
        assert "'cli.github.com' not in gh_policy.stdout" in t["when"]
        assert not any("changed" in str(c) for c in t["when"])

    def test_order_key_repo_refresh_install(self, tasks):
        order = [
            index_of(tasks, "writes the keyring", writes(KEYRING)),
            index_of(tasks, "writes the repo", writes(REPO_FILE)),
            index_of(tasks, "refreshes with no cache window", forces_refresh),
            index_of(tasks, "installs gh", installs_gh),
            index_of(tasks, "asserts the floor", asserts_floor),
        ]
        assert order == sorted(order)

    def test_gh_comes_after_every_pinned_tool(self, tasks):
        """When upstream rotates its keyring the pin fails; that must not cost a
        new host yazi, lazygit and LazyVim as well."""
        lazyvim = index_of(
            tasks, "asserts the lock", lambda t: t.get("name") == "Assert every plugin is at its locked commit"
        )
        assert index_of(tasks, "writes the keyring", writes(KEYRING)) > lazyvim

    def test_gh_is_latest_so_an_archive_copy_is_replaced(self, tasks):
        """vm-222 and vm-428 had 2.45.0; `present` would leave it there."""
        t = tasks[index_of(tasks, "installs gh", installs_gh)]
        assert t[APT]["state"] == "latest"

    def test_unattended_origin_is_validated_before_it_lands(self, tasks):
        """A syntax error in apt.conf.d breaks every apt command on the host."""
        copy = tasks[index_of(tasks, "writes the origin", writes(UNATTENDED))]["ansible.builtin.copy"]
        # Under Allowed-Origins the same value makes unattended-upgrade raise,
        # which would stop the host's security patches too.
        assert 'Unattended-Upgrade::Origins-Pattern { "site=cli.github.com"; };' in copy["content"]
        assert "apt-config" in copy["validate"]


WRAPPER = ANSIBLE / "scripts" / "monthly-update.sh"


@pytest.fixture
def run_wrapper(tmp_path):
    """Run the real wrapper with stub tools first on PATH and a throwaway HOME."""
    home = tmp_path / "home"
    (home / "projects/claude-vm-standard/ansible").mkdir(parents=True)
    (home / "Library/Logs").mkdir(parents=True)
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    calls = tmp_path / "calls"

    def stub(name, body):
        f = bin_dir / name
        f.write_text(f"#!/bin/bash\n{body}\n")
        f.chmod(0o755)

    def run(*args, brew_rc=0, playbook_rc=0):
        stub("ansible-inventory", "for i in 1 2 3 4 5; do echo \"  |--vm-$i\"; done")
        stub("ansible-playbook", f'echo "playbook $*" >>"{calls}"; exit {playbook_rc}')
        stub("brew", f'echo "brew $* cleanup_off=$HOMEBREW_NO_INSTALL_CLEANUP" >>"{calls}"; exit {brew_rc}')
        env = {
            "HOME": str(home),
            "PATH": f"{bin_dir}:/usr/bin:/bin",
            "CLAUDE_VM_ENV_FILE": os.devnull,
            "LAN_PREFIX": "192.0.2",
        }
        p = subprocess.run(["bash", str(WRAPPER), *args], env=env, capture_output=True, text=True)
        log = (home / "Library/Logs/claude-vm-update.log").read_text()
        return p.returncode, calls.read_text().splitlines(), log

    return run


class TestControlNode:
    def test_monthly_run_upgrades_gh_after_the_fleet(self, run_wrapper):
        rc, calls, _ = run_wrapper()
        assert calls == ["playbook update.yml", "brew upgrade gh cleanup_off=1"]
        assert rc == 0

    def test_a_failed_upgrade_is_logged_and_is_not_the_fleets_exit_code(self, run_wrapper):
        """The watchdog reads this exit code as "the fleet was not patched" and
        offers a re-run of the whole job. A stale gh on bb is its own check there
        (gh-current-tests.sh)."""
        rc, _, log = run_wrapper(brew_rc=1)
        assert rc == 0
        assert "gh was NOT upgraded on the control node" in log

    def test_a_failed_fleet_run_is_not_hidden_by_a_good_upgrade(self, run_wrapper):
        rc, _, _ = run_wrapper(playbook_rc=4)
        assert rc == 4

    def test_arguments_mean_a_hand_run_and_leave_brew_alone(self, run_wrapper):
        _, calls, _ = run_wrapper("--check")
        assert calls == ["playbook update.yml --check"]
