"""Tests for the tag-derived dynamic inventory.

The parts worth testing are pure: deciding a host's address, and shaping the
result into Ansible's inventory schema. The HTTP call is a thin seam around
them and is exercised for real by `ansible-inventory --list`.
"""

import ast
import sys
from pathlib import Path

import pytest

INVENTORY = Path(__file__).resolve().parents[1] / "inventory" / "proxmox_tag.py"
sys.path.insert(0, str(INVENTORY.parent))

import proxmox_tag
from proxmox_tag import (
    address_for,
    build_inventory,
    environment_of,
    hosts_with_tag,
    linux_guests,
)


@pytest.fixture(autouse=True)
def documentation_prefix(monkeypatch: pytest.MonkeyPatch) -> None:
    """The real prefix is a fact about bb (~/.config/lan-prefix), never the repo."""
    monkeypatch.setenv("LAN_PREFIX", "192.0.2")


class TestStdlibOnly:
    """The script must run under ANY python3 that `env` happens to resolve.

    Its shebang is `#!/usr/bin/env python3`, so the interpreter depends entirely
    on PATH order — and this Mac has six python3 installs. On 2026-08-01 the
    launchd wrapper prepended /opt/homebrew/bin, whose python3 lacks `requests`;
    the script raised ModuleNotFoundError, Ansible fell back to parsing it as an
    INI file, matched zero hosts, and the playbook exited 0. A monthly patch run
    that silently patches nothing is the worst possible failure here.

    Depending only on the standard library removes the class of problem rather
    than pinning a PATH that the next brew upgrade reorders.
    """

    @staticmethod
    def _imported_top_level_modules() -> set[str]:
        tree = ast.parse(INVENTORY.read_text())
        names: set[str] = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                names.update(a.name.split(".")[0] for a in node.names)
            elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                names.add(node.module.split(".")[0])
        return names

    def test_imports_nothing_outside_the_standard_library(self) -> None:
        third_party = self._imported_top_level_modules() - set(sys.stdlib_module_names)
        assert third_party == set(), (
            f"proxmox_tag.py imports {sorted(third_party)}, which is not in the "
            "standard library — it will fail under an interpreter that lacks it"
        )


class TestAddressFor:
    """A static cloud-init address is a fact; the VMID convention is a guess."""

    def test_prefers_the_static_ipconfig0_address(self) -> None:
        cfg = {"ipconfig0": "ip=192.0.2.25/24,gw=192.0.2.1"}
        assert address_for(225, cfg) == "192.0.2.25"

    def test_strips_the_prefix_length(self) -> None:
        cfg = {"ipconfig0": "ip=192.0.2.23/24,gw=192.0.2.1"}
        assert address_for(423, cfg) == "192.0.2.23"

    def test_falls_back_to_the_vmid_convention_when_dhcp(self) -> None:
        # Gen A hosts on DHCP carry `ipconfig0: ip=dhcp`, which names no address.
        assert address_for(420, {"ipconfig0": "ip=dhcp"}) == "192.0.2.20"

    def test_falls_back_when_there_is_no_cloud_init_at_all(self) -> None:
        # Gen B has no cloud-init drive, so no ipconfig0 key exists.
        assert address_for(428, {}) == "192.0.2.28"

    def test_convention_uses_the_last_two_digits(self) -> None:
        assert address_for(229, {}) == "192.0.2.29"
        assert address_for(421, {}) == "192.0.2.21"

    def test_ipv6_only_ipconfig_falls_back(self) -> None:
        assert address_for(422, {"ipconfig0": "ip6=dhcp"}) == "192.0.2.22"

    def test_rejects_a_vmid_the_convention_cannot_describe(self) -> None:
        # A 2-digit VMID has no "last two digits after the first", and silently
        # returning a wrong address is worse than refusing.
        with pytest.raises(ValueError, match="cannot derive an address"):
            address_for(42, {})


