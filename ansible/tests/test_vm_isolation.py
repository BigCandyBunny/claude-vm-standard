"""No VM reaches another: the judge, the probe it sends, and verify.yml's wiring.

The separation lives in four places (keys, tailnet policy, ufw, the Proxmox
firewall) and no one of them can say whether it holds. The approved links are
named in a private file on bb, never here: the repo is public.

Addresses are 192.0.2.x and 2001:db8:: (documentation ranges).

Author: Leif Naess
"""

from __future__ import annotations

import json
import os
import socket
import stat
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest
import yaml

ANSIBLE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ANSIBLE / "scripts"))
sys.path.insert(0, str(ANSIBLE / "files"))

import isolation_probe as probe
import vm_isolation as iso

KA = "ssh-ed25519 AAAAvmA"
KB = "ssh-ed25519 AAAAvmB"
KADMIN = "ssh-ed25519 AAAAadmin"

# a tunnel's options: forwarding handed back, held to one loopback port
FWD = 'restrict,port-forwarding,command="/x"'
OPEN_ONE = 'permitopen="localhost:1"'
LISTEN_ONE = 'permitlisten="localhost:1"'


# --- authorized_keys lines ---------------------------------------------------


@pytest.mark.parametrize(
    ("line", "options", "key"),
    [
        (f"{KA} leif@a", [], KA),
        (
            f'restrict,Command="/x/y z" {KA} c',
            [("restrict", ""), ("command", "/x/y z")],
            KA,
        ),
        (
            f'command="echo \\"ssh-rsa AAAAfake\\", x",restrict {KA}',
            [("command", 'echo \\"ssh-rsa AAAAfake\\", x'), ("restrict", "")],
            KA,
        ),
        (f"  no-pty\t{KA}", [("no-pty", "")], KA),
    ],
)
def test_a_line_gives_its_options_and_key(
    line: str, options: list[tuple[str, str]], key: str
) -> None:
    assert iso.parse_authorized(line) == (options, key)


@pytest.mark.parametrize("line", ["", "   ", "# ssh-ed25519 AAAAvmA", "garbage"])
def test_a_line_without_a_key_gives_none(line: str) -> None:
    assert iso.parse_authorized(line) is None


# --- keys --------------------------------------------------------------------


def _keys(*held: str, unknown: tuple[str, ...] = ()) -> dict:
    return {"held": list(held), "unknown": list(unknown)}


def test_a_vm_that_accepts_another_vms_key_is_named() -> None:
    got = iso.key_findings(
        {"vm-901": _keys(KA), "vm-902": _keys(KB)},
        {"vm-901": [["leif", f"{KADMIN} bb"]], "vm-902": [["root", f"{KA} x"]]},
    )
    assert got == ["vm-902: root accepts a login with vm-901's key"]


def test_the_control_node_and_the_laptop_may_not_accept_one_either() -> None:
    got = iso.key_findings({"vm-901": _keys(KA)}, {"bb-laptop": [["leif", KA]]})
    assert got == ["bb-laptop: leif accepts a login with vm-901's key"]


def test_a_vm_may_accept_its_own_key_but_not_a_key_it_shares() -> None:
    own = [["leif", KA]]
    assert (
        iso.key_findings({"vm-901": _keys(KA), "vm-902": _keys(KB)}, {"vm-901": own})
        == []
    )
    got = iso.key_findings({"vm-901": _keys(KA), "vm-902": _keys(KA)}, {"vm-901": own})
    assert got == ["vm-901: leif accepts a login with vm-902's key"]


@pytest.mark.parametrize(
    ("options", "allowed"),
    [
        ('restrict,command="/x"', True),
        ("restrict", False),
        ('command="/x"', False),
        ('restrict,command="/x",port-forwarding', False),
        ('restrict,command="/x",pty', False),
        # a tunnel's shape: one port may be opened, nothing run
        (f"{FWD},{OPEN_ONE},{LISTEN_ONE}", True),
        (f'{FWD},{OPEN_ONE},permitopen="127.0.0.1:2",{LISTEN_ONE}', True),
        # permitopen does not limit -R, nor permitlisten -L
        (f"{FWD},{OPEN_ONE}", False),
        (f"{FWD},{LISTEN_ONE}", False),
        (f'{FWD},permitopen="*:*",{LISTEN_ONE}', False),
        (f'{FWD},permitopen="localhost:*",{LISTEN_ONE}', False),
        (f'{FWD},permitopen="vm-903:22",{LISTEN_ONE}', False),
        (f'{FWD},{OPEN_ONE},permitopen="vm-903:22",{LISTEN_ONE}', False),
        (f'{FWD},{OPEN_ONE},permitlisten="8080"', False),
        (f"{FWD},pty,{OPEN_ONE},{LISTEN_ONE}", False),
    ],
)
def test_only_restrict_with_one_command_lets_a_vms_key_stay(
    options: str, allowed: bool
) -> None:
    got = iso.key_findings(
        {"vm-901": _keys(KA)}, {"vm-902": [["leif", f"{options} {KA}"]]}
    )
    assert (got == []) is allowed


