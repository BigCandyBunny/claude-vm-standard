@~/.claude/house/python.md        uv-only, ruff/pyright/pytest, style, the silent-success bug class
@~/.claude/house/git.md           commit format, never mention AI, README sync
@~/.claude/house/verification.md  evidence before assertions
@~/.claude/house/fleet.md         inventory, preflight, plan-first
@~/.claude/house/enforcement.md   the hooks behind .claude/guard.toml
@~/.claude/house/ci.md            the gate contract

# claude-vm-standard

## 1. What this repo is

The Ansible that pushes the golden Claude Code baseline to every Ubuntu VM, so `claude` behaves
identically everywhere. `README.md` is the full account and is kept current — read it before
changing behaviour.

It deploys **from a read-only checkout** of `claude-config`
(`~/Claude-Workspace/sources/claude-config`), never from any machine's live `~/.claude`:

```
any ~/.claude ──push──▶ claude-config (GitHub) ──pull──▶ MacMini checkout ──ansible──▶ VMs
                             ▲ canonical
```

**GitHub is canonical — no machine is.** That is structural, not a slogan: the deploy reads the
read-only checkout, so origin defines the standard by construction, and bb is merely where the
orchestration runs. Being the control node does **not** make bb the source of truth, and it is a
reason to keep it from becoming one — an edit made on the deployer would otherwise reach ten VMs
without passing a reviewable surface. What the arrangement cannot see is the other direction: a
machine holding work origin never got. `golden_author_hosts` is that list (a **set** of places a
change can hide, not "the canonical machine"), checked by the deploy, by preflight, and daily by the
estate watchdog.

The three tiers it exists to protect: Tier 0 `~/.claude/CLAUDE.md`, Tier 1 `~/.claude/house/*.md`,
Tier 2 `<repo>/CLAUDE.md`. Tier 1 is the reason the repo exists — a project `CLAUDE.md` that does
`@~/.claude/house/python.md` imports **nothing at all** on a machine without `house/`, and says so
nowhere.

**The governing principle: a failure must be loud.** Almost every mechanism here — the preflight,
the <5-host guard, the asserted prerequisites, the negative tests — exists because some earlier
version failed *silently* and looked like success. When changing this repo, ask what the new code
does when it half-works, and make that case fail rather than warn.

## 2. Layout and commands

