"""Tests for the VM usage report's pure functions.

The report decides how big each VM should be, so the case that matters is a
source that returns nothing: an empty RRD series or an unreadable /proc/stat
must raise, never read as a VM that used no CPU.
"""

import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))

import vm_usage as vu


def _pt(cpu, maxcpu=4):
    return {"time": 0, "cpu": cpu, "maxcpu": maxcpu}


def test_summary_is_in_cores_not_fractions():
    avg = [_pt(0.25), _pt(0.5)]
    mx = [_pt(0.5), _pt(1.0)]
    s = vu.summarize_rrd(avg, mx)
    assert s["vcpus"] == 4
    assert s["avg"] == pytest.approx(1.5)
    assert s["peak"] == pytest.approx(4.0)


def test_p95_is_taken_from_the_max_series():
    mx = [_pt(i / 100, maxcpu=1) for i in range(1, 101)]
    s = vu.summarize_rrd([_pt(0.1, maxcpu=1)], mx)
    assert s["p95"] == pytest.approx(0.95)


def test_points_without_cpu_are_skipped():
    # The RRD carries trailing buckets with no sample yet.
    avg = [_pt(0.5), {"time": 1}]
    mx = [_pt(0.5), {"time": 1, "cpu": None}]
    assert vu.summarize_rrd(avg, mx)["avg"] == pytest.approx(2.0)


def test_an_empty_series_raises_rather_than_reading_as_idle():
    with pytest.raises(vu.UsageError):
        vu.summarize_rrd([{"time": 1}], [_pt(0.5)])
    with pytest.raises(vu.UsageError):
        vu.summarize_rrd([_pt(0.5)], [])


PROC_STAT = """cpu  100 0 50 800 10 0 5 40 0 0
cpu0 50 0 25 400 5 0 2 20 0 0
intr 12345
"""


def test_proc_stat_gives_steal_and_total():
    # user nice system idle iowait irq softirq steal: guest columns excluded.
    assert vu.parse_proc_stat(PROC_STAT) == (40, 1005)


def test_proc_stat_without_the_cpu_line_raises():
    with pytest.raises(vu.UsageError):
        vu.parse_proc_stat("cpu0 1 2 3 4 5 6 7 8\n")


def test_steal_is_the_delta_since_the_last_run():
    assert vu.steal_pct((40, 1000), (90, 2000)) == pytest.approx(5.0)


def test_steal_without_a_previous_run_is_since_boot():
    assert vu.steal_pct(None, (40, 1000)) == pytest.approx(4.0)


def test_steal_after_a_reboot_falls_back_to_since_boot():
    # Counters reset at boot, so a smaller total than last time means a reboot.
    assert vu.steal_pct((500, 9000), (10, 1000)) == pytest.approx(1.0)


def test_steal_with_no_elapsed_time_raises():
    with pytest.raises(vu.UsageError):
        vu.steal_pct((40, 1000), (40, 1000))
