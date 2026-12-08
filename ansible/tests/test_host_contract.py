"""Tests for the watchdog's per-host contract: load, probe, judge.

The probe outputs are shaped on what the five VMs returned on 2026-12-08, and
the two failing-run journals are the real tails of tradeflow-lake-refresh on
vm-222 that day and the night before. The cases that matter most are the ones
this file exists for: a probe that stopped halfway must raise, never read as a
host with nothing wrong; and two failed runs with the same error must still be
two findings, which is the fault the 2026-12-08 report merged.
"""

import copy
import json
import sys
import time
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))


import host_contract as hc

REAL = SCRIPTS / "host_contract.json"

NOW = 1796720000  # 2026-12-08 ~09:53 CET
RUN_FAILED = 1796718347  # 2026-12-08 09:25:47 CET, the day's manual run
RUN_MONDAY = 1796680925  # 2026-12-07 23:02:05 CET

CONTRACT = {
    "hosts": {
        "vm-222": {
            "octet": 22,
            "user": "leif",
            "ports": [4002, 5432],
            "system_units": ["postgresql@16-main"],
            "user_units": ["tradeflow-recon"],
            "user_timers": {"tradeflow-lake-refresh": 60},
        },
        "vm-229": {
            "octet": 29,
            "user": "leif",
            "containers": ["aios-app", "aios-redis"],
        },
        "vm-428": {"octet": 28, "user": "leif", "reason": "dev host"},
    }
}

LOG_LIQUID = """\
2026-12-08 09:25:48 INFO    download: uv run --frozen python scripts/nightly_download.py --port 4002
2026-12-08 09:25:48 INFO    Connected
Traceback (most recent call last):
  File "/home/leif/projects/trade-flow/scripts/nightly_download.py", line 205, in main
    raise UnexpectedLiquidHours(
    )
services.trading_calendar.UnexpectedLiquidHours: liquidHours segment '20261213:2100-20261214:2000' is not a regular session: a weekday, 09:30-16:00 US/Eastern, within one date
2026-12-08 09:25:50 ERROR   Lake refresh FAILED
Traceback (most recent call last):
  File "/home/leif/projects/trade-flow/scripts/refresh_lake.py", line 120, in _run_step
    raise RuntimeError(f"{name} failed (exit {result.returncode})")
RuntimeError: download failed (exit 1)
"""

LOG_GATEWAY = """\
2026-12-07 23:06:57 ERROR   API connection failed: ConnectionRefusedError(111, "Connect call failed ('127.0.0.1', 4002)")
2026-12-07 23:06:57 ERROR   Make sure API port on TWS/IBG is open
2026-12-07 23:06:57 ERROR   Nightly download FAILED
Traceback (most recent call last):
  File "/home/leif/projects/trade-flow/src/services/gateway_probe.py", line 198, in ensure_gateway
    raise RuntimeError(
RuntimeError: IBKR gateway never accepted a connection (30 probes over ~750s) — refusing to run the chain
2026-12-07 23:06:57 ERROR   Lake refresh FAILED
Traceback (most recent call last):
RuntimeError: download failed (exit 1)
"""


def _run(
    active: str = "inactive",
    result: str = "success",
    start: int | None = RUN_MONDAY,
    load: str = "loaded",
) -> str:
    ts = f"@{start}" if start else ""
    return (
        f"run user tradeflow-lake-refresh LoadState={load} ActiveState={active} "
        f"Result={result} ExecMainStartTimestamp={ts} InactiveExitTimestamp={ts}"
    )


def probe_222(
    ports="22 111 4002 5432 6379",
    failed_system="systemd-networkd-wait-online.service",
    failed_user="",
    recon="LoadState=loaded ActiveState=active SubState=running",
    run=None,
    log="",
    extra=(),
    end=True,
):
    lines = [
        "BEGIN",
        f"ports {ports}",
        f"failed system {failed_system}",
        f"failed user {failed_user}",
        "unit system postgresql@16-main LoadState=loaded ActiveState=active SubState=exited",
        f"unit user tradeflow-recon {recon}",
        run or _run(),
    ]
    lines += [f"log user tradeflow-lake-refresh {x}" for x in log.splitlines()]
    lines += list(extra)
    if end:
        lines.append("END")
    return "\n".join(lines) + "\n"


def judge(host, text, contract=CONTRACT, now=NOW):
    return hc.judge(hc.validate(copy.deepcopy(contract)), host, text, now)


def verdicts(findings):
    return {label: (verdict, evidence) for verdict, label, evidence in findings}


