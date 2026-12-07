#!/usr/bin/env python3
"""Report how much CPU each fleet VM actually uses: the input to phase 6 sizing.

For every running VM tagged ``claude_vms`` it reads two things:

- Proxmox's own RRD history for the last week (``pvesh ... rrddata``): average,
  95th percentile and peak CPU, in cores rather than fractions;
- the guest's ``/proc/stat`` steal counter: the time its vCPUs were runnable but
  the host ran something else. Steal is what says a VM is starved; low CPU with
  high steal is a different problem from low CPU.

Each run appends one row per VM to ``history.csv`` and writes a dated Markdown
report beside it, so steal can be reported as the delta since the last run. Run
it weekly; the week view keeps finer buckets than the month view, which
averages bursts away.

A source that returns nothing raises ``UsageError`` and the run exits non-zero:
an empty series must never read as an idle VM.

Stdlib only: this runs under whatever python3 the control node resolves
(overrides house/python.md, same reason as inventory/proxmox_tag.py).

Author: Leif Naess
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import math
import os
import subprocess
import sys
from pathlib import Path

SSH = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
FIELDS = [
    "date",
    "vmid",
    "name",
    "vcpus",
    "avg",
    "p95",
    "peak",
    "btime",
    "steal",
    "total",
]
Reading = tuple[int, int, int]  # (btime, steal, total)


class UsageError(RuntimeError):
    """A source gave no usable data; never reported as an idle VM."""


def summarize_rrd(avg_points: list[dict], max_points: list[dict]) -> dict:
    """Summarise one VM's RRD series in cores.

    Args:
        avg_points: ``rrddata`` rows with ``--cf AVERAGE``.
        max_points: ``rrddata`` rows with ``--cf MAX``.

    Returns:
        ``vcpus``, ``avg`` (mean of the averages), ``p95`` and ``peak`` (from
        the max series), all in cores.

    Raises:
        UsageError: Either series holds no sample.

    Author: Leif Naess
    """
    avg = [p for p in avg_points if p.get("cpu") is not None]
    mx = [p for p in max_points if p.get("cpu") is not None]
    if not avg or not mx:
        raise UsageError(
            f"empty RRD series: {len(avg)} average and {len(mx)} max samples"
        )
    cores_avg = [p["cpu"] * p["maxcpu"] for p in avg]
    cores_max = sorted(p["cpu"] * p["maxcpu"] for p in mx)
    p95_index = max(0, math.ceil(0.95 * len(cores_max)) - 1)  # nearest rank
    return {
        "vcpus": int(mx[-1]["maxcpu"]),
        "avg": sum(cores_avg) / len(cores_avg),
        "p95": cores_max[p95_index],
        "peak": cores_max[-1],
    }


def parse_proc_stat(text: str) -> Reading:
    """Return the guest's boot time and cumulative steal and total CPU time.

    Args:
        text: ``/proc/stat``, or at least its aggregate ``cpu`` and ``btime``
            lines.

    Returns:
        ``(btime, steal, total)``: boot time in epoch seconds, and jiffies;
        total is user through steal, the guest columns excluded because
        ``user`` already contains them.

    Raises:
        UsageError: No aggregate ``cpu`` line, too few columns, or no
            ``btime``.

    Author: Leif Naess
    """
    cpu: list[int] | None = None
    btime: int | None = None
    for line in text.splitlines():
        parts = line.split()
        if parts and parts[0] == "cpu":
            if len(parts) < 9:
                raise UsageError(f"short cpu line in /proc/stat: {line!r}")
            cpu = [int(v) for v in parts[1:9]]
        elif len(parts) == 2 and parts[0] == "btime":
            btime = int(parts[1])
    if cpu is None:
        raise UsageError("no aggregate cpu line in /proc/stat")
    if btime is None:
        raise UsageError("no btime line in /proc/stat")
    return btime, cpu[7], sum(cpu)


def steal_pct(prev: Reading | None, cur: Reading) -> tuple[float, str]:
    """Steal as a percentage of CPU time, and over which span.

    The delta is used only when both readings are from the same boot (same
    ``btime``) and both counters went up; otherwise the counters belong to
    different boots and only the since-boot figure is honest.

    Args:
        prev: ``(btime, steal, total)`` from the last run, or None for none.
        cur: ``(btime, steal, total)`` now.

    Returns:
        ``(percent, "since last run")`` or ``(percent, "since boot")``.

    Raises:
        UsageError: No CPU time elapsed between the two readings.

    Author: Leif Naess
    """
    btime, steal, total = cur
    span = "since boot"
    if prev is not None and prev[0] == btime and steal >= prev[1] and total >= prev[2]:
        steal, total, span = steal - prev[1], total - prev[2], "since last run"
    if total <= 0:
        raise UsageError("no CPU time elapsed since the last reading")
    return 100.0 * steal / total, span


def _run(cmd: list[str]) -> str:
    result = subprocess.run(
        cmd, capture_output=True, text=True, timeout=60, check=False
    )
    if result.returncode != 0:
        raise UsageError(
            f"{' '.join(cmd[-2:])} exited {result.returncode}: "
            f"{result.stderr.strip()[:200]}"
        )
    return result.stdout


def _lan_prefix() -> str:
    prefix = os.environ.get("LAN_PREFIX") or (
        (Path.home() / ".config" / "lan-prefix").read_text().strip()
    )
    if prefix.count(".") != 2:
        raise UsageError(f"LAN prefix is not three octets: {prefix!r}")
    return prefix


def _pvesh(pve: str, path: str, *args: str) -> list[dict]:
    out = _run([*SSH, pve, "pvesh", "get", path, *args, "--output-format", "json"])
    return json.loads(out)


def _last_readings(history: Path) -> dict[str, Reading]:
    """The newest ``(btime, steal, total)`` per VMID in the history.

    Rows without a ``btime`` (written before reboots were detected) are
    skipped, so those VMs report since boot once.

    Author: Leif Naess
    """
    if not history.exists() or history.stat().st_size == 0:
        return {}
    last: dict[str, Reading] = {}
    with history.open(newline="") as f:
        for row in csv.DictReader(f):
            if row.get("btime"):
                last[row["vmid"]] = (
                    int(row["btime"]),
                    int(row["steal"]),
                    int(row["total"]),
                )
    return last


def collect(out_dir: Path) -> int:
    """Measure every running ``claude_vms`` VM and write the report.

    Args:
        out_dir: Directory for ``history.csv`` and the dated report.

    Returns:
        0 when every VM was measured, 1 when any source failed.

    Raises:
        UsageError: pve lists no running ``claude_vms`` VM.

    Author: Leif Naess
    """
    lan = _lan_prefix()
    pve = f"root@{lan}.11"
    vms = [
        r
        for r in _pvesh(pve, "/cluster/resources", "--type", "vm")
        if r.get("type") == "qemu"
        and r.get("status") == "running"
        and "claude_vms" in (r.get("tags") or "").split(";")
    ]
    if not vms:
        raise UsageError("no running claude_vms VM found on pve")

    out_dir.mkdir(parents=True, exist_ok=True)
    history = out_dir / "history.csv"
    last = _last_readings(history)
    now = dt.datetime.now().astimezone()
    today = now.date().isoformat()
    rows: list[dict] = []
    lines: list[str] = []
    failed = 0
    for vm in sorted(vms, key=lambda r: r["vmid"]):
        vmid, name = str(vm["vmid"]), vm.get("name", "")
        try:
            base = f"/nodes/{vm['node']}/qemu/{vmid}/rrddata"
            s = summarize_rrd(
                _pvesh(pve, base, "--timeframe", "week", "--cf", "AVERAGE"),
                _pvesh(pve, base, "--timeframe", "week", "--cf", "MAX"),
            )
            host = f"leif@{lan}.{int(vmid) % 100}"
            out = _run([*SSH, host, "hostname; grep -E '^(cpu|btime) ' /proc/stat"])
            guest, _, stat = out.partition("\n")
            # The address is derived from the VMID; a guest answering with
            # another name means the reading belongs to some other VM.
            if guest.split(".")[0] != name:
                raise UsageError(f"{host} answers as {guest!r}, not {name!r}")
            cur = parse_proc_stat(stat)
            steal, since = steal_pct(last.get(vmid), cur)
        except (
            UsageError,
            ValueError,
            KeyError,
            IndexError,
            TypeError,
            subprocess.TimeoutExpired,
        ) as e:
            failed += 1
            lines.append(f"| {vmid} | {name} | FAILED: {e} | | | | |")
            continue
        lines.append(
            f"| {vmid} | {name} | {s['vcpus']} | {s['avg']:.2f} | {s['p95']:.2f}"
            f" | {s['peak']:.2f} | {steal:.2f}% ({since}) |"
        )
        rows.append(
            {
                "date": today,
                "vmid": vmid,
                "name": name,
                "vcpus": s["vcpus"],
                "avg": f"{s['avg']:.3f}",
                "p95": f"{s['p95']:.3f}",
                "peak": f"{s['peak']:.3f}",
                "btime": cur[0],
                "steal": cur[1],
                "total": cur[2],
            }
        )

    new = not history.exists() or history.stat().st_size == 0
    with history.open("a", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        if new:
            writer.writeheader()
        writer.writerows(rows)

    report = "\n".join(
        [
            f"# VM usage, week to {today}",
            "",
            (
                "CPU in cores from Proxmox's week RRD: Avg is the mean of the bucket"
                " averages, p95 and Peak are taken over the bucket maxima. Steal is"
                " from the guest's /proc/stat."
            ),
            "",
            "| VMID | Name | vCPUs | Avg | p95 | Peak | Steal |",
            "| --- | --- | --- | --- | --- | --- | --- |",
            *lines,
            "",
        ]
    )
    report_path = out_dir / f"{today}.md"
    if report_path.exists():  # a second run today keeps the first report
        report_path = out_dir / f"{today}-{now:%H%M}.md"
    report_path.write_text(report)
    print(report)
    return 1 if failed else 0


def main() -> int:
    """Parse arguments and run the collection.

    Returns:
        The process exit code.

    Author: Leif Naess
    """
    parser = argparse.ArgumentParser(description=(__doc__ or "").splitlines()[0])
    parser.add_argument(
        "--out",
        type=Path,
        default=Path.home() / "reports" / "vm-usage",
        help="directory for history.csv and the dated report",
    )
    args = parser.parse_args()
    try:
        return collect(args.out)
    except UsageError as e:
        print(f"vm_usage: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