```
ansible/deploy-claude-standard.yml   # the deploy (preflight → sync)
ansible/provision-shell.yml          # the shell standard: starship + micro + dotfiles + ssh config
ansible/provision-devtools.yml       # yazi + lazygit + nvim/LazyVim + tree-sitter, pinned release assets; gh, unpinned, from GitHub's apt repo
ansible/verify.yml                   # assert-only; changed=0 on a healthy fleet
ansible/update.yml                   # monthly patching of the Linux estate
ansible/bootstrap-sudo.yml           # one-off, --ask-become-pass
ansible/harden-ssh.yml               # key-only sshd; serial:1, asserts what the host OFFERS
ansible/known-hosts.yml              # every machine's host key in ~/.ssh/known_hosts.fleet; run on its own, verify checks it
ansible/files/fleet_known_hosts.py   # builds that file on bb; refuses a key bb's own known_hosts contradicts
ansible/inventory/proxmox_tag.py     # dynamic inventory from Proxmox tags
ansible/files/settings.standard.json # the curated settings merged into each VM; its env pins every model alias
ansible/files/merge_settings.py      # that merge, and the prune of what the standard retired; runs on bb
ansible/files/zshrc.standard         # the shell standard, captured from .31 before it died
ansible/files/starship.standard.toml # the prompt config: .22's layout, 2026-10-21 and -25
ansible/files/micro-settings.standard.json
ansible/files/nvim-standard/         # the MacMini's ~/.config/nvim, lock included; LazyVim's pin
ansible/files/lazy_lock.py           # restore LazyVim to its lock and prove every commit; runs on the VMs
ansible/scripts/load-env.sh          # the one loader for the control node's .env; sourced, bash and zsh
ansible/scripts/monthly-update.sh    # launchd wrapper (no.justresults.vm-update)
ansible/scripts/insights-report.sh   # launchd wrapper (no.justresults.claude-insights)
ansible/scripts/insights_summary.py  # report HTML -> the text Hermes delivers
ansible/scripts/hermes-insights-digest.sh  # runs on vm-225 under hermes cron --no-agent
ansible/scripts/aios-backup-pull.sh  # launchd (no.justresults.aios-backup-pull), 06:12 and at login; bb pulls, the aios host (vm-229) never pushes
ansible/scripts/vm-verify.sh         # launchd (no.justresults.vm-verify); verify.yml, Mondays 05:30 and at login
ansible/scripts/estate-watchdog.sh   # launchd (no.justresults.estate-watchdog); ~40 checks across 4 hosts
ansible/scripts/vm_usage.py        # by hand, weekly while sizing: per-VM CPU (Proxmox RRD) and guest steal
ansible/scripts/disk_check.py      # the watchdog's disk verdicts: VM roots, pve pools, orphaned backups
ansible/scripts/host_contract.json # each VM's contract: ports, units, timers, containers; also the watchdog's host list; preflight compares it with the inventory
ansible/scripts/host_contract.py   # builds each host's probe and judges its answer
ansible/files/purge-caches.sh      # update.yml's monthly uv/apt/journal purge; prints what it freed
ansible/scripts/vm_isolation.py      # no VM reaches another; verify.yml --tags isolation, weekly; the approved links are in bb's ~/.config/vm-links.json
ansible/files/isolation_probe.py     # its read-only half, sent to each machine over ssh
ansible/scripts/hermes-watchdog-digest.sh  # vm-225 side; decides speak vs stay quiet; stale after 6 h
ansible/tests/                       # 37 suites in the gate, 3 more in check-fleet
docs/PROJECT_CLAUDE_TEMPLATE.md      # the Tier-2 convention
.env.example                         # the keys of bb's gitignored .env; preflight and the watchdog compare
```

**The gate is `make check`**, run from the repo root. `.github/workflows/ci.yml` runs it and the
`guard.py ci` pre-push hook runs it — one list, two callers. It is `lint syntax test`:
`ansible-lint` (profile `production`), `--syntax-check` on every playbook, then the suites
that need no fleet — 752 checks. A suite belongs in `check` when it can build its own fixture;
`preflight-negative-tests.sh` was rewritten to fixtures on 2026-08-16 for exactly that reason, and
before then it was wired into no target and ran nowhere.

