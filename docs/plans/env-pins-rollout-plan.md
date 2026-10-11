# Rollout plan — the `env` alias pins (Tier B)

Pushes the `env` block now in `ansible/files/settings.standard.json` to every Claude VM, and prunes
`env.CLAUDE_CODE_SUBAGENT_MODEL` / `env.ANTHROPIC_MODEL` where a host has them. Branch
`feat/env-standard`. **Run on 2026-10-11; the result is under *Outcome* at the end.**

## Scope

Measured 2026-10-11 from bb (`ansible/scripts/preflight.sh`, 20 checks, ALL PASS; versions by
`ansible claude_vms -m shell -a "zsh -lc 'claude --version'"`):

| Host | IP | Claude Code |
| --- | --- | --- |
| vm-420 | 192.0.2.20 | 2.1.296 |
| vm-421 | 192.0.2.21 | 2.1.296 |
| vm-222 | 192.0.2.22 | 2.1.296 |
| vm-423 | 192.0.2.23 | 2.1.296 |
| vm-224 | 192.0.2.24 | 2.1.296 |
| vm-225 | 192.0.2.25 | 2.1.296 |
| vm-428 | 192.0.2.28 | 2.1.296 |
| vm-229 | 192.0.2.29 | 2.1.296 |
| vm-230 | 192.0.2.30 | 2.1.296 |

Plus, outside the playbook: bb (192.0.2.15, 2.1.296) and bb-laptop (192.0.2.16 / tailnet
100.64.0.16, 2.1.292), which take their `settings.json` from `claude-config`, not from this deploy.