def test_a_private_key_that_cannot_be_read_is_a_finding() -> None:
    got = iso.key_findings({"vm-901": _keys(KA, unknown=("/home/l/.ssh/odd",))}, {})
    assert got == [
        "vm-901: cannot tell which public key belongs to /home/l/.ssh/odd, so nothing was compared with it"
    ]


# --- the private list of links ------------------------------------------------

HOSTS = ["vm-901", "vm-902", "vm-903"]


def _links(*links: tuple[str, str, int, str]) -> str:
    return json.dumps(
        [
            {"from": a, "to": b, "port": p, "net": n, "why": "test"}
            for a, b, p, n in links
        ]
    )


def test_links_load() -> None:
    got = iso.load_links(_links(("vm-901", "vm-902", 22, "lan")), HOSTS)
    assert got == [("vm-901", "vm-902", 22, "lan")]


@pytest.mark.parametrize(
    "text",
    [
        "",
        "{}",
        "not json",
        _links(("vm-901", "vm-gone", 22, "lan")),
        _links(("vm-901", "vm-902", 22, "wifi")),
        _links(("vm-901", "vm-901", 22, "lan")),
        '[{"from": "vm-901", "to": "vm-902", "net": "lan"}]',
        '[{"from": "vm-901", "to": "vm-902", "port": "22", "net": "lan"}]',
    ],
)
def test_a_link_file_that_does_not_hold_up_is_refused(text: str) -> None:
    with pytest.raises(ValueError):
        iso.load_links(text, HOSTS)


# --- what each VM is asked to try --------------------------------------------


# what a VM must reach before its silence about the others counts for anything
ROUTER = ("192.0.2.254", 53)


def _net(
    ports: list[int],
    lan: list[str],
    tailnet: list[str] | None = None,
    run_ssh: bool | None = None,
) -> dict:
    return {
        "ports": ports,
        "lan": lan,
        "tailnet": tailnet or [],
        "run_ssh": run_ssh,
        "has_tailscale": bool(tailnet),
        "router": ROUTER[0],
    }


NETS = {
    "vm-901": _net([22], ["192.0.2.1"]),
    "vm-902": _net([9000], ["192.0.2.2", "2001:db8::2"], ["100.64.0.2"], False),
}


def test_a_vm_tries_every_port_of_every_other_vm_on_every_address() -> None:
    got = iso.targets_for("vm-901", NETS, [("vm-901", "vm-902", 7443, "tailnet")])
    assert list(ROUTER) in got
    for addr in ("192.0.2.2", "2001:db8::2", "100.64.0.2"):
        # its own listener, ssh whether it listens or not, and the approved port
        for port in (22, 9000, 7443):
            assert [addr, port] in got
    assert not [t for t in got if t[0] == "192.0.2.1"]
    assert len(got) == 10


# --- reach -------------------------------------------------------------------


def _reached(*rows: tuple[str, int, str]) -> list:
    return [[*ROUTER, "open"], *[list(r) for r in rows]]


def test_nothing_reached_is_clean() -> None:
    rows = _reached(("192.0.2.2", 9000, "silent"))
    got = iso.network_findings(NETS, {"vm-901": rows, "vm-902": _reached()}, [])
    assert got == []


@pytest.mark.parametrize("answer", ["open", "refused"])
def test_an_answer_outside_the_links_is_a_finding(answer: str) -> None:
    # a refusal is an answer: the packet got through, and only the service is absent
    rows = _reached(("192.0.2.2", 9000, answer), ("2001:db8::2", 9000, answer))
    got = iso.network_findings(NETS, {"vm-901": rows, "vm-902": _reached()}, [])
    assert got == ["vm-902: answers vm-901 on port 9000 over the lan (IPv4, IPv6)"]


def test_a_link_is_approved_for_its_own_network_and_direction_only() -> None:
    links = [("vm-901", "vm-902", 9000, "lan")]
    rows = _reached(("192.0.2.2", 9000, "open"), ("100.64.0.2", 9000, "open"))
    back = _reached(("192.0.2.1", 9000, "open"))
    got = iso.network_findings(NETS, {"vm-901": rows, "vm-902": back}, links)
    assert got == [
        "vm-902: answers vm-901 on port 9000 over the tailnet (IPv4)",
        "vm-901: answers vm-902 on port 9000 over the lan (IPv4)",
    ]


def test_an_approved_link_that_no_longer_answers_is_a_finding() -> None:
    links = [("vm-901", "vm-902", 9000, "lan")]
    got = iso.network_findings(
        NETS, {"vm-901": _reached(), "vm-902": _reached()}, links
    )
    assert got == [
        "vm-902: does not answer vm-901 on port 9000 over the lan, which is an approved link: "
        "it is broken, or the list is out of date"
    ]


def test_a_vm_that_reaches_nothing_at_all_has_proved_nothing() -> None:
    rows = [[*ROUTER, "silent"], ["192.0.2.2", 9000, "silent"]]
    got = iso.network_findings(NETS, {"vm-901": rows, "vm-902": _reached()}, [])
    assert got == [
        "vm-901: cannot reach even its own router, so its silence about the others proves nothing"
    ]