class TestHostsWithTag:
    def test_selects_only_hosts_carrying_the_tag(self) -> None:
        vms = [
            {"vmid": 225, "tags": "claude_vms;tofu"},
            {"vmid": 229, "tags": "tofu"},
            {"vmid": 420, "tags": "claude_vms;tofu"},
            {"vmid": 327, "tags": ""},
            {"vmid": 222},
        ]
        assert [v["vmid"] for v in hosts_with_tag(vms, "claude_vms")] == [225, 420]

    def test_does_not_match_a_tag_that_merely_contains_the_name(self) -> None:
        vms = [
            {"vmid": 1, "tags": "not_claude_vms"},
            {"vmid": 2, "tags": "claude_vms_old"},
        ]
        assert hosts_with_tag(vms, "claude_vms") == []

    def test_ignores_templates(self) -> None:
        vms = [
            {"vmid": 8003, "tags": "claude_vms", "template": 1},
            {"vmid": 420, "tags": "claude_vms"},
        ]
        assert [v["vmid"] for v in hosts_with_tag(vms, "claude_vms")] == [420]


class TestBuildInventory:
    def test_emits_the_ansible_script_schema(self) -> None:
        inv = build_inventory({225: "192.0.2.25", 420: "192.0.2.20"})
        assert inv["claude_vms"]["hosts"] == ["vm-225", "vm-420"]
        assert (
            inv["claude_vms"]["vars"]["ansible_python_interpreter"]
            == "/usr/bin/python3"
        )
        assert inv["_meta"]["hostvars"]["vm-225"] == {
            "ansible_host": "192.0.2.25",
            "ansible_user": "leif",
        }

    def test_host_names_match_the_vm_NNN_convention_the_playbooks_use(self) -> None:
        inv = build_inventory({428: "192.0.2.28"})
        assert inv["claude_vms"]["hosts"] == ["vm-428"]

    def test_empty_estate_is_an_empty_group_not_a_crash(self) -> None:
        inv = build_inventory({})
        assert inv["claude_vms"]["hosts"] == []
        assert inv["_meta"]["hostvars"] == {}


class TestEnvironmentOf:
    """Class comes from the VMID range, the convention the estate actually uses.

    Not from the description prefix: descriptions rot (420 and 421 still say
    `temp-nfs-ubuntu206`, inherited from template 8001 and never updated). The
    leading digit is structural, and `ai` was renumbered 425 -> 225 in 2026-08
    precisely so it would be true.
    """

    def test_2xx_is_prod(self) -> None:
        assert environment_of(225) == "prod"
        assert environment_of(229) == "prod"
        assert environment_of(230) == "prod"

    def test_3xx_is_prod_too(self) -> None:
        # 327 win is `prod-os-win300` — a different role, same class.
        assert environment_of(327) == "prod"

    def test_4xx_is_dvlp(self) -> None:
        assert environment_of(420) == "dvlp"
        assert environment_of(428) == "dvlp"

    def test_templates_are_neither(self) -> None:
        assert environment_of(8003) == "other"

    def test_an_unrecognised_range_is_never_silently_dvlp(self) -> None:
        # Defaulting an unknown VMID to dvlp would let it be auto-rebooted.
        # Anything unrecognised must fall outside the reboot group.
        assert environment_of(555) == "other"