def hm(epoch):
    return time.strftime("%m-%d %H:%M", time.localtime(epoch))


# --- the contract itself ------------------------------------------------------


def test_the_real_contract_loads_and_names_the_five_hosts():
    c = hc.load(REAL)
    assert sorted(h["octet"] for h in c["hosts"].values()) == [22, 24, 25, 28, 29]


def test_the_real_contract_watches_the_ib_gateway_port():
    c = hc.load(REAL)
    assert 4002 in c["hosts"]["vm-222"]["ports"]


def test_the_real_contract_keeps_what_the_watchdog_used_to_check_by_hand():
    h = hc.load(REAL)["hosts"]
    assert "tradeflow-lake-refresh" in h["vm-222"]["user_timers"]
    assert "hermes-gateway" in h["vm-225"]["user_units"]
    aios = {"aios-app", "aios-celery-worker", "aios-celery-beat", "aios-postgres"}
    assert aios | {"aios-redis"} <= set(h["vm-229"]["containers"])


@pytest.mark.parametrize(
    "mutate, needle",
    [
        (lambda h: h.update(user_unit=["x"]), "user_unit"),
        (lambda h: h.update(ports=["4002"]), "ports"),
        (lambda h: h.update(ports=[True]), "ports"),
        (lambda h: h.update(user_timers={"x": 0}), "user_timers"),
        (lambda h: h.update(user_units=["bad name; rm -rf"]), "bad name"),
        (lambda h: h.update(user_units=["-H"]), "-H"),
        (lambda h: h.pop("octet"), "octet"),
        (lambda h: h.pop("user"), "user"),
    ],
)
def test_a_malformed_host_is_refused_by_name(mutate, needle):
    c = copy.deepcopy(CONTRACT)
    mutate(c["hosts"]["vm-222"])
    with pytest.raises(hc.ContractError, match="vm-222") as e:
        hc.validate(c)
    assert needle in str(e.value)


def test_a_host_that_declares_nothing_must_say_why():
    c = copy.deepcopy(CONTRACT)
    del c["hosts"]["vm-428"]["reason"]
    with pytest.raises(hc.ContractError, match="vm-428"):
        hc.validate(c)


def test_an_empty_contract_is_refused():
    with pytest.raises(hc.ContractError):
        hc.validate({"hosts": {}})


def test_hosts_lists_name_octet_and_user():
    assert hc.hosts(hc.validate(copy.deepcopy(CONTRACT))) == [
        ("vm-222", 22, "leif"),
        ("vm-229", 29, "leif"),
        ("vm-428", 28, "leif"),
    ]


# --- the probe ----------------------------------------------------------------


def test_the_probe_asks_for_every_declared_object_and_brackets_itself():
    p = hc.probe(hc.validate(copy.deepcopy(CONTRACT)), "vm-222")
    assert "echo BEGIN" in p and p.rstrip().endswith("echo END")
    assert "tradeflow-recon" in p and "postgresql@16-main" in p
    assert "tradeflow-lake-refresh.service" in p
    assert "docker" not in p  # vm-222 declares no containers


def test_the_probe_reads_docker_only_where_containers_are_declared():
    p = hc.probe(hc.validate(copy.deepcopy(CONTRACT)), "vm-229")
    assert "docker ps" in p


def test_an_unknown_host_has_no_probe():
    with pytest.raises(hc.ContractError):
        hc.probe(hc.validate(copy.deepcopy(CONTRACT)), "vm-999")


# --- judging: a probe that did not finish is not a healthy host ---------------


def test_a_probe_without_its_end_marker_raises():
    with pytest.raises(hc.ContractError, match="END"):
        judge("vm-222", probe_222(end=False))


def test_an_empty_probe_raises():
    with pytest.raises(hc.ContractError):
        judge("vm-222", "")


def test_a_probe_missing_a_declared_unit_raises():
    text = probe_222().replace(
        "unit user tradeflow-recon LoadState=loaded ActiveState=active SubState=running\n",
        "",
    )
    with pytest.raises(hc.ContractError, match="tradeflow-recon"):
        judge("vm-222", text)


# --- judging: ports, units, containers ----------------------------------------


def test_a_healthy_host_is_all_ok_and_shows_what_it_measured():
    v = verdicts(judge("vm-222", probe_222()))
    assert v["vm-222 ports"] == ("ok", "4002 5432 listening")
    assert v["vm-222 services"][0] == "ok"
    assert "tradeflow-recon" in v["vm-222 services"][1]
    assert v["vm-222 tradeflow-lake-refresh"][0] == "ok"