def test_only_the_router_proves_that_a_vm_is_online() -> None:
    rows = [[*ROUTER, "silent"], ["192.0.2.2", 9000, "open"]]
    links = [("vm-901", "vm-902", 9000, "lan")]
    got = iso.network_findings(NETS, {"vm-901": rows, "vm-902": _reached()}, links)
    assert len(got) == 1
    assert got[0].startswith("vm-901: cannot reach even its own router")


def test_a_vm_without_a_router_has_proved_nothing_either() -> None:
    nets = {**NETS, "vm-901": {**NETS["vm-901"], "router": None}}
    assert all(None not in t for t in iso.targets_for("vm-901", nets, []))
    got = iso.network_findings(nets, {"vm-901": [], "vm-902": _reached()}, [])
    assert len(got) == 1
    assert got[0].startswith("vm-901: cannot reach even its own router")


def test_tailscale_ssh_and_a_missing_address_are_findings() -> None:
    nets = {
        "vm-901": _net([22], []),
        "vm-902": _net([22], ["192.0.2.2"], ["100.64.0.2"], True),
    }
    got = iso.network_findings(nets, {"vm-901": _reached(), "vm-902": _reached()}, [])
    assert got == [
        "vm-901: no LAN address was found, so nobody tried to reach it",
        "vm-902: Tailscale SSH is on; it ignores authorized_keys. sudo tailscale set --ssh=false",
    ]


def test_tailscale_whose_ssh_setting_cannot_be_read_is_a_finding() -> None:
    nets = {"vm-902": _net([22], ["192.0.2.2"], ["100.64.0.2"], None)}
    got = iso.network_findings(nets, {"vm-902": _reached()}, [])
    assert got == [
        "vm-902: is on the tailnet, but its Tailscale SSH setting is unknown"
    ]


# --- Proxmox -----------------------------------------------------------------


def _guest(vmid: int = 901, **over: object) -> dict:
    return {
        "vmid": vmid,
        "name": "g",
        "options": {"enable": 1, "policy_in": "DROP"},
        "nics": {"net0": True},
        **over,
    }


def _pve(*guests: dict, **over: object) -> dict:
    return {
        "service": "enabled/running",
        "cluster": {"enable": 1},
        "guests": list(guests),
        **over,
    }


def test_filtered_guests_are_clean() -> None:
    assert iso.pve_findings(_pve(_guest())) == []
    # PVE leaves policy_in out of the answer when it is the default, DROP
    assert iso.pve_findings(_pve(_guest(options={"enable": 1}))) == []


@pytest.mark.parametrize(
    ("doc", "says"),
    [
        (
            _pve(_guest(902, options={})),
            "vm-902 (g): has no firewall rules switched on",
        ),
        (
            _pve(_guest(options={"enable": 1, "policy_in": "ACCEPT"})),
            "lets everything in",
        ),
        (_pve(_guest(nics={"net0": True, "net1": False})), "net1"),
        (_pve(_guest(), cluster={}), "switched off for the whole cluster"),
        (_pve(_guest(), service="disabled/running"), "disabled/running"),
        (_pve(), "no running guest"),
    ],
)
def test_a_guest_the_firewall_does_not_cover_is_named(doc: dict, says: str) -> None:
    got = iso.pve_findings(doc)
    assert len(got) == 1
    assert says in got[0]


# --- the probe ---------------------------------------------------------------


def _keygen(path: Path, passphrase: str = "") -> str:
    subprocess.run(
        ["ssh-keygen", "-q", "-t", "ed25519", "-N", passphrase, "-f", str(path)],
        check=True,
    )
    return " ".join(Path(f"{path}.pub").read_text().split()[:2])


def test_the_probe_reads_the_key_from_the_private_half(tmp_path: Path) -> None:
    plain = _keygen(tmp_path / "id_ed25519")
    nopub = _keygen(tmp_path / "deploy")
    (tmp_path / "deploy.pub").unlink()
    # someone else's public key lying here is not a key this machine holds
    (tmp_path / "visitor.pub").write_text(KADMIN + " bb\n")
    (tmp_path / "config").write_text("Host *\n")
    got = probe.held_keys(str(tmp_path))
    assert sorted(got["held"]) == sorted([plain, nopub])
    assert got["unknown"] == []


def test_the_probe_looks_below_the_ssh_directory(tmp_path: Path) -> None:
    (tmp_path / "keys").mkdir()
    deep = _keygen(tmp_path / "keys" / "id")
    assert probe.held_keys(str(tmp_path)) == {"held": [deep], "unknown": []}


def test_the_probe_names_a_locked_key_it_cannot_identify(tmp_path: Path) -> None:
    locked = _keygen(tmp_path / "locked", "secret")
    assert probe.held_keys(str(tmp_path)) == {"held": [locked], "unknown": []}
    (tmp_path / "locked.pub").unlink()
    got = probe.held_keys(str(tmp_path))
    assert got == {"held": [], "unknown": [str(tmp_path / "locked")]}