class TestLinuxGuests:
    def test_selects_l26_only(self) -> None:
        vms = [
            {"vmid": 225, "ostype": "l26"},
            {"vmid": 327, "ostype": "win11"},
            {"vmid": 420, "ostype": "l26"},
        ]
        assert [v["vmid"] for v in linux_guests(vms)] == [225, 420]

    def test_excludes_templates(self) -> None:
        vms = [
            {"vmid": 8003, "ostype": "l26", "template": 1},
            {"vmid": 420, "ostype": "l26"},
        ]
        assert [v["vmid"] for v in linux_guests(vms)] == [420]

    def test_excludes_stopped_guests(self) -> None:
        # A stopped VM cannot be patched; including it makes every run report
        # unreachable hosts and trains people to ignore the output.
        vms = [
            {"vmid": 222, "ostype": "l26", "status": "stopped"},
            {"vmid": 420, "ostype": "l26", "status": "running"},
        ]
        assert [v["vmid"] for v in linux_guests(vms)] == [420]

    def test_missing_ostype_is_not_assumed_linux(self) -> None:
        assert linux_guests([{"vmid": 999}]) == []

    def test_excludes_guests_outside_the_standard(self) -> None:
        # vm-326 runs Omarchy, a desktop distro with its own update flow. It is
        # not part of the VM standard; including it made the weekly verify FAIL
        # whenever that desktop was down (2026-09-25).
        vms = [
            {"vmid": 326, "ostype": "l26", "status": "running"},
            {"vmid": 420, "ostype": "l26", "status": "running"},
        ]
        assert [v["vmid"] for v in linux_guests(vms)] == [420]


class TestBuildInventoryGroups:
    def test_emits_env_groups_alongside_claude_vms(self) -> None:
        inv = build_inventory(
            {225: "192.0.2.25", 420: "192.0.2.20"},
            claude_vmids={225, 420},
            linux_vmids={225, 420, 423},
            addresses_all={
                225: "192.0.2.25",
                420: "192.0.2.20",
                423: "192.0.2.23",
            },
        )
        assert inv["claude_vms"]["hosts"] == ["vm-225", "vm-420"]
        assert inv["linux_vms"]["hosts"] == ["vm-225", "vm-420", "vm-423"]
        assert inv["prod"]["hosts"] == ["vm-225"]
        assert sorted(inv["dvlp"]["hosts"]) == ["vm-420", "vm-423"]

    def test_hostvars_cover_every_group_member(self) -> None:
        inv = build_inventory(
            {420: "192.0.2.20"},
            claude_vmids={420},
            linux_vmids={420, 423},
            addresses_all={420: "192.0.2.20", 423: "192.0.2.23"},
        )
        assert inv["_meta"]["hostvars"]["vm-423"]["ansible_host"] == "192.0.2.23"


class TestLanPrefix:
    """No address prefix in the repo, and no fallback when the machine lacks one."""

    @pytest.fixture
    def prefix_file(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
        path = tmp_path / "lan-prefix"
        monkeypatch.setattr(proxmox_tag, "PREFIX_FILE", path)
        monkeypatch.delenv("LAN_PREFIX", raising=False)
        return path

    def test_reads_the_file_when_the_environment_is_silent(self, prefix_file: Path) -> None:
        prefix_file.write_text("198.51.100\n")
        assert address_for(428, {}) == "198.51.100.28"

    def test_a_missing_file_stops_the_inventory(self, prefix_file: Path) -> None:
        # Exit non-zero naming the fix: an empty or wrong fleet must never look
        # like a successful parse (the 2026-08-01 zero-host run).
        with pytest.raises(SystemExit, match="lan-prefix"):
            address_for(428, {})

    @pytest.mark.parametrize("bad", ["", "192.0.2.0", "192.0.2.", "192.0"])
    def test_an_empty_or_malformed_file_stops_it_too(self, prefix_file: Path, bad: str) -> None:
        prefix_file.write_text(bad)
        with pytest.raises(SystemExit, match="lan-prefix"):
            address_for(428, {})

    def test_a_static_address_needs_no_prefix(self, prefix_file: Path) -> None:
        cfg = {"ipconfig0": "ip=203.0.113.25/24,gw=203.0.113.1"}
        assert address_for(225, cfg) == "203.0.113.25"


class TestEndpoint:
    def test_defaults_to_octet_11_under_the_prefix(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.delenv("PROXMOX_VE_ENDPOINT", raising=False)
        assert proxmox_tag.endpoint() == "https://192.0.2.11:8006"

    def test_the_environment_wins(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setenv("PROXMOX_VE_ENDPOINT", "https://pve.example:8006")
        assert proxmox_tag.endpoint() == "https://pve.example:8006"