def test_the_gateway_port_down_fails_and_names_the_port():
    v = verdicts(judge("vm-222", probe_222(ports="22 111 5432 6379")))
    assert v["vm-222 ports"] == ("fail", "4002 not listening (5432 listening)")


def test_unreadable_ports_fail_rather_than_read_as_all_down():
    text = probe_222().replace(
        "ports 22 111 4002 5432 6379", "error ports ss: not found"
    )
    v = verdicts(judge("vm-222", text))
    assert v["vm-222 ports"] == ("fail", "could not read: ss: not found")


def test_a_unit_that_is_not_active_fails():
    v = verdicts(
        judge(
            "vm-222",
            probe_222(recon="LoadState=loaded ActiveState=failed SubState=failed"),
        )
    )
    assert v["vm-222 services"][0] == "fail"
    assert "tradeflow-recon (user) failed" in v["vm-222 services"][1]


def test_a_unit_that_is_not_installed_fails_as_such():
    v = verdicts(
        judge(
            "vm-222",
            probe_222(recon="LoadState=not-found ActiveState=inactive SubState=dead"),
        )
    )
    assert "tradeflow-recon (user) not installed" in v["vm-222 services"][1]


def test_an_unreachable_user_manager_fails_the_units_it_holds():
    text = probe_222().replace(
        "unit user tradeflow-recon LoadState=loaded ActiveState=active SubState=running",
        "error units user: Failed to connect to bus",
    )
    v = verdicts(judge("vm-222", text))
    assert v["vm-222 services"] == (
        "fail",
        "could not read: user: Failed to connect to bus",
    )


def _probe_229(containers, end=True):
    lines = ["BEGIN", "ports 22", "failed system", "failed user", *containers]
    return "\n".join(lines + (["END"] if end else [])) + "\n"


def test_running_containers_pass():
    v = verdicts(
        judge(
            "vm-229",
            _probe_229(
                [
                    "container aios-app running Up 18 hours",
                    "container aios-redis running Up 18 hours (healthy)",
                    "container magical_franklin exited Exited (0) 8 months ago",
                ]
            ),
        )
    )
    assert v["vm-229 containers"] == ("ok", "aios-app aios-redis running")


def test_a_stopped_or_absent_container_fails():
    v = verdicts(
        judge(
            "vm-229",
            _probe_229(["container aios-app exited Exited (1) 2 hours ago"]),
        )
    )
    verdict, evidence = v["vm-229 containers"]
    assert verdict == "fail"
    assert "aios-app exited (exit 1)" in evidence
    assert "aios-redis absent" in evidence


def test_a_container_that_stays_down_reads_the_same_each_morning():
    def evidence(status):
        v = verdicts(judge("vm-229", _probe_229([f"container aios-app {status}"])))
        return v["vm-229 containers"][1]

    today = evidence("exited Exited (1) 2 hours ago")
    assert today == evidence("exited Exited (1) 26 hours ago")
    assert today == evidence("exited Exited (1) About an hour ago")
    assert "aios-app exited (exit 1)" in today
    assert "ago" not in today
    assert evidence("restarting Restarting (137) 5 seconds ago").startswith(
        "aios-app restarting (exit 137)"
    )
    assert evidence("paused Up 3 days (Paused)").startswith("aios-app paused;")


def test_an_unreadable_docker_fails():
    v = verdicts(judge("vm-229", _probe_229(["error containers permission denied"])))
    assert v["vm-229 containers"] == ("fail", "could not read: permission denied")


# --- judging: timers, the oracle that misled on 2026-12-08 --------------------


def test_a_failed_run_names_its_time_and_the_innermost_error():
    v = verdicts(
        judge(
            "vm-222",
            probe_222(
                run=_run(active="failed", result="exit-code", start=RUN_FAILED),
                log=LOG_LIQUID,
            ),
        )
    )
    verdict, evidence = v["vm-222 tradeflow-lake-refresh"]
    assert verdict == "fail"
    assert evidence.startswith(f"failed {hm(RUN_FAILED)}: ")
    assert "UnexpectedLiquidHours: liquidHours segment" in evidence