def test_the_probe_reads_both_authorized_keys_files(tmp_path: Path) -> None:
    (tmp_path / "authorized_keys").write_text(f"# note\n\n{KA} a\n")
    (tmp_path / "authorized_keys2").write_text(f"{KB} b")
    (tmp_path / "authorized_keys.bak").write_text(f"{KADMIN} old\n")
    assert probe.authorized_lines(str(tmp_path)) == [f"{KA} a", f"{KB} b"]
    assert probe.authorized_lines(str(tmp_path / "absent")) == []


def test_the_probe_lists_the_ports_others_could_reach() -> None:
    ss = """\
LISTEN 0 4096 127.0.0.53%lo:53 0.0.0.0:*
LISTEN 0 4096 127.0.0.1:6379 0.0.0.0:*
LISTEN 0 4096 [::1]:6379 [::]:*
LISTEN 0 128 0.0.0.0:22 0.0.0.0:*
LISTEN 0 128 [::]:22 [::]:*
LISTEN 0 50 *:3001 *:*
LISTEN 0 5 [::]:3002 [::]:*
LISTEN 0 4096 100.64.0.2%tailscale0:7443 0.0.0.0:*
LISTEN 0 4096 [fd7a:115c:a1e0::2]%tailscale0:7444 [::]:*
LISTEN 0 4096 [::ffff:127.0.0.1]:8005 *:*
"""
    assert probe.listening_ports(ss) == [22, 3001, 3002, 7443, 7444]


def test_the_probe_leaves_out_tailscales_own_port_and_no_other() -> None:
    # tailscaled listens on a random port per address for its own traffic, which
    # the tailnet policy does not cover and no setting closes.
    status = json.dumps(
        {"Self": {"PeerAPIURL": ["http://100.64.0.2:40001", "http://[fd7a::2]:40003"]}}
    )
    own = probe.tailscale_ports(status)
    assert own == {40001, 40003}
    assert probe.tailscale_ports('{"Self": {}}') == set()
    ss = """\
LISTEN 0 4096 100.64.0.2%tailscale0:40001 0.0.0.0:*
LISTEN 0 4096 [fd7a::2]%tailscale0:40003 [::]:*
LISTEN 0 4096 100.64.0.2%tailscale0:40002 0.0.0.0:*
"""
    assert probe.listening_ports(ss, own) == [40002]


def test_the_probe_takes_every_card_but_the_container_bridges() -> None:
    def dev(name: str, *addrs: tuple[str, str]) -> dict:
        return {
            "ifname": name,
            "addr_info": [{"local": a, "scope": s} for a, s in addrs],
        }

    doc = [
        dev("lo", ("127.0.0.1", "host")),
        dev(
            "eth0",
            ("192.0.2.2", "global"),
            ("2001:db8::2", "global"),
            ("fe80::1", "link"),
        ),
        dev("eth1", ("198.51.100.2", "global")),
        dev("docker0", ("172.17.0.1", "global")),
        dev("br-0123456789ab", ("172.18.0.1", "global")),
        dev("veth12ab", ("172.18.0.9", "global")),
        dev("br-lan", ("203.0.113.2", "global")),
        dev("tailscale0", ("100.64.0.2", "global"), ("fd7a:115c:a1e0::2", "global")),
    ]
    assert probe.addresses(doc) == {
        "lan": ["192.0.2.2", "2001:db8::2", "198.51.100.2", "203.0.113.2"],
        "tailnet": ["100.64.0.2", "fd7a:115c:a1e0::2"],
    }


def test_the_probe_tells_open_refused_and_silent_apart() -> None:
    with socket.socket() as gone:
        gone.bind(("127.0.0.1", 0))
        down = gone.getsockname()[1]  # closed again: refuses
    with socket.socket() as srv:
        srv.bind(("127.0.0.1", 0))
        srv.listen()
        up = srv.getsockname()[1]
        got = probe.reach(
            [["127.0.0.1", up], ["127.0.0.1", down], ["192.0.2.254", 9]], timeout=0.5
        )
    assert got == [
        ["127.0.0.1", up, "open"],
        ["127.0.0.1", down, "refused"],
        ["192.0.2.254", 9, "silent"],
    ]


def test_the_probe_reads_the_firewall_flag_of_every_card() -> None:
    config = {
        "net0": "virtio=AA:BB,bridge=vmbr0,firewall=1",
        "net1": "virtio=AA:BC,bridge=vmbr0",
        "net2": "virtio=AA:BD,bridge=vmbr0,firewall=0",
        "netnotes": "x",
        "name": "g",
    }
    assert probe.firewalled_nics(config) == {"net0": True, "net1": False, "net2": False}


def _accounts(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, euid: int) -> None:
    users = []
    for uid, name, line in ((0, "root", KA), (1000, "leif", KB)):
        ssh_dir = tmp_path / name / ".ssh"
        ssh_dir.mkdir(parents=True)
        (ssh_dir / "authorized_keys").write_text(line + "\n")
        users.append(
            SimpleNamespace(pw_name=name, pw_uid=uid, pw_dir=str(tmp_path / name))
        )
    # a service account that shares root's home is not read twice
    users.append(SimpleNamespace(pw_name="svc", pw_uid=5, pw_dir=users[0].pw_dir))
    monkeypatch.setattr(probe.pwd, "getpwall", lambda: users)
    monkeypatch.setattr(probe.os, "geteuid", lambda: euid)


