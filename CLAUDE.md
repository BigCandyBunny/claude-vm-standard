@~/.claude/house/python.md        uv-only, ruff/pyright/pytest, style, the silent-success bug class
@~/.claude/house/git.md           commit format, never mention AI, README sync
@~/.claude/house/verification.md  evidence before assertions

# claude-vm-standard

## 1. What this repo is

The Ansible that pushes the golden Claude Code baseline to every Ubuntu VM, so `claude` behaves
identically everywhere. `README.md` is the full account and is kept current — read it before
changing behaviour.

It deploys **from a read-only checkout** of `claude-config`
(`~/Claude-Workspace/sources/claude-config`), never from any machine's live `~/.claude`:

```
laptop ~/.claude ──push──▶ claude-config ──pull──▶ MacMini checkout ──ansible──▶ VMs
```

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
ansible/verify.yml                   # assert-only; changed=0 on a healthy fleet
ansible/update.yml                   # monthly patching of the Linux estate
ansible/bootstrap-sudo.yml           # one-off, --ask-become-pass
ansible/inventory/proxmox_tag.py     # dynamic inventory from Proxmox tags
ansible/files/settings.standard.json # the curated settings merged into each VM
ansible/scripts/monthly-update.sh    # launchd wrapper (no.justresults.vm-update)
ansible/scripts/insights-report.sh   # launchd wrapper (no.justresults.claude-insights)
ansible/scripts/insights_summary.py  # report HTML -> the text Hermes delivers
ansible/scripts/hermes-insights-digest.sh  # runs on vm-225 under hermes cron --no-agent
ansible/scripts/aios-backup-pull.sh  # launchd (no.justresults.aios-backup-pull); bb pulls, vm-428 never pushes
ansible/scripts/estate-watchdog.sh   # launchd (no.justresults.estate-watchdog); 20 checks across 4 hosts
ansible/scripts/hermes-watchdog-digest.sh  # vm-225 side; decides speak vs stay quiet
ansible/tests/                       # test_proxmox_tag.py + the two negative-test suites
docs/PROJECT_CLAUDE_TEMPLATE.md      # the Tier-2 convention
```

Run from `ansible/`:

```bash
ansible-inventory --graph                              # see the fleet
ansible-playbook deploy-claude-standard.yml --check --diff
ansible-playbook deploy-claude-standard.yml            # add --limit vm-225 for one host
ansible-playbook verify.yml                            # after every deploy, and weekly
ansible-playbook update.yml                            # monthly patching
python3 -m pytest ansible/tests/test_proxmox_tag.py    # 13 tests; see §4
ansible/tests/negative-tests.sh                        # 5 tests; breaks a fixture, asserts verify catches it
ansible/tests/insights-negative-tests.sh               # 9 tests; the insights runner and the Hermes digest
python3 -m pytest ansible/tests/test_insights_summary.py # 9 tests; the At-a-Glance extractor
```

The control node is the MacMini (`bb`). A run is **idempotent** — a second one reports `changed=0`
and means it; the syncs compare checksums with `times: false`, because `git pull` rewrites every
mtime and rsync would otherwise report a change over nothing.

## 3. Things that will bite you

- **The deploy refuses a stale standard.** Preflight fails if the checkout is behind `origin/master`
  or dirty, or if the authoring laptop holds unpushed work; an unreachable laptop warns and
  continues. Override deliberately with `-e allow_stale_source=true`.
- **Inventory depends on the Proxmox API.** No credential (`$PROXMOX_VE_API_TOKEN` or
  `~/.config/pve-token`) means an **empty** fleet, and Ansible counts "no hosts matched" as success.
  That is why `monthly-update.sh` refuses to run below 5 hosts.
- **`update.yml` reports, it does not fail.** A broken host is recorded, not failed — with
  `serial: 1` a failed host is 100% of its batch and ends the play, which once left five hosts
  silently unpatched. `dvlp` reboots automatically; `prod` (2xx/3xx) is reported, never rebooted.
- **Hook input is JSON on stdin.** There is no `$CLAUDE_TOOL_*` environment variable. The
  `PostToolUse` autoformat read a nonexistent env var until 2026-07-31 and was a no-op the whole
  time. Verify any new hook against a live payload rather than assuming it fired.
- **Hermes has two homes, and the CLI picks the wrong one.** The `hermes` CLI defaults to
  `~/.hermes`; the gateway unit on `vm-225` sets `HERMES_HOME=/home/leif/projects/hermes`, where the
  real `config.yaml`, `.env` and `cron/jobs.json` are. `hermes cron create` without exporting
  `HERMES_HOME` writes to a store the gateway never reads — the job lists fine and never fires.
  Worse, `hermes gateway restart` rewrites the unit to the CLI's default, which orphans the real
  jobs and disables every messaging platform. Verified 2026-08-10, both directions.
- **Prerequisites are asserted, not installed.** `ruff` and `pyright` included. A missing formatter
  must be a failed play, not a warning.

## 4. Deviations from the house rules

> **overrides `house/python.md`: no `uv`, no `pyproject.toml`, stdlib only.**
> `inventory/proxmox_tag.py` is executed by Ansible as a dynamic-inventory script, under whatever
> `python3` the control node resolves — it cannot assume a virtualenv. It is **stdlib-only and a
> test asserts it stays that way**, because on 2026-08-01 a `PATH` change selected a `python3`
> without `requests`, Ansible fell back to parsing the inventory *script* as an INI file, and the
> run "succeeded" having patched nothing. So `uv run --frozen` does not apply here and tests run
> under plain `python3 -m pytest`.

Ruff and pyright still apply to the Python that is here.
