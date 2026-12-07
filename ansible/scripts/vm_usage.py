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
import os
import subprocess
import sys
from pathlib import Path

SSH = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
FIELDS = ["date", "vmid", "name", "vcpus", "avg", "p95", "peak", "steal", "total"]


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
    p95_index = max(0, round(0.95 * len(cores_max)) - 1)
    return {
        "vcpus": int(mx[-1]["maxcpu"]),
        "avg": sum(cores_avg) / len(cores_avg),
        "p95": cores_max[p95_index],
        "peak": cores_max[-1],
    }


def parse_proc_stat(text: str) -> tuple[int, int]:
    """Return the guest's cumulative steal and total CPU time.

    Args:
        text: The contents of ``/proc/stat`` (the first line suffices).

    Returns:
        ``(steal, total)`` in jiffies; total is user through steal, the guest
        columns excluded because ``user`` already contains them.

    Raises:
        UsageError: No aggregate ``cpu`` line, or too few columns.

    Author: Leif Naess
    """
    for line in text.splitlines():
        parts = line.split()
        if parts and parts[0] == "cpu":
            if len(parts) < 9:
                raise UsageError(f"short cpu line in /proc/stat: {line!r}")
            values = [int(v) for v in parts[1:9]]
            return values[7], sum(values)
    raise UsageError("no aggregate cpu line in /proc/stat")


def steal_pct(prev: tuple[int, int] | None, cur: tuple[int, int]) -> float:
    """Steal as a percentage of CPU time since the last run.

    Args:
        prev: ``(steal, total)`` from the last run, or None for none.
        cur: ``(steal, total)`` now.

    Returns:
        The percentage since the last run; since boot when there is no last run
        or the counters went backwards (a reboot).

    Raises:
        UsageError: No CPU time elapsed between the two readings.

    Author: Leif Naess
    """
    steal, total = cur
    if prev is not None and total >= prev[1]:
        steal, total = steal - prev[0], total - prev[1]
    if total <= 0:
        raise UsageError("no CPU time elapsed since the last reading")
    return 100.0 * steal / total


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


def _last_readings(history: Path) -> dict[str, tuple[int, int]]:
    if not history.exists():
        return {}
    last: dict[str, tuple[int, int]] = {}
    with history.open(newline="") as f:
        for row in csv.DictReader(f):
            last[row["vmid"]] = (int(row["steal"]), int(row["total"]))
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
    today = dt.datetime.now(tz=dt.timezone.utc).date().isoformat()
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
            cur = parse_proc_stat(_run([*SSH, host, "head", "-1", "/proc/stat"]))
            steal = steal_pct(last.get(vmid), cur)
        except (UsageError, json.JSONDecodeError, subprocess.TimeoutExpired) as e:
            failed += 1
            lines.append(f"| {vmid} | {name} | FAILED: {e} | | | | |")
            continue
        since = "since last run" if vmid in last else "since boot"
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
                "steal": cur[0],
                "total": cur[1],
            }
        )

    new = not history.exists()
    with history.open("a", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        if new:
            writer.writeheader()
        writer.writerows(rows)

    report = "\n".join(
        [
            f"# VM usage, week to {today}",
            "",
            "CPU in cores from Proxmox's week RRD; steal from the guest's /proc/stat.",
            "",
            "| VMID | Name | vCPUs | Avg | p95 | Peak | Steal |",
            "| --- | --- | --- | --- | --- | --- | --- |",
            *lines,
            "",
        ]
    )
    (out_dir / f"{today}.md").write_text(report)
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