def test_keys_reads_every_account_as_root(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _accounts(tmp_path, monkeypatch, 0)
    held = _keygen(tmp_path / "leif" / ".ssh" / "id_ed25519")
    locked = tmp_path / "root" / ".ssh" / "locked"
    _keygen(locked, "secret")
    locked.with_suffix(".pub").unlink()
    assert probe.keys() == {
        "held": [held],
        "unknown": [str(locked)],
        "accepts": [["root", KA], ["leif", KB]],
        "root": True,
    }


def test_keys_reads_only_its_own_account_otherwise_and_says_so(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _accounts(tmp_path, monkeypatch, 1000)
    got = probe.keys()
    assert got["accepts"] == [["leif", KB]]
    assert got["root"] is False


def _commands(monkeypatch: pytest.MonkeyPatch, answers: dict[str, object]) -> None:
    def run(*cmd: str) -> str:
        got = answers[" ".join(cmd).removesuffix(" --output-format json")]
        if isinstance(got, Exception):
            raise got
        return got if isinstance(got, str) else json.dumps(got)

    monkeypatch.setattr(probe, "_run", run)


NET_COMMANDS: dict[str, object] = {
    "ss -Htln": "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\nLISTEN 0 9 100.64.0.2:40001 0.0.0.0:*\n",
    "ip -j addr": [
        {"ifname": "eth0", "addr_info": [{"local": "192.0.2.2", "scope": "global"}]}
    ],
    "ip -j route show default": [{"dst": "default", "gateway": "192.0.2.254"}],
    "tailscale debug prefs": {"RunSSH": True},
    "tailscale status --json": {"Self": {"PeerAPIURL": ["http://100.64.0.2:40001"]}},
}


def test_net_puts_the_whole_answer_together(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(probe.shutil, "which", lambda _: "/usr/bin/tailscale")
    _commands(monkeypatch, NET_COMMANDS)
    want = {"ports": [22], "lan": ["192.0.2.2"], "tailnet": [], "has_tailscale": True}
    assert probe.net() == {**want, "run_ssh": True, "router": "192.0.2.254"}

    _commands(monkeypatch, {**NET_COMMANDS, "ip -j route show default": []})
    assert probe.net()["router"] is None

    # tailscaled is down: nothing is known, and the rest still answers
    down = subprocess.CalledProcessError(1, "tailscale")
    _commands(monkeypatch, {**NET_COMMANDS, "tailscale debug prefs": down})
    assert probe.net()["run_ssh"] is None
    assert probe.net()["ports"] == [22, 40001]

    monkeypatch.setattr(probe.shutil, "which", lambda _: None)
    assert probe.net()["has_tailscale"] is False


def test_pve_reports_running_guests_only_with_their_own_cards(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    def guest(vmid: int, kind: str, status: str) -> dict:
        return {
            "vmid": vmid,
            "name": f"g{vmid}",
            "type": kind,
            "status": status,
            "node": "n",
        }

    _commands(
        monkeypatch,
        {
            "pvesh get /cluster/resources --type vm": [
                guest(901, "qemu", "running"),
                guest(902, "qemu", "stopped"),
                guest(903, "lxc", "running"),
            ],
            "pvesh get /cluster/firewall/options": {"enable": 1},
            "pvesh get /nodes/n/qemu/901/firewall/options": {"enable": 1},
            "pvesh get /nodes/n/qemu/901/config": {"net0": "virtio=A,firewall=1"},
            "pvesh get /nodes/n/lxc/903/firewall/options": {},
            "pvesh get /nodes/n/lxc/903/config": {"net0": "name=eth0"},
            "pve-firewall status": "Status: enabled/running\n",
        },
    )
    assert probe.pve() == {
        "service": "enabled/running",
        "cluster": {"enable": 1},
        "guests": [
            {
                "vmid": 901,
                "name": "g901",
                "options": {"enable": 1},
                "nics": {"net0": True},
            },
            {"vmid": 903, "name": "g903", "options": {}, "nics": {"net0": False}},
        ],
    }


# --- ssh ---------------------------------------------------------------------


def _ssh(
    monkeypatch: pytest.MonkeyPatch, rc: int = 0, out: str = "{}", err: str = ""
) -> list[list[str]]:
    asked: list[list[str]] = []

    def run(cmd: list[str], **_: object) -> SimpleNamespace:
        asked.append(cmd)
        return SimpleNamespace(returncode=rc, stdout=out, stderr=err)

    monkeypatch.setattr(iso.subprocess, "run", run)
    return asked


def test_a_vm_is_asked_as_root_and_nothing_can_prompt(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    asked = _ssh(monkeypatch)
    run = iso.ssh_runner({"leif@vm"})
    run("leif@vm", "keys")
    run("leif@laptop", "keys")
    run("leif@vm", "reach", [["192.0.2.1", 22]])
    assert asked[0][-2:] == ["leif@vm", "sudo -n python3 - keys"]
    assert asked[1][-2:] == ["leif@laptop", "python3 - keys"]
    assert asked[2][-1] == """sudo -n python3 - reach '[["192.0.2.1", 22]]'"""
    assert all("BatchMode=yes" in cmd for cmd in asked)


@pytest.mark.parametrize(
    ("err", "asleep"),
    [
        ("ssh: connect to host x port 22: Operation timed out", True),
        ("ssh: connect to host x port 22: No route to host", True),
        ("ssh: connect to host x port 22: Host is down", True),
        ("ssh: Could not resolve hostname x: nodename nor servname provided", True),
        ("leif@x: Permission denied (publickey).", False),
        ("Host key verification failed.", False),
        ("", False),
    ],
)
def test_only_a_machine_that_is_away_counts_as_asleep(
    monkeypatch: pytest.MonkeyPatch, err: str, asleep: bool
) -> None:
    _ssh(monkeypatch, rc=255, err=err)
    with pytest.raises(RuntimeError) as caught:
        iso.ssh_runner(set())("leif@x", "keys")
    assert isinstance(caught.value, iso.Unreachable) is asleep


# --- the whole check, over a fleet that answers from a table -----------------

ENDPOINT = "https://192.0.2.11:8006/"
FLEET = {
    "vm-901": {"addr": "192.0.2.1", "user": "leif"},
    "vm-902": {"addr": "192.0.2.2", "user": "leif"},
}
LAPTOP = {"bb-laptop": {"addr": "bb-laptop", "user": "leif"}}


class Fleet:
    """Answers the probe by machine and mode; a str value is a failure."""

    def __init__(self) -> None:
        clean = {"accepts": [["leif", f"{KADMIN} bb"]], "unknown": [], "root": True}
        self.answers: dict[tuple[str, str], object] = {
            ("local", "keys"): {"held": [], **clean, "root": False},
            ("leif@bb-laptop", "keys"): {"held": [], **clean, "root": False},
            ("root@192.0.2.11", "keys"): {"held": [], **clean},
            ("leif@192.0.2.1", "keys"): {"held": [KA], **clean},
            ("leif@192.0.2.2", "keys"): {"held": [KB], **clean},
            ("leif@192.0.2.1", "net"): _net([22], ["192.0.2.1"]),
            ("leif@192.0.2.2", "net"): _net([22, 9000], ["192.0.2.2"]),
            ("root@192.0.2.11", "net"): _net(
                [22, 8006], ["192.0.2.11"], ["100.64.0.11"], False
            ),
            ("root@192.0.2.11", "pve"): _pve(_guest(901), _guest(902)),
        }
        self.open: set[tuple[str, str, int]] = {
            ("leif@192.0.2.1", *ROUTER),
            ("leif@192.0.2.2", *ROUTER),
        }

    def __call__(self, where: str, mode: str, arg: list | None = None) -> object:
        if mode == "reach":
            assert arg is not None
            return [
                [a, p, "open" if (where, a, p) in self.open else "silent"]
                for a, p in arg
            ]
        got = self.answers[(where, mode)]
        if isinstance(got, str):
            raise iso.Unreachable(got) if got == "asleep" else RuntimeError(got)
        return got


def _check(fleet: Fleet, links: str = "[]", hosts: dict | None = None) -> tuple:
    return iso.check(FLEET if hosts is None else hosts, LAPTOP, links, ENDPOINT, fleet)


def test_a_closed_fleet_passes_and_says_what_was_tried() -> None:
    findings, notes, summary = _check(Fleet())
    assert findings == []
    assert notes == []
    # each VM: the other's ports (2 and 1) and the node's two, on two addresses
    assert "2 VMs asked, 11 connections tried" in summary
    assert "0 approved links" in summary


def test_each_part_of_the_check_is_wired_in() -> None:
    fleet = Fleet()
    fleet.answers[("leif@192.0.2.2", "keys")] = {
        "held": [KB],
        "unknown": [],
        "accepts": [["leif", KA]],
        "root": True,
    }
    fleet.open.add(("leif@192.0.2.1", "192.0.2.2", 9000))
    fleet.answers[("root@192.0.2.11", "pve")] = _pve(
        _guest(901), _guest(902, options={})
    )
    findings, _, _ = _check(fleet)
    assert len(findings) == 3
    assert "vm-901's key" in findings[0]
    assert "port 9000" in findings[1]
    assert "vm-902" in findings[2]


@pytest.mark.parametrize("where", ["local", "leif@bb-laptop", "root@192.0.2.11"])
def test_the_logins_of_bb_the_laptop_and_the_proxmox_node_are_judged(
    where: str,
) -> None:
    fleet = Fleet()
    fleet.answers[(where, "keys")] = {
        "held": [],
        "unknown": [],
        "accepts": [["leif", KB]],
        "root": False,
    }
    findings, _, _ = _check(fleet)
    assert len(findings) == 1
    assert "vm-902's key" in findings[0]


def test_a_sleeping_laptop_is_a_note_and_a_silent_vm_is_a_finding() -> None:
    fleet = Fleet()
    fleet.answers[("leif@bb-laptop", "keys")] = "asleep"
    findings, notes, _ = _check(fleet)
    assert findings == []
    assert notes == ["bb-laptop: not reachable now, so its logins were not checked"]

    fleet.answers[("leif@192.0.2.2", "keys")] = "asleep"
    findings, _, _ = _check(fleet)
    assert findings == ["vm-902: could not be checked: asleep"]


def test_a_laptop_that_answers_with_an_error_is_a_finding() -> None:
    fleet = Fleet()
    fleet.answers[("leif@bb-laptop", "keys")] = "no python3"
    findings, _, _ = _check(fleet)
    assert findings == ["bb-laptop: could not be checked: no python3"]


def test_the_other_vms_are_still_checked_when_one_is_down() -> None:
    fleet = Fleet()
    hosts = {**FLEET, "vm-903": {"addr": "192.0.2.3", "user": "leif"}}
    fleet.answers[("leif@192.0.2.3", "keys")] = "asleep"
    fleet.answers[("leif@192.0.2.3", "net")] = "asleep"
    fleet.open.add(("leif@192.0.2.1", "192.0.2.2", 9000))
    findings, _, _ = _check(fleet, hosts=hosts)
    assert findings == [
        "vm-903: could not be checked: asleep",
        "vm-902: answers vm-901 on port 9000 over the lan (IPv4)",
    ]


def test_the_proxmox_node_may_not_answer_a_vm() -> None:
    fleet = Fleet()
    fleet.open.add(("leif@192.0.2.1", "192.0.2.11", 8006))
    fleet.open.add(("leif@192.0.2.2", "100.64.0.11", 22))
    findings, _, summary = _check(fleet)
    assert findings == [
        "the Proxmox node: answers vm-901 on port 8006 over the lan (IPv4)",
        "the Proxmox node: answers vm-902 on port 22 over the tailnet (IPv4)",
    ]
    assert "2 VMs" in summary


def test_a_node_whose_ports_cannot_be_read_is_a_finding() -> None:
    fleet = Fleet()
    fleet.answers[("root@192.0.2.11", "net")] = "no python3"
    findings, _, _ = _check(fleet)
    assert findings == ["the Proxmox node: could not be checked: no python3"]


def test_a_node_that_lists_no_ssh_port_is_a_finding() -> None:
    # an empty port list would otherwise leave nothing to try, and pass
    fleet = Fleet()
    was = fleet.answers[("root@192.0.2.11", "net")]
    assert isinstance(was, dict)
    fleet.answers[("root@192.0.2.11", "net")] = {**was, "ports": []}
    findings, _, _ = _check(fleet)
    assert findings == [
        "the Proxmox node: does not list port 22 as open, though bb just used it"
    ]


def test_proxmox_that_does_not_answer_is_a_finding() -> None:
    fleet = Fleet()
    fleet.answers[("root@192.0.2.11", "pve")] = "permission denied"
    findings, _, _ = _check(fleet)
    assert findings == ["the Proxmox firewall: could not be checked: permission denied"]


def test_a_running_guest_outside_the_inventory_is_a_finding() -> None:
    fleet = Fleet()
    fleet.answers[("root@192.0.2.11", "pve")] = _pve(*map(_guest, (901, 902, 903)))
    findings, _, _ = _check(fleet)
    assert findings == [
        "vm-903 (g): runs outside claude_vms, so its logins and ports were not checked"
    ]


@pytest.mark.parametrize(
    ("mode", "over", "says"),
    [
        ("keys", {"accepts": []}, "lists no login key at all"),
        ("keys", {"root": False}, "did not run as root"),
        ("net", {"ports": [9000]}, "does not list port 22"),
    ],
)
def test_an_answer_that_cannot_be_true_is_a_finding(
    mode: str, over: dict, says: str
) -> None:
    # bb has just logged in there, over ssh, with a key
    fleet = Fleet()
    was = fleet.answers[("leif@192.0.2.2", mode)]
    assert isinstance(was, dict)
    fleet.answers[("leif@192.0.2.2", mode)] = {**was, **over}
    findings, _, _ = _check(fleet)
    assert len(findings) == 1
    assert findings[0].startswith("vm-902: ")
    assert says in findings[0]


@pytest.mark.parametrize(
    ("where", "name"),
    [("leif@bb-laptop", "bb-laptop"), ("root@192.0.2.11", "the Proxmox node")],
)
def test_the_laptop_and_the_node_cannot_have_no_login_key_either(
    where: str, name: str
) -> None:
    fleet = Fleet()
    was = fleet.answers[(where, "keys")]
    assert isinstance(was, dict)
    fleet.answers[(where, "keys")] = {**was, "accepts": []}
    findings, _, _ = _check(fleet)
    assert findings == [f"{name}: lists no login key at all, though bb just used one"]


def test_an_inventory_without_the_laptop_is_a_finding() -> None:
    findings, _, _ = iso.check(FLEET, {}, "[]", ENDPOINT, Fleet())
    assert findings == [
        "author_hosts: the inventory names none, so no laptop's logins were checked"
    ]


@pytest.mark.parametrize(
    ("where", "name"),
    [("leif@192.0.2.2", "vm-902"), ("root@192.0.2.11", "the Proxmox node")],
)
def test_a_machine_whose_tailscale_is_down_is_noted(where: str, name: str) -> None:
    fleet = Fleet()
    was = fleet.answers[(where, "net")]
    assert isinstance(was, dict)
    down = {"has_tailscale": True, "tailnet": [], "run_ssh": None}
    fleet.answers[(where, "net")] = {**was, **down}
    findings, notes, _ = _check(fleet)
    assert findings == []
    assert notes == [
        f"{name}: Tailscale is installed but has no address, so its tailnet side was not tried"
    ]


@pytest.mark.parametrize("hosts", [{}, {"vm-901": FLEET["vm-901"]}])
def test_fewer_than_two_vms_is_refused(hosts: dict) -> None:
    with pytest.raises(ValueError, match="at least two"):
        _check(Fleet(), hosts=hosts)


def test_an_endpoint_that_names_no_host_is_refused() -> None:
    with pytest.raises(ValueError, match="PROXMOX_VE_ENDPOINT"):
        iso.check(FLEET, LAPTOP, "[]", "", Fleet())


# --- verify.yml, run for real against a stub ssh ------------------------------

INVENTORY = """\
[claude_vms]
vm-901 ansible_host=192.0.2.1 ansible_user=leif
vm-902 ansible_host=192.0.2.2 ansible_user=leif

[author_hosts]
bb-laptop ansible_host=bb-laptop ansible_user=leif
"""

# ssh … <target> '<command>': the command's last word or two carry the mode
STUB_SSH = """\
#!{python}
import json, sys
sys.stdin.read()
where, command = sys.argv[-2], sys.argv[-1]
answers = json.load(open({answers!r}))
if where + " down" in answers:
    sys.stderr.write("connect: Operation timed out\\n"); sys.exit(255)
if " reach" in command:
    import shlex
    rows = json.loads(shlex.split(command)[-1])
    print(json.dumps([[a, p, "open" if p == 53 else "silent"] for a, p in rows]))
else:
    print(json.dumps(answers[where + " " + command.split()[-1]]))
"""


def _play(tmp_path: Path, answers: dict, links: str | None = "[]") -> tuple[int, str]:
    (tmp_path / "answers.json").write_text(json.dumps(answers))
    (tmp_path / "inv").write_text(INVENTORY)
    ssh = tmp_path / "ssh"
    ssh.write_text(
        STUB_SSH.format(python=sys.executable, answers=str(tmp_path / "answers.json"))
    )
    ssh.chmod(ssh.stat().st_mode | stat.S_IXUSR)
    (tmp_path / "home").mkdir(exist_ok=True)
    if links is not None:
        (tmp_path / "links.json").write_text(links)
    env = {
        **os.environ,
        "PATH": f"{tmp_path}:{os.environ['PATH']}",
        "PROXMOX_VE_ENDPOINT": ENDPOINT,
        "VM_ISOLATION_LINKS": str(tmp_path / "links.json"),
    }
    done = subprocess.run(
        ["ansible-playbook", "verify.yml", "--tags", "isolation"]
        + ["-i", str(tmp_path / "inv")],
        cwd=ANSIBLE,
        env=env,
        capture_output=True,
        text=True,
    )
    return done.returncode, done.stdout + done.stderr


def _canned() -> dict:
    clean = {"accepts": [["leif", f"{KADMIN} bb"]], "unknown": [], "root": True}
    return {
        "leif@bb-laptop keys": {"held": [], **clean, "root": False},
        "root@192.0.2.11 keys": {"held": [], **clean},
        "leif@192.0.2.1 keys": {"held": [KA], **clean},
        "leif@192.0.2.2 keys": {"held": [KB], **clean},
        "leif@192.0.2.1 net": _net([22], ["192.0.2.1"]),
        "leif@192.0.2.2 net": _net([22], ["192.0.2.2"]),
        "root@192.0.2.11 net": _net([22, 8006], ["192.0.2.11"]),
        "root@192.0.2.11 pve": _pve(_guest(901), _guest(902)),
    }


def test_verify_passes_a_closed_fleet(tmp_path: Path) -> None:
    rc, out = _play(tmp_path, _canned())
    assert rc == 0, out
    assert "2 VMs" in out


def test_verify_fails_on_a_finding_and_says_it(tmp_path: Path) -> None:
    answers = _canned()
    answers["leif@192.0.2.2 keys"]["accepts"] = [["root", KA]]
    rc, out = _play(tmp_path, answers)
    assert rc != 0
    assert "vm-902: root accepts a login with vm-901" in out


def test_verify_fails_when_a_vm_is_down(tmp_path: Path) -> None:
    rc, out = _play(tmp_path, {**_canned(), "leif@192.0.2.2 down": True})
    assert rc != 0
    assert "vm-902: could not be checked" in out


def test_verify_fails_without_the_private_link_file(tmp_path: Path) -> None:
    rc, out = _play(tmp_path, _canned(), links=None)
    assert rc != 0
    assert "links.json" in out


def test_the_play_runs_on_bb_and_in_the_weekly_run() -> None:
    plays = yaml.safe_load((ANSIBLE / "verify.yml").read_text())
    (play,) = [p for p in plays if p.get("tags") == ["isolation"]]
    assert play["hosts"] == "{{ verify_isolation_hosts | default('localhost') }}"
