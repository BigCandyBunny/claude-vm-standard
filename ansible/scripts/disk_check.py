#!/usr/bin/env python3
"""Disk fill and backup retention verdicts for the estate watchdog.

estate-watchdog.sh fetches the raw facts over ssh and pipes them here, so the
judgement lives in one place with a test beside it:

    ssh <vm> df -Pk / | disk_check.py df     # exit 0 ok, 75 note, 1 fail
    ssh pve <probe>   | disk_check.py pve    # one "verdict<TAB>label<TAB>evidence" per finding

Fill is judged at 80% (a note) and 90% (a failure), for each VM's root and for
each enabled Proxmox storage. Backups are judged report-only: those of a VMID
that is no longer a guest, and those of a guest every backup job excludes,
beyond its newest. Both are notes, never failures, and nothing here deletes:
removing a backup is irreversible, so the note prints the command and a human
runs it. Protected backups are never counted.

Runs under the watchdog's pinned /opt/homebrew/bin/python3.13 on bb, stdlib
only, for the same reason as inventory/proxmox_tag.py: launchd hands the
watchdog no virtualenv.

Author: Leif Naess
"""

from __future__ import annotations

import json
import math
import sys

Finding = tuple[str, str, str]  # (label, verdict, evidence)

WARN_PCT = 80
PROBLEM_PCT = 90
EXIT = {"ok": 0, "note": 75, "fail": 1}
DELETED_LABEL = "pve backups of deleted guests"
EXCLUDED_LABEL = "pve backups of excluded guests"
FREE_HINT = "remove each with: pvesm free <volid> (pvesm list <storage> --vmid N)"


class DiskCheckError(RuntimeError):
    """The input could not be judged, so there is no verdict to give."""


def fill_verdict(pct: float) -> str:
    """Judge a fill percentage.

    Args:
        pct: Percent used, 0-100.

    Returns:
        "ok" below WARN_PCT, "note" below PROBLEM_PCT, else "fail".

    Author: Leif Naess
    """
    if pct >= PROBLEM_PCT:
        return "fail"
    if pct >= WARN_PCT:
        return "note"
    return "ok"


def human(n_bytes: int) -> str:
    """Format a byte count 1024-based, as `df -h` does.

    Args:
        n_bytes: Size in bytes.

    Returns:
        "512B", "1.5K", "53G", "2.0T": one decimal below 10, none above.

    Author: Leif Naess
    """
    if n_bytes < 1024:
        return f"{n_bytes}B"
    value = float(n_bytes)
    unit = "B"
    for unit in ("K", "M", "G", "T"):
        value /= 1024
        if value < 1024:
            break
    return f"{value:.1f}{unit}" if value < 10 else f"{value:.0f}{unit}"


def _fill_evidence(pct: int, used: int, total: int) -> tuple[str, str]:
    """(verdict, evidence): "46% (53G of 115G)", or "over 90%, now 93% (...)".

    A finding leads with the threshold it crossed, and its moving numbers
    follow "now", which estate-watchdog.sh's finding_key normalises: a disk
    that fills further is the same finding tomorrow, one that crosses 90% is new.
    """
    verdict = fill_verdict(pct)
    numbers = f"{pct}% ({human(used)} of {human(total)})"
    if verdict == "ok":
        return verdict, numbers
    return verdict, f"over {PROBLEM_PCT if verdict == 'fail' else WARN_PCT}%, now {numbers}"


def root_finding(df_text: str) -> tuple[str, str]:
    """Judge a VM's root filesystem from `df -Pk /`.

    The verdict uses df's own Capacity column, which is the number a human
    sees on the host, not a recomputation that could disagree with it.

    Args:
        df_text: The output of `df -Pk /`.

    Returns:
        (verdict, evidence), evidence like "46% (53G of 115G)".

    Raises:
        DiskCheckError: The output has no data line or the line is malformed.

    Author: Leif Naess
    """
    lines = [ln for ln in df_text.splitlines() if ln.strip()]
    if len(lines) < 2:
        raise DiskCheckError(f"df printed no data line: {df_text.strip()[:80]!r}")
    cols = lines[-1].split()
    try:
        size_kb, used_kb, pct = int(cols[1]), int(cols[2]), int(cols[4].rstrip("%"))
    except (IndexError, ValueError) as exc:
        raise DiskCheckError(f"unreadable df line: {lines[-1][:80]!r}") from exc
    return _fill_evidence(pct, used_kb * 1024, size_kb * 1024)


def storage_findings(storage: list[dict]) -> list[Finding]:
    """Judge each enabled Proxmox storage from `pvesh get /nodes/<n>/storage`.

    Args:
        storage: The parsed JSON list.

    Returns:
        One finding per enabled storage, labelled "pve storage <name>". An
        enabled storage that is inactive (an unmounted NFS share) fails.

    Raises:
        DiskCheckError: The list is empty; a node always has `local`.

    Author: Leif Naess
    """
    if not storage:
        raise DiskCheckError("pve listed no storage at all")
    findings: list[Finding] = []
    for s in sorted(storage, key=lambda x: x["storage"]):
        if not s.get("enabled", 1):
            continue
        label = f"pve storage {s['storage']}"
        if not s.get("active"):
            findings.append((label, "fail", "enabled but inactive"))
            continue
        total, used = int(s.get("total") or 0), int(s.get("used") or 0)
        if total <= 0:
            findings.append((label, "fail", "reports no size"))
            continue
        # Rounded up, as df rounds, so 80.1% never prints as an ok 80%.
        pct = math.ceil(used * 100 / total)
        findings.append((label, *_fill_evidence(pct, used, total)))
    return findings


