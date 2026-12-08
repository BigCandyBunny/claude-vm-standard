"""The control node's Python for launchd jobs: one pin, absolute and versioned.

launchd hands its agents PATH=/usr/bin:/bin:/usr/sbin:/sbin, so the watchdog
and the insights runner name their interpreter by absolute path. Until
2026-12-08 that was Apple's /usr/bin/python3, 3.9.6 and past end of life. The
pin is now a versioned Homebrew interpreter: versioned, so a `brew upgrade` to
a newer minor cannot change the interpreter under a job; absolute, because a
PATH change selected the wrong python3 on 2026-08-01 and the run "succeeded".

The rule is written in two scripts, so this test is what keeps them agreeing.
"""

import re
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
PIN = re.compile(r"^/opt/homebrew/bin/python3\.(\d+)$")


def _watchdog_default() -> str:
    text = (SCRIPTS / "estate-watchdog.sh").read_text()
    m = re.search(r'^PY="\$\{WATCHDOG_PY:-([^}]+)\}"$', text, re.MULTILINE)
    assert m, "estate-watchdog.sh has no PY default"
    return m.group(1)


def _insights_interpreter() -> str:
    text = (SCRIPTS / "insights-report.sh").read_text()
    m = re.search(r'^PY="\$\{INSIGHTS_PY:-([^}]+)\}"$', text, re.MULTILINE)
    assert m, "insights-report.sh has no PY default"
    assert '"$PY" "$SUMMARIZER"' in text, "insights-report.sh does not use its PY"
    return m.group(1)


def test_the_watchdog_pins_a_versioned_absolute_interpreter():
    m = PIN.match(_watchdog_default())
    assert m, _watchdog_default()
    assert int(m.group(1)) >= 13


def test_the_insights_runner_pins_the_same_one():
    assert _insights_interpreter() == _watchdog_default()


def test_the_watchdog_runs_no_local_python_but_its_pin():
    text = (SCRIPTS / "estate-watchdog.sh").read_text()
    assert "| python3" not in text, "a local python3 call bypasses PY"