The only file the deploy changes on a VM is `~/.claude/settings.json`, written with `backup: true`.

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Land the code | none | commit `feat/env-standard`, PR, CI green, merge, `git pull` on bb | `make check` rc=0 on `main` | revert the merge |
| 1 | Same pins in `claude-config` | bb | add the four `ANTHROPIC_DEFAULT_*_MODEL` keys to `~/.claude/settings.json` `env`, commit, push; `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only` | `ansible/tests/negative-tests.sh` — the agreement case still passes, now comparing five env keys | revert that commit, push, pull |
| 2 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS table | — |
| 3 | Canary, dry | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | diff shows only the `env` keys added to `settings.json` | nothing written |
| 4 | Canary, real | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420` | `ansible-playbook verify.yml --limit vm-420` green, including the three new env asserts; then the alias check below | see *Rollback* |
| 5 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | `ansible-playbook verify.yml` green on 9; a second deploy reports `changed=0` | see *Rollback* |
| 6 | Close the loop | bb | `make check-all`; `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` | `~/.vm-verify-status` is `OK`, mtime today | — |
| 7 | Laptop | bb-laptop | `ssh bb-laptop 'git -C ~/.claude pull --ff-only'` | `ssh bb-laptop 'jq .env ~/.claude/settings.json'` shows the pins | `git -C ~/.claude reset --hard @{1}` there |

**The alias check, phase 4.** This is what proves the pin does anything, as opposed to being
written. On vm-420, one small paid call per alias:

```bash
ssh leif@192.0.2.20 "zsh -lc 'claude -p --model sonnet --output-format json \"reply ok\"'" | jq '.modelUsage | keys'
```

Expected to name `claude-sonnet-5-5`. If it names anything else, stop: the pin is not being
honoured and phase 5 would ship decoration.

## Rollback

**Reverting the commit and redeploying does not undo it.** The merge only adds: a host keeps any key
the standard stops naming. Two ways that work:

- Per host, restore the backup the deploy wrote:
  `ssh leif@<ip> 'ls -t ~/.claude/settings.json.*~ | head -1'`, then copy it back over `settings.json`.
- Fleet-wide, remove the keys from `settings.standard.json`, add the four `env.ANTHROPIC_DEFAULT_*_MODEL`
  paths to `settings_prune_keys`, and deploy. `merge_settings.py` refuses a prune of a key the
  standard still ships, so the two edits have to go together.

## Assumptions not verified by a command

1. **That `ANTHROPIC_DEFAULT_*_MODEL` in `settings.json` `env` governs how a subagent's alias
   resolves.** Verified only that all four names exist in the 2.1.296 binary (`strings`). The phase-4
   alias check is the measurement; it covers `--model sonnet` on the main loop, not a subagent
   spawned from frontmatter, which remains UNVERIFIED after it.
2. **That the four model IDs are valid for this account.** Taken from the current model list, not
   from an API call. The alias check covers whichever aliases are run.
3. **Which wins when a shell exports a model variable and `settings.json` `env` sets it.** Not
   measured. `verify.yml` now fails on any such export, so the question should not arise.
4. **`zsh -lc env` on the VMs.** The new verify task was run against a fixture on bb only (macOS).
   Phase 4 is its first run on Ubuntu.
5. **No VM currently has `env.CLAUDE_CODE_SUBAGENT_MODEL` or `env.ANTHROPIC_MODEL`.** Not read. The
   phase-3 diff will show a removal if one does.
6. **bb-laptop's binary (2.1.292) knows `ANTHROPIC_DEFAULT_FABLE_MODEL`.** Not checked; the laptop
   is not in `claude_vms` and nothing updates it on a schedule.

## Outcome — 2026-10-11

Merged: claude-vm-standard #50 → `ce11a3b` and #51 → `a58f503`; claude-config #11 → `6d13779`.
Preflight 20/20 from `main` at `a58f503` before the first host was touched.

| Phase | Hosts | Result |
| --- | --- | --- |
| 1 | bb | `~/.claude` and the golden checkout at `6d13779`; `negative-tests.sh` 20 passed, 0 failed |
| 3 | vm-420 (.20) | `--check --diff`: `changed=1`, the `env` block added to `settings.json`, nothing removed |
| 4 | vm-420 (.20) | deploy `changed=1 failed=0`; redeploy `changed=0`; verify `ok=63 failed=0`; backup `settings.json.75426.2026-10-11@13:41:21~` |
| 5 | all nine | deploy run by Leif; verify exit 0, `failed=0 changed=0` on all nine; a check-mode deploy `changed=0` on all nine; the four pins read back identical from every host with `jq` |
| 6 | bb | `make check-all` rc=0; `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` → `~/.vm-verify-status`: `OK 2026-10-11 16:01 · 9 hosts, 0 failed` |
| 7 | bb-laptop | see below |

### The alias check

Run on vm-420 once its login was renewed, and on bb, both on 2.1.296:

| Call | Model that ran |
| --- | --- |
| `--model haiku` | `claude-haiku-5-5` |
| `--model sonnet` | `claude-sonnet-5-5` |
| `--model haiku`, `--settings` mapping the haiku pin to sonnet | `claude-sonnet-5-5` |
| `--model haiku`, the process environment mapping the haiku pin to sonnet (bb only) | `claude-haiku-5-5` |

The third row is the one that can fail: it shows the pin in settings `env` decides what an alias
resolves to. The fourth answers assumption 3 — `settings.json` beats a shell export of the same
variable.

### Found during the rollout

- **verify's login-shell assert fired on inherited variables.** Claude Code hands `settings.json`'s
  `env` to every child, so once bb carried the pins a local-connection verify run from inside a
  session reported them as a login-shell export and stopped there: `negative-tests.sh` went to 14
  passed, 5 failed. Fixed in #51 (`env -u` before the login shell is asked), with a regression case.
  Fleet runs over ssh were never affected.
- **vm-420's Claude login had expired.** Every `claude -p`, with or without `--model`, returned
  `OAuth session expired and could not be refreshed`. Unrelated to the pins; renewed by hand. The
  other eight hosts were not checked for the same.
- **The laptop was not on the standard at all.** `~/.claude/settings.json` on bb-laptop was a
  6-line local file — no hooks, no `env`, no `effortLevel` — and the checkout was 5 commits behind,
  at `2b49cb5`. The author-host check exempts `settings.json`, so preflight reported it clean.
  Phase 7 became: local file saved to `~/claude-settings.local-2026-10-11.bak`, committed file
  restored, fast-forwarded to `6d13779`. Side effects: `permissions.defaultMode: "auto"` is now set
  there, and `theme`, `agentPushNotifEnabled` and `inputNeededNotifEnabled` are no longer in the
  live file.
- **The fleet deploy cannot be run from a Claude Code session in auto mode** — the classifier
  refuses it as a production deploy. Phase 5 was run from Leif's terminal.

### Assumptions, after the run

1. Settled for `--model <alias>` on the main loop, on a VM. A subagent spawned from agent
   frontmatter is still UNVERIFIED.
2. Settled for `haiku` and `sonnet`. `claude-opus-5-5` is the fleet's `model` and already in use;
   `claude-fable-5-1` was not exercised.
3. Settled: `settings.json` wins (measured on bb).
4. Settled: the task passed on all nine Ubuntu hosts.
5. Settled: the phase-3 diff and the fleet deploy showed no removal.
6. Still UNVERIFIED. The laptop is on 2.1.292 and nothing updates it on a schedule.

### Not closed

Superseded by *Closed the same evening* and *Still open* below; kept as it stood when the rollout
ended.

- The estate watchdog has not fired with its new `control-node .env` line; next at 06:40, or
  `launchctl kickstart -k gui/$(id -u)/no.justresults.estate-watchdog`.
- Whether the laptop has what the hooks call (`jq`, `ruff`, `pyright`, `python3` ≥ 3.11). It is
  not in `claude_vms`, so `verify.yml` never looks.
- The stale `bb-laptop` tailnet node was removed by Leif; `tailscale status` lists only `omarchy`.
  bb reaches the laptop by LAN first and the tailnet second (`~/.ssh/config` on bb, not in this repo).

### Closed the same evening

- **The watchdog fired with the `.env` line.** Kickstarted at 16:30: `39 checks, 0 problems`,
  `ok control-node .env — 7 keys, as .env.example declares`, report pushed.
- **The laptop's toolchain.** `ruff` and `pyright` were missing; everything else resolved. Leif
  installed both with pacman (`ruff` 0.16.6, `pyright` 1.1.412). The `PostToolUse` hook command from
  the laptop's own `settings.json`, fed a badly formatted probe file, returned rc=0 and reformatted
  it. The laptop's login shell is bash and zsh is not installed, so `verify.yml` and the shell
  standard still cannot be pointed at it.

### What the kickstart turned up — 2026-10-11

Reading that 16:30 report against the log showed that morning's 06:40 run was missing. None of this
was caused by the rollout; all of it was found because of it.

**Measured.** bb was powered off from Sat 22:59 to Sun 10:16 (`last reboot`). The watchdog log goes
from `[2026-10-10 06:40]` to `[2026-10-11 16:30]`. launchd runs a missed slot at the next *wake*,
not after a power-off. The backup mirror's newest dump was 35 h old against a 36 h limit. The laptop
had been off from Fri 16:58 to Sat 20:28 (`journalctl --list-boots`; Leif shut it down to travel),
which is what Saturday's 06:40 report called unreachable. On vm-225 the digest cron had run at
07:00:21 UTC, status ok, no delivery error, with the previous day's report at 26 h — inside its
30 h bound.

| PR | Change | Evidence |
| --- | --- | --- |
| #53 `f3e60ea` | The watchdog reports a remote author host that does not answer as a **note**, not a failure. Only ssh's own rc 255 is demoted; no checkout, a failed fetch, and anything about `localhost` still fail. | `authoring-host-tests.sh` 18 passed (was 13); a dead address gives the note, the laptop and bb give `ok … 6d13779` |
| #54 `79c16fa` | `estate-watchdog-catchup`: a second agent, at login, runs the watchdog with `--if-missed` — a no-op unless the last 06:40 slot has no run after it. | `watchdog-catchup-tests.sh` 13 passed; at load: `a run at 16:53 covers the 06:40 slot — nothing to do`; with a report dated the day before: `running now`, `40 checks, 0 failure(s)` |
| #55 `d2632ce` | `aios-backup-pull` also runs at load and waits up to 5 min for vm-428. Idempotent, so no missed-slot decision. | `aios-backup-pull-tests.sh` 5 passed; at load: `OK: 40 dump(s) mirrored, newest aios-2026-10-11_0317.dump` |
| #56 `6b6ffdb` | `vm-verify` also runs at load and re-asks an inventory under the floor for up to 5 min. | `vm-verify-tests.sh` 19 passed (was 17); at load: `OK 2026-10-11 17:32 · 9 hosts, 0 failed` in about 95 s |
| #57 `06b0241` | Hermes calls the report stale after **6 h**, not 30. Installed on vm-225 by hand. | `watchdog-digest-tests.sh` 8 passed; installed hash equals `main`; a 26-hour-old fixture on vm-225 prints `REPORT IS STALE … (limit 6h)` |

`make check` went from 251 to 284 checks across the five. The three plists installed in
`~/Library/LaunchAgents` on bb are byte-identical to `main`.

**An incident, in #54.** While the catch-up's functions were still stubs, two end-to-end test cases
ran the real watchdog with the `.env` path at `/dev/null` and pushed a report with one false finding
(`control-node .env`) to vm-225. A true run replaced it about a minute later, before the digest's
next read. The suite now points every write target at a fixture and the push at an unroutable
address.

### Still open

- **None of the three at-login changes has been through a real reboot.** Each was exercised by
  reloading its agent.
- **The 6 h bound has not delivered through Telegram.** Its first cron run is 2026-10-12 07:00 UTC.
- **What Telegram received on the morning of 2026-10-11 is unknown.** By the old script's logic the
  previous day's findings were re-sent; Leif saw no report. Not reconciled.
- **A catch-up does not make Hermes speak.** The digest reads the report once, at 07:00 UTC.
- **`vm-update` and `claude-insights` have no catch-up**, deliberately: neither is idempotent.
- **A subagent spawned from agent frontmatter** is still unmeasured against the pins, and
  `claude-fable-5-1` was never exercised by a call.
- **The laptop** is on Claude Code 2.1.292 with nothing updating it on a schedule, and whether that
  binary knows `ANTHROPIC_DEFAULT_FABLE_MODEL` is unchecked.
- **The other eight VMs' Claude logins** were not checked after vm-420's turned out to have expired.
- `CLAUDE.md` says `insights-negative-tests.sh` has 9 tests; `make check-all` reported 5 for the
  last fleet suite. Not looked into.
