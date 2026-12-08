# Watchdog: from bespoke checks to a per-host contract

Drafted 2026-12-08. Status: **approved and implemented 2026-12-08** on `feat/watchdog-host-contract`; see section 7 for what changed from the draft.

## 1. Today's finding, root-caused

Measured on .22 (`leif@vbtpro.jrc`), 2026-12-08 09:00–09:10:

| When | What happened | Evidence |
| --- | --- | --- |
| Fri 12-04 23:01 | Nightly downloaded fine (last bar 12-04 21:55), then **its real-lake test step failed** | `journalctl --user -u tradeflow-lake-refresh`: `Lake refresh OK in 3254.9s`, then `nightly real-lake tests failed (exit 1)` |
| Sat 12-05 06:40 | Watchdog: `market data ingested — FAIL`. The data *was* ingested; only the tests failed | `~/.estate-watchdog-report.md` |
| Sun 12-06 07:45 | IBC's weekly auto-restart of IB Gateway stopped at an unhandled dialog titled `Gateway`. Process alive, **port 4002 closed since** | IBC log `ibc-3.24.2_GATEWAY-1050_Wednesday.txt` ends at `detected dialog entitled: Gateway; event=Opened`; `ss -ltn` shows no 4002; `xwininfo` on `:1` shows the `Gateway` dialog open |
| Mon 12-07 06:40 | Watchdog said nothing new. The gateway was down and no check looks at it | — |
| Mon 12-07 23:01 | Nightly failed: `IBKR gateway never accepted a connection (30 probes over ~750s)` | journal |
| Tue 12-08 06:40 | Watchdog: `REPEAT since 12-05 (3d)`. **A new fault with a new cause was reported as a 3-day-old repeat** | report; `~/.estate-watchdog-findings` keyed on the message text, which did not change because no rows came in |

Also silent: `tradeflow-recon.service` is `active (running)` and has failed every reconciliation cycle since Sunday (`ConnectionRefusedError ... 4002`). systemd reports it as healthy.

**Leif's action, now:** VNC to .22 (x11vnc on `127.0.0.1:5900`, tunnel `ssh -L 5900:localhost:5900 leif@vbtpro.jrc`), read the `Gateway` dialog, log in. Then `systemctl --user start tradeflow-lake-refresh.service` on .22 to backfill Monday.

## 2. Why the watchdog keeps missing things

Three faults, each with history behind it:

