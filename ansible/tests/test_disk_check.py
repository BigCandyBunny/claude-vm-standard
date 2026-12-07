"""Tests for the watchdog's disk fill and backup retention verdicts.

The fixtures are shaped on what pve and the VMs returned on 2026-12-07
(`df -Pk /` on vm-222, `pvesh get ... --output-format json` on pve). The case
that matters most is a source that returns nothing: an empty guest list or an
unreadable df must raise, never read as a clean estate.
"""

import json
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))

import disk_check as dc

DF_46 = """Filesystem     1024-blocks     Used Available Capacity Mounted on
/dev/sda1        120791536 55182444  65592708      46% /
"""

GIB = 1024**3


def _df(pct):
    return DF_46.replace("46%", f"{pct}%")


def _storage(name, used_fraction, active=1, enabled=1, total=100 * GIB):
    return {
        "storage": name,
        "type": "zfspool",
        "active": active,
        "enabled": enabled,
        "total": total,
        "used": int(total * used_fraction),
        "avail": int(total * (1 - used_fraction)),
    }


def _backup(vmid, day, size=10 * GIB, protected=None):
    b = {
        "content": "backup",
        "ctime": 1796000000 + day * 86400,
        "format": "vma.zst",
        "size": size,
        "subtype": "qemu",
        "vmid": vmid,
        "volid": f"proxmox_backup:backup/vzdump-qemu-{vmid}-2026_12_{day:02d}-21_00_00.vma.zst",
    }
    if protected is not None:
        b["protected"] = protected
    return b


def _guest(vmid, status="running"):
    return {"vmid": vmid, "type": "qemu", "status": status, "name": f"vm-{vmid}"}


JOB = {
    "all": 1,
    "enabled": 1,
    "exclude": "327",
    "id": "backup-x",
    "storage": "proxmox_backup",
}


def _by_label(findings):
    return {label: (verdict, evidence) for label, verdict, evidence in findings}


# --- fill thresholds ---------------------------------------------------------


@pytest.mark.parametrize(
    ("pct", "verdict"),
    [
        (0, "ok"),
        (79, "ok"),
        (79.9, "ok"),
        (80, "note"),
        (89.9, "note"),
        (90, "fail"),
        (100, "fail"),
    ],
)
def test_fill_verdict_warns_at_80_and_fails_at_90(pct, verdict):
    assert dc.fill_verdict(pct) == verdict


@pytest.mark.parametrize(
    ("n", "text"),
    [
        (0, "0B"),
        (512, "512B"),
        (1536, "1.5K"),
        (55182444 * 1024, "53G"),
        (9.5 * GIB, "9.5G"),
        (2 * 1024 * GIB, "2.0T"),
    ],
)
def test_human_is_1024_based_like_df_h(n, text):
    assert dc.human(int(n)) == text


# --- root fill on a VM -------------------------------------------------------


def test_root_reports_dfs_own_percentage_and_sizes():
    verdict, evidence = dc.root_finding(DF_46)
    assert verdict == "ok"
    assert evidence == "46% (53G of 115G)"


def test_root_at_85_is_a_note_and_at_93_a_failure():
    assert dc.root_finding(_df(85)) == ("note", "over 80%, now 85% (53G of 115G)")
    assert dc.root_finding(_df(93)) == ("fail", "over 90%, now 93% (53G of 115G)")


@pytest.mark.parametrize(
    "text",
    [
        "",
        "Filesystem 1024-blocks Used Available Capacity Mounted on\n",
        "garbage\nmore garbage\n",
    ],
)
def test_unreadable_df_raises_rather_than_reading_as_empty(text):
    with pytest.raises(dc.DiskCheckError):
        dc.root_finding(text)


# --- pve storage pools -------------------------------------------------------