`make check-fleet` is the rest — `negative-tests.sh` (needs the golden checkout),
`claude-version-tests.sh` (ssh's to live VMs) and `insights-negative-tests.sh` (macOS-only: the
script it tests hardcodes the control node's `claude` path, and the test uses BSD `sed -i ''`). CI structurally cannot run them: on a runner every
host is unreachable, and that suite asserts an unreachable host *fails*. Run `make check-all` from
the MacMini after touching `verify.yml`.

Run from `ansible/`:

```bash
ansible-inventory --graph                              # see the fleet
ansible-playbook deploy-claude-standard.yml --check --diff
ansible-playbook deploy-claude-standard.yml            # add --limit vm-225 for one host
ansible-playbook provision-shell.yml                   # the shell standard; --limit vm-420 to canary
ansible-playbook verify.yml                            # after every deploy, and weekly
ansible-playbook verify.yml --tags shell               # the shell standard only
ansible-playbook update.yml                            # monthly patching
python3 -m pytest ansible/tests/test_proxmox_tag.py    # 25 tests; see §4
ansible/tests/negative-tests.sh                        # 29 tests; breaks a fixture, asserts verify catches it
python3 -m pytest ansible/tests/test_merge_settings.py # 28 tests; the settings merge, the prune, and the play's wiring
python3 -m pytest ansible/tests/test_deploy_mirror.py  # 4 tests; the skills and me/ mirrors: removals reported, synced/ left alone
python3 -m pytest ansible/tests/test_deploy_floor.py   # 13 tests; the deploy refuses fewer than FLEET_MIN_HOSTS claude_vms, or a contract mismatch
python3 -m pytest ansible/tests/test_deploy_mcp.py     # 6 tests; the user-scope MCP servers: deploy and verify agree
python3 -m pytest ansible/tests/test_verify_sshself_smoke.py # 3 tests; verify fires guard.py sshself and finds the stop mode
ansible/tests/shell-negative-tests.sh                  # 15 tests; the shell play, the ssh account, the pin agreement
ansible/tests/digest-negative-tests.sh                 # 4 tests; the Hermes digest must never stay silent
ansible/tests/openrouter-credit-tests.sh               # 6 tests; the credit floor, driven offline via an SSH stub
ansible/tests/disk-check-tests.sh                      # 11 tests; the watchdog's disk wiring, offline via an SSH stub
ansible/tests/purge-caches-tests.sh                    # 17 tests; the monthly cache purge, against stub binaries
ansible/tests/vm-verify-tests.sh                       # 20 tests; the weekly verify wrapper + the watchdog's reader
ansible/tests/watchdog-findings-tests.sh               # 43 tests; NEW vs REPEAT, and when a repeat can clear
ansible/tests/authoring-host-tests.sh                  # 26 tests; unpushed standard work, author hosts current, the one machine list
ansible/tests/preflight-negative-tests.sh              # 19 tests; preflight itself, against fixtures
ansible/tests/insights-negative-tests.sh               # 26 tests; the insights runner, incl. the fleet transcript pull (real rsync, fixture fleet)
ansible/tests/env-file-tests.sh                        # 40 tests; the control node's .env and LAN prefix, the loader, the checks, no leaked address
ansible/tests/watchdog-catchup-tests.sh                # 13 tests; the run after a boot that missed 06:40
ansible/tests/aios-briefing-tests.sh                   # 19 tests; the AIS-OS briefing against its 06:00 slot
ansible/tests/aios-backup-pull-tests.sh                # 5 tests; the backup pull at login, and its wait for the source
ansible/tests/aios-mirror-dir-tests.sh                 # 15 tests; one mirror location for pull and watchdog; an unmounted mirror is named
ansible/tests/watchdog-digest-tests.sh                 # 8 tests; the Hermes side: a missed morning must be said
ansible/tests/watchdog-golden-cron-tests.sh            # 28 tests; golden checkout on master and current, every Hermes cron job by name, Telegram connected under the running gateway
python3 -m pytest ansible/tests/test_insights_summary.py # 9 tests; the At-a-Glance extractor
python3 -m pytest ansible/tests/test_vm_usage.py      # 10 tests; the VM usage report's pure functions
python3 -m pytest ansible/tests/test_disk_check.py    # 40 tests; disk fill and backup retention verdicts
python3 -m pytest ansible/tests/test_host_contract.py # 54 tests; each host's contract: load, probe, judge
ansible/tests/host-contract-tests.sh                   # 11 tests; the contract's wiring into the watchdog
python3 -m pytest ansible/tests/test_interpreter_pin.py # 3 tests; launchd jobs pin one versioned Homebrew python
python3 -m pytest ansible/tests/test_fleet_known_hosts.py # 26 tests; the fleet known_hosts builder and its wiring
python3 -m pytest ansible/tests/test_vm_isolation.py   # 98 tests; keys, reach, Proxmox, the probe, and the play against a stub ssh
python3 -m pytest ansible/tests/test_gh_standard.py    # 11 tests; gh: the play's order against Ubuntu's 2.45.0, bb's monthly upgrade
ansible/tests/gh-current-tests.sh                      # 5 tests; the watchdog's "gh on bb": a release grown old
```

Scheduled on bb, and each one watched by the estate watchdog rather than trusted:
`no.justresults.vm-verify` (Mondays 05:30 and at login, `scripts/vm-verify.sh` → `~/.vm-verify-status`),
`vm-update` (monthly), `claude-insights`, `estate-watchdog` (06:40 daily), `aios-backup-pull`,
and `estate-watchdog-catchup` (at login; runs the watchdog only if the last 06:40 slot had no run).

The control node is the MacMini (`bb`). A run is **idempotent** — a second one reports `changed=0`
and means it; the syncs compare checksums with `times: false`, because `git pull` rewrites every
mtime and rsync would otherwise report a change over nothing.

## 3. Things that will bite you

- **The deploy refuses a stale standard.** Preflight fails if the checkout is behind `origin/master`
  or dirty, or if any machine in `golden_author_hosts` holds unpushed work — a set, not one named
  laptop, since the singleton spent weeks guarding a machine nobody was editing. An unreachable
  *remote* machine warns and continues; the control node's own checkout failing is an error, because
  bb cannot be asleep. Override deliberately with `-e allow_stale_source=true`.
- **Inventory depends on the Proxmox API.** No credential (`$PROXMOX_VE_API_TOKEN` or
  `~/.config/pve-token`) means an **empty** fleet, and Ansible counts "no hosts matched" as success.
  That is why `monthly-update.sh` and the deploy's first play refuse to run below 5 hosts.
- **`update.yml` reports, it does not fail.** A broken host is recorded, not failed — with
  `serial: 1` a failed host is 100% of its batch and ends the play, which once left five hosts
  silently unpatched. `dvlp` reboots automatically; `prod` (2xx/3xx) is reported, never rebooted.
- **A launchd agent's exit code cannot say "it stopped running."** `last exit code = 0` survives
  for ever, so an agent that last fired in July reports the same thing as one that fired this
  morning. That is why the weekly verify writes `~/.vm-verify-status` and the watchdog judges its
  **mtime** before its contents. Any future scheduled job needs the same pair, not just an agent
  check.
- **launchd catches up after sleep, not after a power-off.** A missed `StartCalendarInterval` job
  runs at next wake; after a shutdown it does not run at all. bb was off over 06:40 on 2026-10-11
  and the watchdog was simply skipped, inside Hermes's 30 h staleness bound, so nothing said so
  (the bound is 6 h now: a bound wider than the interval between runs only fires on the second miss).
  `estate-watchdog-catchup` covers the watchdog (`--if-missed`, at login), and `aios-backup-pull`
  and `vm-verify` also run at load — idempotent, so they need no missed-slot decision, only a
  bounded wait (for the source, and for the inventory). `vm-update` and `claude-insights` have no
  catch-up, and should not get the same treatment: neither is idempotent.
- **A record of a past run is not a live observation, and the report must not confuse them.** The
  mirror of the rule above: a weekly job's recorded FAIL cannot change until it fires again, so an
  unqualified daily alarm about it is the watchdog restating its own history — six mornings of
  identical red for one fault already fixed. Every new check therefore declares four things:

  1. **Its oracle.** A live observation, or a record written by a job of period P. A record may be a
     top-line PROBLEM once; thereafter it is a labelled repeat, and it must carry **when its owning
     job next fires** and the command to fire it now. A finding you can neither act on nor date is
     noise, and noise is how a watchdog earns the right to be ignored.
  2. **Who writes the state it watches** — a human, or a machine. Machine-written state is a note,
     never a top-line FAIL, unless a machine also closes the loop. `~/.claude/projects/*/memory/*.md`
     is written by Claude Code itself and made this check red on 2026-08-25 over work nobody did.
  3. **One fact, one finding.** Two records of the same run are one verdict and one corroboration —
     see `AGENT_STATUS_READER`. Never two problems that one fix clears.
  4. **The watchdog never reads as a verdict any state it writes.** Baselines it writes and only
     compares against (`.tradeflow-bars-state`, `.estate-watchdog-findings`) are fine; the
     deliberate `exit 0` on findings is what lets it watch itself, and stays.

  And the operational half, which no code can enforce: **a fix is not done until the job that found
  it has run again.** `launchctl kickstart -k gui/$(id -u)/no.justresults.<agent>` is the closing
  step, and the report now prints it next to the finding.
- **`.env` is for the control node, never for the standard.** It is gitignored and local to bb, so
  a fleet-defining value in it is an unreviewed edit on the deployer reaching every VM — §1's
  hazard exactly. Models and pins go in `settings.standard.json` (`env`), which verify reads back.
  And every `.env` key has a tracked default, so a lost file is a *green* run: the loader is quiet
  by design, and `check_env_file` (preflight `env`, the watchdog) is the half that fails. A new key
  goes in `.env.example` and in a consumer, or `env-file-tests.sh` fails.
- **No address prefix in tracked files: the repo is public.** The LAN's first three octets live in
  `~/.config/lan-prefix` on bb (`LAN_PREFIX` overrides it), and are written `<lan>` in prose and
  `192.0.2` in tests. Unlike a `.env` key the prefix has **no** tracked default; `check_lan_prefix`
  is its loud half. `env-file-tests.sh` fails on any `192.168` address outside `docs/`.
- **Hook input is JSON on stdin.** There is no `$CLAUDE_TOOL_*` environment variable. The
  `PostToolUse` autoformat read a nonexistent env var until 2026-07-31 and was a no-op the whole
  time. Verify any new hook against a live payload rather than assuming it fired.
- **Hermes has two homes, and the CLI picks the wrong one.** The `hermes` CLI defaults to
  `~/.hermes`; the gateway unit on `vm-225` sets `HERMES_HOME=/home/leif/projects/hermes`, where the
  real `config.yaml`, `.env` and `cron/jobs.json` are. `hermes cron create` without exporting
  `HERMES_HOME` writes to a store the gateway never reads — the job lists fine and never fires.
  Worse, `hermes gateway restart` rewrites the unit to the CLI's default, which orphans the real
  jobs and disables every messaging platform. Verified 2026-08-10, both directions.
- **`ssh_config` takes the FIRST value it obtains, not the last.** The control-node block
  (`Match final host <lan>.15,...` → `User leifnaess`) is written at BOF for that reason; below
  an existing `User` it parses fine, does nothing, and reads as if it applied. `Match final` rather
  than `Host` because only the final pass sees `HostName` substitution, so aliases pointing at the
  control node are covered. Verified by `ssh -G`, never by grepping the file.
- **Two rules, and which applies depends on who owns the thing.** *Claude Code's prerequisites are
  asserted, not installed* — `ruff` and `pyright` included; template 8003 bakes them, so a host
  missing one predates the template and a missing formatter must be a failed play, not a warning.
  *The shell standard is installed outright* — `provision-shell.yml` installs and version-pins
  `starship` and `micro` on every Linux VM, every run. That is ownership, not inconsistency: a
  templated prerequisite has an owner, and installing it here would paper over a host that should be
  rebuilt. `starship` has no owner — it arrived via `curl | sh` at each host's build moment, which
  produced **six versions across eleven hosts** and **ten distinct `~/.zshrc` hashes**, and no
  assert can converge that. An assert can only report drift it cannot fix, forever.

## 4. Deviations from the house rules

> **overrides `house/python.md`: no `uv`, no `pyproject.toml`, stdlib only.**
> `inventory/proxmox_tag.py` is executed by Ansible as a dynamic-inventory script, under whatever
> `python3` the control node resolves — it cannot assume a virtualenv. It is **stdlib-only and a
> test asserts it stays that way**, because on 2026-08-01 a `PATH` change selected a `python3`
> without `requests`, Ansible fell back to parsing the inventory *script* as an INI file, and the
> run "succeeded" having patched nothing. So `uv run --frozen` does not apply here and tests run
> under plain `python3 -m pytest`.

Ruff and pyright still apply to the Python that is here.