def test_two_failed_runs_with_the_same_error_are_two_findings():
    a = judge(
        "vm-222",
        probe_222(
            run=_run(active="failed", result="exit-code", start=RUN_MONDAY),
            log=LOG_LIQUID,
        ),
    )
    b = judge(
        "vm-222",
        probe_222(
            run=_run(active="failed", result="exit-code", start=RUN_FAILED),
            log=LOG_LIQUID,
        ),
    )
    ea = verdicts(a)["vm-222 tradeflow-lake-refresh"][1]
    eb = verdicts(b)["vm-222 tradeflow-lake-refresh"][1]
    assert ea != eb


def test_a_run_that_failed_before_its_main_process_is_dated_by_its_start():
    # yolo-daily on 2026-12-08 10:06: its ExecStartPre refused, so systemd
    # never set ExecMainStartTimestamp. InactiveExitTimestamp marks the run.
    run = (
        "run user tradeflow-lake-refresh LoadState=loaded ActiveState=failed "
        f"Result=exit-code ExecMainStartTimestamp= InactiveExitTimestamp=@{RUN_FAILED}"
    )
    v = verdicts(
        judge("vm-222", probe_222(run=run, log="ERROR checkout is not the pushed main"))
    )
    assert v["vm-222 tradeflow-lake-refresh"] == (
        "fail",
        f"failed {hm(RUN_FAILED)}: ERROR checkout is not the pushed main",
    )


def test_the_probe_dates_each_run_by_when_it_left_inactive():
    assert "-p InactiveExitTimestamp" in hc.probe(hc.validate(CONTRACT), "vm-222")


def test_a_failed_run_with_no_traceback_falls_back_to_its_last_error_line():
    v = verdicts(
        judge(
            "vm-222",
            probe_222(
                run=_run(active="failed", result="exit-code", start=RUN_FAILED),
                log="starting\n2026-12-08 09:25:50 ERROR   disk full\ndone\n",
            ),
        )
    )
    assert v["vm-222 tradeflow-lake-refresh"][1].endswith("ERROR   disk full")


def test_two_timers_that_cannot_be_read_each_say_so():
    c = copy.deepcopy(CONTRACT)
    c["hosts"]["vm-222"]["user_timers"]["yolo-daily"] = 26
    text = probe_222(
        run="error timer:tradeflow-lake-refresh Failed to connect to bus",
        extra=["error timer:yolo-daily No medium found"],
    )
    v = verdicts(judge("vm-222", text, contract=c))
    assert v["vm-222 tradeflow-lake-refresh"] == (
        "fail",
        "could not read: Failed to connect to bus",
    )
    assert v["vm-222 yolo-daily"] == ("fail", "could not read: No medium found")
    assert v["vm-222 services"][0] == "ok"


def test_a_run_that_is_too_old_fails_even_if_it_succeeded():
    old = NOW - 61 * 3600
    v = verdicts(judge("vm-222", probe_222(run=_run(start=old))))
    verdict, evidence = v["vm-222 tradeflow-lake-refresh"]
    assert verdict == "fail"
    assert "(61h ago), allowed 60h" in evidence


def test_a_run_in_progress_passes_until_it_overstays():
    running = verdicts(
        judge("vm-222", probe_222(run=_run(active="activating", start=NOW - 600)))
    )
    assert running["vm-222 tradeflow-lake-refresh"][0] == "ok"
    assert "running since" in running["vm-222 tradeflow-lake-refresh"][1]
    hung = verdicts(
        judge("vm-222", probe_222(run=_run(active="activating", start=NOW - 61 * 3600)))
    )
    assert hung["vm-222 tradeflow-lake-refresh"][0] == "fail"


def test_a_timer_that_never_ran_fails():
    v = verdicts(judge("vm-222", probe_222(run=_run(start=None))))
    assert v["vm-222 tradeflow-lake-refresh"] == ("fail", "has never run")


def test_a_timer_whose_service_is_not_installed_fails():
    v = verdicts(judge("vm-222", probe_222(run=_run(load="not-found"))))
    assert v["vm-222 tradeflow-lake-refresh"] == ("fail", "not installed")


# --- judging: what nobody declared --------------------------------------------


def test_an_undeclared_failed_unit_is_a_note_and_a_declared_one_is_not_repeated():
    v = verdicts(
        judge(
            "vm-222",
            probe_222(
                failed_user="tradeflow-lake-refresh.service",
                run=_run(active="failed", result="exit-code", start=RUN_FAILED),
                log=LOG_GATEWAY,
            ),
        )
    )
    assert v["vm-222 other failed units"] == (
        "note",
        "systemd-networkd-wait-online.service (system)",
    )