def test_each_enabled_pool_is_its_own_finding():
    f = _by_label(
        dc.storage_findings(
            [
                _storage("fast10", 0.275),
                _storage("proxmox_backup", 0.85),
                _storage("tank10", 0.95),
            ]
        )
    )
    assert f["pve storage fast10"] == ("ok", "28% (28G of 100G)")
    assert f["pve storage proxmox_backup"][0] == "note"
    assert f["pve storage tank10"] == ("fail", "over 90%, now 95% (95G of 100G)")


def test_an_inactive_pool_fails_and_a_disabled_one_is_skipped():
    f = _by_label(
        dc.storage_findings(
            [
                _storage("proxmox_backup", 0.4, active=0),
                _storage("old", 0.99, enabled=0, active=0),
            ]
        )
    )
    assert f["pve storage proxmox_backup"][0] == "fail"
    assert "inactive" in f["pve storage proxmox_backup"][1]
    assert "pve storage old" not in f


def test_a_pool_with_no_size_fails_rather_than_reading_as_empty():
    f = _by_label(dc.storage_findings([_storage("local", 0.0, total=0)]))
    assert f["pve storage local"][0] == "fail"


def test_no_storage_at_all_raises():
    with pytest.raises(dc.DiskCheckError):
        dc.storage_findings([])


# --- backups -----------------------------------------------------------------


def test_backups_of_live_guests_are_clean():
    backups = {"proxmox_backup": [_backup(222, d) for d in range(1, 9)]}
    f = _by_label(
        dc.backup_findings(backups, [_guest(222), _guest(327, "stopped")], [JOB])
    )
    assert f["pve backups of deleted guests"][0] == "ok"
    assert f["pve backups of excluded guests"][0] == "ok"


def test_backups_of_a_deleted_vmid_are_a_note_naming_it_and_the_size():
    backups = {
        "proxmox_backup": [_backup(222, 1), _backup(101, 1), _backup(101, 2)],
        "local": [_backup(230, 3, size=5 * GIB)],
    }
    f = _by_label(dc.backup_findings(backups, [_guest(222)], [JOB]))
    verdict, evidence = f["pve backups of deleted guests"]
    assert verdict == "note"
    assert "3 backups" in evidence
    assert "101" in evidence
    assert "230" in evidence
    assert "25G" in evidence
    assert "pvesm free" in evidence


def test_an_excluded_guest_keeps_its_newest_backup_and_the_rest_are_a_note():
    backups = {"proxmox_backup": [_backup(327, 1), _backup(327, 5), _backup(327, 3)]}
    f = _by_label(dc.backup_findings(backups, [_guest(327, "stopped")], [JOB]))
    verdict, evidence = f["pve backups of excluded guests"]
    assert verdict == "note"
    assert "2 backups" in evidence
    assert "327" in evidence
    # One excluded backup, the newest, is not a finding.
    backups = {"proxmox_backup": [_backup(327, 5)]}
    f = _by_label(dc.backup_findings(backups, [_guest(327, "stopped")], [JOB]))
    assert f["pve backups of excluded guests"][0] == "ok"


def test_protected_backups_are_never_counted():
    backups = {
        "proxmox_backup": [
            _backup(101, 1, protected=1),
            _backup(327, 1, protected=1),
            _backup(327, 2),
        ]
    }
    f = _by_label(dc.backup_findings(backups, [_guest(327)], [JOB]))
    assert f["pve backups of deleted guests"][0] == "ok"
    assert f["pve backups of excluded guests"][0] == "ok"


def test_exclusions_of_a_disabled_job_do_not_count():
    backups = {"proxmox_backup": [_backup(327, 1), _backup(327, 2)]}
    f = _by_label(dc.backup_findings(backups, [_guest(327)], [{**JOB, "enabled": 0}]))
    assert f["pve backups of excluded guests"][0] == "ok"


def test_a_guest_another_job_lists_is_not_excluded():
    """Its older backups are that job's retention, not ours to free."""
    backups = {"proxmox_backup": [_backup(327, 1), _backup(327, 2)]}
    other = {"enabled": 1, "vmid": "327", "id": "backup-y", "storage": "proxmox_backup"}
    f = _by_label(dc.backup_findings(backups, [_guest(327)], [JOB, other]))
    assert f["pve backups of excluded guests"][0] == "ok"