def _ids(value: object) -> set[int]:
    """A job's comma-separated VMID list ("327,401") as a set."""
    return {int(v) for v in str(value or "").split(",") if v.strip()}


def _excluded_vmids(jobs: list[dict], guests: list[dict]) -> set[int]:
    """VMIDs an enabled all-guests job excludes and no enabled job backs up.

    Another job reaches a guest by listing its VMID or by naming its pool; its
    older backups are then that job's retention, not ours to advise freeing.
    """
    excluded: set[int] = set()
    listed: set[int] = set()
    pools: set[str] = set()
    for job in jobs:
        if not job.get("enabled", 1):
            continue
        if job.get("all"):
            excluded |= _ids(job.get("exclude"))
        listed |= _ids(job.get("vmid"))
        if job.get("pool"):
            pools.add(str(job["pool"]))
    listed |= {int(g["vmid"]) for g in guests if g.get("pool") in pools}
    return excluded - listed


def _summary(volumes: list[dict], what: str, hint: str) -> str:
    """'3 backups of deleted VMIDs 101, 230 (25G); <hint>'."""
    vmids = ", ".join(str(v) for v in sorted({int(b["vmid"]) for b in volumes}))
    size = human(sum(int(b.get("size") or 0) for b in volumes))
    return f"{len(volumes)} backups of {what} {vmids} ({size}); {hint}"


def backup_findings(
    backups: dict[str, list[dict]], guests: list[dict], jobs: list[dict]
) -> list[Finding]:
    """Judge backup retention across every active backup storage.

    Args:
        backups: Storage name -> `pvesh .../content --content backup` list.
        guests: `pvesh get /cluster/resources --type vm` list.
        jobs: `pvesh get /cluster/backup` list.

    Returns:
        Two findings: backups of deleted guests, and backups of excluded
        guests beyond each one's newest. Notes when present, never failures.
        With no active backup storage both are notes that nothing was read:
        an inactive one is a failure of its own in storage_findings, and an
        active one left unread is refused by require_backups_read.

    Raises:
        DiskCheckError: No guests at all, which would read every backup as
            orphaned.

    Author: Leif Naess
    """
    if not guests:
        raise DiskCheckError("pve listed no guests, so no backup can be judged")
    if not backups:
        msg = "no active backup storage to read"
        return [(DELETED_LABEL, "note", msg), (EXCLUDED_LABEL, "note", msg)]

    live = {int(g["vmid"]) for g in guests}
    excluded = _excluded_vmids(jobs, guests) & live
    volumes = [b for vols in backups.values() for b in vols if not b.get("protected")]

    orphaned = [b for b in volumes if int(b["vmid"]) not in live]
    surplus: list[dict] = []
    for vmid in sorted(excluded):
        mine = sorted(
            (b for b in volumes if int(b["vmid"]) == vmid), key=lambda b: b["ctime"]
        )
        surplus.extend(mine[:-1])

    findings: list[Finding] = []
    if orphaned:
        findings.append(
            (DELETED_LABEL, "note", _summary(orphaned, "deleted VMIDs", FREE_HINT))
        )
    else:
        findings.append((DELETED_LABEL, "ok", f"none among {len(volumes)} backups"))
    if surplus:
        hint = "the newest of each is kept; " + FREE_HINT
        findings.append(
            (EXCLUDED_LABEL, "note", _summary(surplus, "excluded VMIDs", hint))
        )
    else:
        ids = ", ".join(str(v) for v in sorted(excluded)) or "none excluded"
        findings.append((EXCLUDED_LABEL, "ok", f"at most one each ({ids})"))
    return findings


def require_backups_read(storage: list[dict], backups: dict[str, list[dict]]) -> None:
    """Refuse a document missing the backups of an active backup storage.

    The probe lists backup storages with `pvesm status`, inside a `for` word
    list, where `set -e` does not reach: a failing pvesm sends no backups at
    all while pvesh succeeds. Without this, that read as "no active backup
    storage", a note, over a share full of orphans.

    Args:
        storage: `pvesh get /nodes/<n>/storage` list.
        backups: Storage name -> its backup list, as the probe sent them.

    Raises:
        DiskCheckError: An enabled, active storage holding backups is missing.

    Author: Leif Naess
    """
    missing = sorted(
        s["storage"]
        for s in storage
        if s.get("enabled", 1)
        and s.get("active")
        and "backup" in str(s.get("content", "")).split(",")
        and s["storage"] not in backups
    )
    if missing:
        raise DiskCheckError(
            f"backups of active storage {', '.join(missing)} were not read"
        )


def main(argv: list[str]) -> int:
    """Read the facts on stdin, print the verdicts.

    Args:
        argv: ["df"] or ["pve"].

    Returns:
        df: the verdict's exit code (0, 75, 1). pve: 0 when every finding was
        printed, 1 when the input could not be judged, 2 on bad usage.

    Author: Leif Naess
    """
    if argv not in (["df"], ["pve"]):
        print("usage: disk_check.py df|pve < input", file=sys.stderr)
        return 2
    text = sys.stdin.read()
    try:
        if argv == ["df"]:
            verdict, evidence = root_finding(text)
            print(evidence)
            return EXIT[verdict]
        doc = json.loads(text)
        require_backups_read(doc["storage"], doc["backups"])
        findings = storage_findings(doc["storage"]) + backup_findings(
            doc["backups"], doc["guests"], doc["jobs"]
        )
    except (DiskCheckError, ValueError, KeyError, TypeError) as exc:
        print(f"{type(exc).__name__}: {exc}")
        return 1
    for label, verdict, evidence in findings:
        print(f"{verdict}\t{label}\t{evidence}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