def test_no_undeclared_failures_reads_as_ok():
    v = verdicts(judge("vm-222", probe_222(failed_system="")))
    assert v["vm-222 other failed units"] == ("ok", "none")


def test_a_host_that_declares_nothing_says_why_and_is_still_swept():
    text = "BEGIN\nfailed system x.service\nfailed user\nEND\n"
    v = verdicts(judge("vm-428", text))
    assert v["vm-428 contract"] == ("ok", "declares nothing: dev host")
    assert v["vm-428 other failed units"] == ("note", "x.service (system)")


def test_the_gateway_journal_yields_the_gateway_error():
    assert hc.error_line(LOG_GATEWAY.splitlines()).startswith(
        "RuntimeError: IBKR gateway never accepted a connection"
    )


def test_a_journal_with_nothing_useful_says_so():
    assert hc.error_line(["starting", "done"]) == "no error line in its journal"


def test_the_cli_judges_from_stdin(tmp_path, capsys, monkeypatch):
    path = tmp_path / "c.json"
    path.write_text(json.dumps(CONTRACT))
    monkeypatch.setattr(sys, "stdin", __import__("io").StringIO(probe_222()))
    rc = hc.main(["judge", "vm-222", "--contract", str(path), "--now", str(NOW)])
    assert rc == 0
    out = capsys.readouterr().out
    assert "ok\tvm-222 ports\t4002 5432 listening" in out.splitlines()


def test_the_cli_exits_nonzero_on_an_incomplete_probe(tmp_path, capsys, monkeypatch):
    path = tmp_path / "c.json"
    path.write_text(json.dumps(CONTRACT))
    monkeypatch.setattr(sys, "stdin", __import__("io").StringIO(probe_222(end=False)))
    rc = hc.main(["judge", "vm-222", "--contract", str(path)])
    assert rc == 2
    assert "END" in capsys.readouterr().err


# --- the contract against the inventory (preflight) ---------------------------

INVENTORY = "vm-222=192.0.2.22 vm-229=192.0.2.29 vm-428=192.0.2.28\n"


def _inventory(text, tmp_path, monkeypatch):
    path = tmp_path / "c.json"
    path.write_text(json.dumps(CONTRACT))
    monkeypatch.setattr(sys, "stdin", __import__("io").StringIO(text))
    return hc.main(["inventory", "--contract", str(path)])


def test_a_contract_that_matches_the_inventory_says_how_many_agree(
    tmp_path, capsys, monkeypatch
):
    assert _inventory(INVENTORY, tmp_path, monkeypatch) == 0
    assert capsys.readouterr().out.strip() == "3 hosts agree"


def test_a_host_the_contract_lacks_is_named(tmp_path, capsys, monkeypatch):
    text = INVENTORY.strip() + " vm-230=192.0.2.30\n"
    assert _inventory(text, tmp_path, monkeypatch) == 1
    assert "vm-230: in the inventory, not in the contract" in capsys.readouterr().out


def test_a_host_the_inventory_lacks_is_named(tmp_path, capsys, monkeypatch):
    text = "vm-222=192.0.2.22 vm-229=192.0.2.29\n"
    assert _inventory(text, tmp_path, monkeypatch) == 1
    assert "vm-428: in the contract, not in the inventory" in capsys.readouterr().out


def test_an_octet_that_disagrees_is_named(tmp_path, capsys, monkeypatch):
    text = "vm-222=192.0.2.23 vm-229=192.0.2.29 vm-428=192.0.2.28\n"
    assert _inventory(text, tmp_path, monkeypatch) == 1
    out = capsys.readouterr().out
    assert "vm-222: the inventory says .23, the contract .22" in out


def test_the_count_comes_first_so_a_cut_row_still_says_how_many(
    tmp_path, capsys, monkeypatch
):
    text = "vm-222=192.0.2.22 vm-229=192.0.2.29 vm-230=192.0.2.30\n"
    assert _inventory(text, tmp_path, monkeypatch) == 1
    assert capsys.readouterr().out.startswith("2 disagree: vm-230: in the inventory")


def test_an_empty_inventory_is_not_agreement(tmp_path, capsys, monkeypatch):
    assert _inventory("\n", tmp_path, monkeypatch) == 2
    assert "no host" in capsys.readouterr().err


def test_an_inventory_line_without_an_address_is_refused(
    tmp_path, capsys, monkeypatch
):
    assert _inventory("vm-222 vm-229=192.0.2.29\n", tmp_path, monkeypatch) == 2
    assert "vm-222" in capsys.readouterr().err