def test_a_guest_in_a_pool_another_job_backs_up_is_not_excluded():
    backups = {"proxmox_backup": [_backup(327, 1), _backup(327, 2)]}
    pool_job = {"enabled": 1, "pool": "trading", "id": "backup-z", "storage": "proxmox_backup"}
    guests = [{**_guest(327), "pool": "trading"}]
    f = _by_label(dc.backup_findings(backups, guests, [JOB, pool_job]))
    assert f["pve backups of excluded guests"][0] == "ok"


def test_no_guests_raises_rather_than_reading_every_backup_as_orphaned():
    with pytest.raises(dc.DiskCheckError):
        dc.backup_findings({"proxmox_backup": [_backup(222, 1)]}, [], [JOB])


def test_no_active_backup_storage_is_a_note_that_nothing_was_read():
    f = _by_label(dc.backup_findings({}, [_guest(222)], [JOB]))
    assert f["pve backups of deleted guests"][0] == "note"
    assert "no active backup storage" in f["pve backups of deleted guests"][1]


# --- the CLI the watchdog calls ----------------------------------------------


def test_df_mode_exit_code_is_the_verdict(monkeypatch, capsys):
    for pct, rc in [(46, 0), (85, 75), (93, 1)]:
        monkeypatch.setattr("sys.stdin", __import__("io").StringIO(_df(pct)))
        assert dc.main(["df"]) == rc
        assert f"{pct}%" in capsys.readouterr().out


def test_df_mode_fails_on_unreadable_input(monkeypatch, capsys):
    monkeypatch.setattr("sys.stdin", __import__("io").StringIO(""))
    assert dc.main(["df"]) == 1
    assert capsys.readouterr().out.strip() != ""


def test_pve_mode_prints_one_tab_separated_line_per_finding(monkeypatch, capsys):
    envelope = {
        "storage": [_storage("fast10", 0.2), _storage("tank10", 0.95)],
        "backups": {"proxmox_backup": [_backup(222, 1), _backup(101, 1)]},
        "guests": [_guest(222)],
        "jobs": [JOB],
    }
    monkeypatch.setattr("sys.stdin", __import__("io").StringIO(json.dumps(envelope)))
    assert dc.main(["pve"]) == 0
    lines = [ln.split("\t") for ln in capsys.readouterr().out.splitlines()]
    assert all(len(ln) == 3 for ln in lines)
    got = {label: verdict for verdict, label, _ in lines}
    assert got == {
        "pve storage fast10": "ok",
        "pve storage tank10": "fail",
        "pve backups of deleted guests": "note",
        "pve backups of excluded guests": "ok",
    }


def test_an_active_backup_storage_whose_backups_were_not_read_fails(monkeypatch, capsys):
    """A probe whose pvesm listing failed sends no backups; never 'nothing to read'."""
    store = {**_storage("proxmox_backup", 0.4), "content": "backup"}
    envelope = {"storage": [store], "backups": {}, "guests": [_guest(222)], "jobs": [JOB]}
    monkeypatch.setattr("sys.stdin", __import__("io").StringIO(json.dumps(envelope)))
    assert dc.main(["pve"]) == 1
    assert "proxmox_backup" in capsys.readouterr().out


@pytest.mark.parametrize(
    "text",
    [
        "",
        "{",
        '{"storage": []}',
        '{"storage": [], "backups": {}, "guests": [], "jobs": []}',
    ],
)
def test_pve_mode_fails_loudly_on_a_broken_envelope(monkeypatch, capsys, text):
    monkeypatch.setattr("sys.stdin", __import__("io").StringIO(text))
    assert dc.main(["pve"]) == 1
    assert capsys.readouterr().out.strip() != ""


def test_an_unknown_mode_is_refused():
    assert dc.main(["nonsense"]) == 2