1. **The host list is code.** `estate-watchdog.sh` hardcodes `VM222`, `VM225`, `AIOS_HOST`, `PVE_HOST`. 6 of its 39 commits since 2026-08-01 only add, move or drop a host (226, 230→229, 420, 421, 423, the inference VM). Ansible inventory is already the authority and the watchdog ignores it.
2. **Coverage is written one incident at a time.** 15 bespoke `check_*` functions. Of the five VMs, .24 (Jesse) has **no** service check and .22 has **one**, which reads the nightly's last `Result`. .22 runs IB Gateway, recon, Postgres, Redis and yolo-daily; none is watched.
3. **It reads records, then de-duplicates them by text.** The REPEAT machinery (#35, #36, `watchdog-findings-tests.sh`, 43 tests) exists because the check reads a record that cannot change until the job reruns. Keyed on text, it merged two different faults today.

## 3. The proposal

**Each host declares what must be true on it; the watchdog reads that one contract, live, for every host in the inventory.**

```yaml
# ansible/inventory/host_vars/vm-222.yml
watch:
  ports: [4002, 5432, 6379]                 # listening on the host
  units: [tradeflow-recon]                  # active; user units by default
  timers:
    tradeflow-lake-refresh: {max_age_h: 80} # Fri 23:01 to Tue 06:40 is 80 h
  containers: []
```

- **One evaluator**, `ansible/scripts/host_contract.py`, stdlib, with a sibling pytest file (the `disk_check.py` pattern). It takes `ansible-inventory --list` and one ssh probe per host and returns verdicts. The zsh script calls it once and prints its section.
- **Every inventory host gets `systemctl --failed`, system and user**, whether or not it declares anything. That covers the service nobody declared.
- **A failed timer's finding carries its run time and the last error line from the journal.** Today's line would have read: `tradeflow-lake-refresh failed 12-07 23:06: IBKR gateway never accepted a connection`.
- **Findings are keyed by host, object and run time, not by text.** A new run that fails is a new finding. A port that is down has no run time, so the first-seen date stays, as rule 4 in CLAUDE.md §3 allows.
- **The hosts come from the inventory.** Retiring a VM no longer needs a watchdog commit. A host with no `watch:` entry still gets its `--failed` check and a note saying it declares nothing. A missing contract must not count as a passing one.

What it would have done this week: on **Mon 06:40**, `vm-222 port 4002 not listening`. That is 16 h before the nightly failed and a full trading day earlier than today.

**The real cost:** a port probe proves the gateway is listening, not that it is logged in to the right account. The contract only knows what someone wrote down, and `--failed` does not catch a unit like recon that stays active while it fails. Recon needs to exit non-zero or expose its health. That fix belongs in trade-flow, not here.

## 4. Phases

Every phase is read-only on the VMs. The changes are to the watchdog on bb and to inventory files. Each phase is one PR, through `make check`.

| Phase | Hosts | Change | Rollback | Verification |
| --- | --- | --- | --- | --- |
| 1 | bb; reads .22 .24 .25 .28 .29 | `host_contract.py` + tests (TDD), `host_vars/*.yml` for the five VMs from a fresh read-only survey | revert the PR | pytest red → green; one manual watchdog run shows the new section with the 4002 failure (if not yet fixed) |
| 2 | bb | the watchdog calls the evaluator; findings keyed by host, object and run time; the `Result` half of `check_tradeflow_bars` is deleted, the bar delta stays as a note | revert the PR | `watchdog-findings-tests.sh` extended: a new failing run is NEW even when the text matches; `launchctl kickstart -k gui/$(id -u)/no.justresults.estate-watchdog` |
| 3 | bb | hardcoded `VM222`/`VM225` targets replaced by inventory lookups where the contract now covers them; README §watchdog synced | revert the PR | `make check-all` from bb; Hermes digest arrives the next morning |

## 5. Assumptions not verified by a command

- `host_vars/` next to a dynamic inventory script is picked up by `ansible-inventory --list` here. Ansible documents this behaviour; it has not been tested in this repo.
- What the `Gateway` dialog says. `xwd`/`import` are not installed on .22, so it was not read.
- .24's container and unit list. `jesse.home` does not resolve from bb, so .24 was not probed today. The 2026-12-07 survey says Jesse runs in docker with its own postgres and redis.
- 80 h is enough for `tradeflow-lake-refresh` across a long weekend. A Monday holiday would make it about 104 h. The alternative is to read IBKR's calendar, which `refresh_lake.py` already does.

## 6. Out of scope, for a later decision

1. **IBC on .22**: make it handle or exit on the `Gateway` dialog (`trade-flow`, `~/ibc/config.ini`).
2. **Recon's health**: exit non-zero, or report health, when every cycle fails (`trade-flow`).
3. **A total pve outage is silent.** Hermes (.25) delivers the digest and runs on the same node. Only a check off the estate would catch that, for example a hosted dead-man ping.

## 7. Outcome, 2026-12-08

Phases 1 to 3 were built as one change. What differs from the draft, and why:

- **The contract is `ansible/scripts/host_contract.json`, not `host_vars/*.yml`.** The watchdog runs
  under the system Python 3.9 with the stdlib only, which has no YAML parser. JSON also keeps the
  contract readable without ansible.
- **The hosts come from the contract file, not the live inventory.** `estate-watchdog.sh` has never
  read the inventory, on purpose: that needs a Proxmox token and ansible on `PATH`, and a watchdog
  that cannot run is worse than one that needs an edit. The contract file is now the one host list
  (`CLAUDE_HOSTS` is derived from it), so retiring a VM is one entry removed there, still by hand.
  Comparing it against `ansible-inventory --graph claude_vms` is the open follow-up.
- **`tradeflow-lake-refresh` is allowed 60 h, not 80 h.** The timer runs Mon..Fri 23:00 whatever
  the market calendar, so a holiday doesn't widen the gap. The longest healthy age at a 06:40
  check is Mon 06:40 since Fri 23:00, about 56 h.
- **Duplicates removed:** the five `aios-* running` checks (now vm-229's containers), `gateway
  active` (now vm-225's `hermes-gateway`), and the `Result` half of the bar check (now vm-222's
  timer). The bar check is renamed `bars in the lake` and reports only totals, deltas and lost rows.

Evidence:

| Check | Result |
| --- | --- |
| `python3 -m pytest ansible/tests/test_host_contract.py` | 41 passed |
| `ansible/tests/host-contract-tests.sh` | 11 passed |
| `ansible/tests/tradeflow-bars-tests.sh` | 11 passed |
| `make check` | rc 0, 517 checks (was 466) |
| mutants (run time dropped, END not required, note as ok, judge failure ignored, empty contract passing) | 5 of 5 killed |
| live watchdog run with scratch state and the push stubbed | 66 checks, 1 problem: `vm-222 tradeflow-lake-refresh — NEW — failed 12-08 09:25: ...UnexpectedLiquidHours...` |

The same live run reported, as notes, two failed units nobody had declared:
`systemd-networkd-wait-online.service` on vm-222 and `postgresql@16-main.service` on vm-224, which
is the unused default cluster beside `jesse_db`.

**Interpreter, same branch (Leif, 2026-12-08).** The launchd jobs moved off Apple's
`/usr/bin/python3` (3.9.6, end of life) to `/opt/homebrew/bin/python3.13`: absolute, because launchd
hands them no `PATH`, and versioned, so a `brew upgrade` cannot change it under them.
`estate-watchdog.sh` (`PY`) and `insights-report.sh` (`PY`, new) pin it;
`tests/test_interpreter_pin.py` fails if they disagree. `make check`: rc 0, 519 checks. A dry run
under launchd's `PATH` with the new default interpreter: 66 checks, the same one problem.

**Adversary review: NO-GO, two majors, both fixed in branch.** (1) Every timer's error line was
stored under one key, so two unreadable timers on vm-222 raised in the judge and collapsed the host to
one false "no complete answer" line, hiding its other faults. Errors are now keyed `timer:<name>`.
(2) Container evidence carried docker's relative `Status` ("2 hours ago"), so a container that
stays down would be NEW every morning. It now says `exited (exit 1)`. Minors taken: `NAME` must
start alphanumeric; a test pins that the real contract declares what the removed checks covered;
the OpenRouter check's bare `python3` now uses `PY`. A live run then showed a third fault the review
had reasoned about: `yolo-daily` failed at 10:06 in `ExecStartPre`, systemd never set
`ExecMainStartTimestamp`, and the contract said "has never run". A run is now dated by
`InactiveExitTimestamp`. `make check`: rc 0, 526 checks. Not taken: a harness that executes the
probe bash under stub binaries; an ssh command timeout (pre-existing); `error_line` finds nothing
in yolo-daily's journal ("no error line in its journal") because its refusal is not worded as an
error.

Not yet done, in order:

1. Delta review: GO (Sonnet, 2026-12-08). Commit, push and PR.
2. After merge: `launchctl kickstart -k gui/$(id -u)/no.justresults.estate-watchdog`. The agent runs
   straight from this checkout, so the 06:40 run uses whatever branch is checked out.
3. Follow-up: compare `host_contract.json` with `ansible-inventory --graph claude_vms` (preflight
   would be the place).
