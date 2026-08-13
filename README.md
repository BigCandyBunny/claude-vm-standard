# claude-vm-standard

Pushes the golden Claude Code baseline to every Ubuntu VM so `claude` behaves identically everywhere.

## Where the standard comes from

The laptop (`leif@192.0.2.16`) is the canonical machine. Its `~/.claude` **is a git repo** —
`git@github.com:BigCandyBunny/claude-config.git`, with an allowlist `.gitignore` plus a pre-commit
hook that refuses credentials — so the golden tree is already versioned. This repo does not copy it;
it deploys from a read-only checkout of it:

```
laptop ~/.claude ──git push──▶ claude-config ──git pull──▶ MacMini checkout ──ansible──▶ VMs
                                                                   │
                                              preflight: is this actually what the laptop has?
```

Nothing reads any machine's live `~/.claude` at deploy time. **Edit the standard on the laptop and
push it**; the VMs get whatever `claude-config` says — and the preflight refuses to run when that is
not the same thing (see below).

It works in the other direction too: `~/.claude` **is** the repo, not a copy of one, so an edit made
in the MacMini checkout and pushed lands on the laptop with `git -C ~/.claude pull`. The laptop is
canonical by convention, not by mechanism.

## The three tiers

| Tier | Where | What |
| --- | --- | --- |
| 0 | `~/.claude/CLAUDE.md` | who Leif is / how he works — loads everywhere |
| 1 | `~/.claude/house/*.md` | how we build — pulled in by `@`-import, one canonical copy |
| 2 | `<repo>/CLAUDE.md` | repo specifics + **explicit** deviations |

Tier 1 is the reason this repo exists: a project `CLAUDE.md` that does `@~/.claude/house/python.md`
imports **nothing at all** on a machine without `house/`, and says so nowhere. See
`docs/PROJECT_CLAUDE_TEMPLATE.md` for the Tier-2 convention.

## What it deploys (into each VM's `~/.claude/`)
- `CLAUDE.md` — Tier 0, backed up on every change.
- `house/` — Tier 1, **mirrored** (`delete: true`, so removals propagate).
- `hooks/guard.py` — the enforcement engine, mirrored.
- `skills/` — the user-global set (`adversary`, `sdd-start`, `storm-research`), mirrored.
  Project-local `<repo>/.claude/skills` is never touched.
- `agents/` — `adversary`, `builder`, `scout`, `vue-adversary`, **additive**: each VM's own agents
  stay.
- `statusline-command.sh`.
- `settings.json` — the curated `ansible/files/settings.standard.json` merged into whatever the VM
  already has (`combine(recursive=True)`), so local keys survive. `settings.local.json` untouched.
- The `pyright-lsp@claude-plugins-official` plugin, and a PATH line in
  `.profile`/`.zprofile`/`.zshrc`/`.bashrc` so `~/.local/bin` + `~/.npm-global/bin` resolve in
  whatever shell Claude Code spawns.

`ruff` and `pyright` are **no longer installed here** — they are prerequisites, asserted like the
others. Proxmox template 8003 bakes them; see "Prerequisites" below.

## How `claude` is meant to run: quiet, at medium effort

**Non-verbose, and `effortLevel: "medium"`.** Both are the intended way to run Claude Code on every
machine this repo touches, and neither is a per-host preference to be tuned in the moment.

`effortLevel` is **enforced**: `settings.standard.json` sets `"effortLevel": "medium"`, so every
deploy merges it in and `verify.yml` would notice if a host lost the standard's settings keys.
Medium is the working default, not a compromise — the escalation ladder in Tier 0 already says to
reach for a heavier tool deliberately (a subagent, `/code-challenge`, a larger fan-out) rather than
paying for depth on every turn. Raising the floor globally buys thoroughness on the routine work
that never needed it, and hides the moment you chose to escalate.

Verbosity is **left unset**, which is the same thing as off: Claude Code's default output is already
non-verbose, so the standard says nothing rather than writing `"verbose": false` and implying the
setting is contested. Verbose output is a debugging mode — turn it on for a session when you are
diagnosing a hook or a tool call, and let it lapse. A machine left permanently verbose buries the
one line that matters in transcript noise, which is the same failure this repo keeps fixing in other
forms: a signal that is technically present and practically invisible.

If either should become an assertion rather than a convention, `verify.yml` is where it goes — it
already parses each VM's `settings.json`.

## What it deliberately does **not** deploy
- **`permissions`** — the laptop runs `defaultMode: "auto"`; auto-approve is a per-machine security
  choice and each VM keeps its own.
- Machine preferences: `theme`, `tui`, notification toggles, `isolatePeerMachines`.
- `projects/*/memory/**` from `claude-config` (path-keyed to the laptop), `githooks/`, `tests/`.

## Prerequisites (control node = MacMini)
- `ansible-core` + the `ansible.posix` collection
  (`ansible-galaxy collection install ansible.posix`).
- The golden checkout:
  `git clone git@github.com:BigCandyBunny/claude-config.git ~/Claude-Workspace/sources/claude-config`
- SSH access to each VM as the user that owns `~/.claude` there.

On each VM: `python3 >= 3.11` (guard.py needs `tomllib`), `jq`, `git`, `rsync`, `ruff`, `pyright`.
The playbook asserts these and fails loudly rather than installing a standard that cannot run.

Clone VMs from **Proxmox template 8003** (`ubuntu-24.04-golden`), which bakes all of them plus the
`~/.zprofile` PATH line. A host that fails this assert predates the template; either rebuild it from
8003 or `uv tool install ruff pyright` by hand. The playbook used to install the toolchain itself,
through a ladder of `uv`-else-`npm`-else-warn guards written for five VMs with five different
substrates — that ladder is gone, because the template removed the class of problem.

## Inventory — derived from Proxmox tags

There is no `inventory.ini`. `ansible/inventory/proxmox_tag.py` asks Proxmox which guests carry the
`claude_vms` tag, so "which machines get the standard" is a fact about the estate rather than a file
someone has to remember to edit. The old file listed hosts by hand and silently lied whenever
reality moved.

```
ansible-inventory --graph          # see the fleet
ansible-inventory --list           # the JSON Ansible consumes
```

Needs a PVE credential, from `$PROXMOX_VE_API_TOKEN` or `~/.config/pve-token`. Note this makes the
Proxmox API a dependency of every run: if the node is unreachable or the token loses its rights, the
inventory comes back **empty** and a play would silently target nothing. The script writes a warning
to stderr when the tag matches no guest, precisely because an empty fleet is nearly always a broken
credential rather than the truth.

Addresses come from a VM's static cloud-init `ipconfig0` where it has one, and otherwise from the
estate convention that the VMID's last two digits are the IP's last octet (420 → `.20`). The guest
agent would be a better source, but it is absent on every pre-existing VM — which is why template
8003 bakes it.

The design proved itself on 2026-08-01: `ai` was renumbered 425 → 225 to move it into the prod VMID
range (2xx prod, 4xx dvlp), and the fleet re-resolved on the next run with no edit anywhere. Membership
is asked for, not recorded.

Tests: `python3 -m pytest ansible/tests/test_proxmox_tag.py` (25 tests, pure functions only; the
HTTP call is exercised for real by `ansible-inventory --list`).

## Monthly updates

```
cd ansible && ansible-playbook update.yml          # patch the Linux estate
ansible-playbook update.yml --check                # dry run
```

Patching is **Ansible's** job, not OpenTofu's — Tofu owns existence and shape, and putting runtime
state in it gives two sources of truth for one machine. Tofu contributes the inventory groups and,
via template 8003, the guest agent.

The problem this solves is not out-of-date Ubuntu. Every VM is already on 24.04.4 LTS with
`unattended-upgrades` enabled and zero security updates pending — that part works. What nothing did
was **reboot**: on 2026-08-01, `.28`, `.29` and `.23` had `/var/run/reboot-required` set with uptimes
of six to ten weeks. Kernel and libc patches installed, the old code still running, and `apt`
reporting nothing outstanding.

`dvlp` hosts reboot automatically when required. `prod` hosts (`vm-225` ai/Hermes, `vm-229`,
`vm-230`) are **reported, never rebooted unattended** — restart those in a window you choose. Hosts
run one at a time so the estate is never all down.

The run always completes and always reports. A host that errors is recorded, not failed: with
`serial: 1` a failed host is 100% of its batch and Ansible ends the play, which once left five hosts
silently unpatched. Every host lands in exactly one bucket — patched, rebooted, reboot-still-needed,
errored, or never-reached.

Unattended running needs passwordless sudo. `bootstrap-sudo.yml` installs it, run once with the
password it exists to stop needing:

```
ansible-playbook bootstrap-sudo.yml --ask-become-pass
```

It grants blanket `NOPASSWD:ALL` rather than a command list, deliberately. Ansible's `become` runs
`sudo -H -S -n -u root /bin/sh -c '… /usr/bin/python3'`, so the command sudo sees is `/bin/sh`, never
`apt-get`: a rule naming `apt-get` never matches, and a rule permitting `/bin/sh -c *` is arbitrary
root while *looking* restricted. The second is worse than the first. This is also not a new privilege
class — cloud-init already wrote the identical rule on `vm-225`, `vm-421` and `vm-423`; the three
that lack it are the Gen B hosts cloud-init never touched.

The write is guarded by `validate: visudo -cf %s`, which parses a temp copy and refuses to install a
file that would lock you out, and runs `serial: 1` so a mistake cannot reach the whole estate.

### Scheduling — launchd, not cron

Installed on `bb` as `no.justresults.vm-update`, running `ansible/scripts/monthly-update.sh` at
**05:00 on the 1st of each month**. The plist is vendored at `ansible/scripts/`.

```
cp ansible/scripts/no.justresults.vm-update.plist ~/Library/LaunchAgents/
launchctl load -w ~/Library/LaunchAgents/no.justresults.vm-update.plist
launchctl start no.justresults.vm-update      # run now
tail -f ~/Library/Logs/claude-vm-update.log
```

**Not cron.** cron skips a job outright when the machine is asleep at the scheduled minute; on a
laptop, at 05:00, that is a coin flip, and a silently skipped month is precisely the drift this
playbook exists to catch. launchd runs a missed `StartCalendarInterval` job at next wake.

The wrapper exists because launchd supplies almost no environment — no homebrew on `PATH`, no
working directory (so `ansible.cfg` and its dynamic inventory are never read), no ssh-agent.

It also **refuses to run when the inventory resolves fewer than 5 hosts**. Ansible counts
"no hosts matched" as success: a broken inventory yields a clean `PLAY RECAP` and exit 0 with zero
VMs patched. Unattended that is an invisible month. Observed for real on 2026-08-01, when a `PATH`
change selected a python3 without `requests`, Ansible fell back to parsing the inventory *script* as
an INI file, and the run "succeeded" having done nothing. `proxmox_tag.py` is stdlib-only now, and a
test asserts it stays that way — but the guard is what makes the failure loud rather than silent.

### Scheduling — the insights report

Installed on `bb` as `no.justresults.claude-insights`, running `ansible/scripts/insights-report.sh`
at **09:07 on the 1st and 15th of each month**. It regenerates the Claude Code usage report into
`~/.claude/usage-data/` and raises a macOS notification when it lands.

```
cp ansible/scripts/insights-report.sh ~/.claude/scripts/
cp ansible/scripts/no.justresults.claude-insights.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/no.justresults.claude-insights.plist
launchctl kickstart gui/$(id -u)/no.justresults.claude-insights   # run now
tail -f ~/Library/Logs/claude-insights.log
```

**The 1st and 15th, not a rolling 14 days.** `StartInterval` restarts its countdown every time the
agent is loaded, so each reboot — and this estate reboots for monthly patching — would push the next
run further out, silently. A calendar schedule survives reboots at the cost of a 14–17 day cadence.

The wrapper exists for the same reason `monthly-update.sh` does: launchd supplies almost no
environment, and `claude` lives in `~/.local/bin`.

It **asserts a new report file appeared** rather than trusting the exit code. `claude -p` returns 0
having produced nothing if the command is unrecognised or the session data is unreadable — the same
vacuous-success shape as the <5-host guard above. `ansible/tests/insights-negative-tests.sh` covers
it with 5 cases — missing binary, rc=0 with no report, an empty report, a missing report directory,
and a positive control proving the runner still accepts a real one.

### The Hermes digest — 08:00 on the 1st and 15th

After a successful run, `insights-report.sh` extracts the At-a-Glance section with
`scripts/insights_summary.py` and `scp`s it to `vm-225:~/.hermes/insights-latest.md`. Hermes lives on
`vm-225` and the report is generated on `bb`, so this is a copy, **not a symlink** — the two are
different hosts.

Hermes then delivers it via a `--no-agent` cron job, where the script's stdout is sent verbatim:

```
# HERMES_HOME is mandatory here -- see the warning below.
export HERMES_HOME=/home/leif/projects/hermes
cp hermes-insights-digest.sh $HERMES_HOME/scripts/
hermes cron create '0 8 1,15 * *' --no-agent \
  --script hermes-insights-digest.sh --deliver telegram:<chat_id> --name 'Insights digest'
```

> **`HERMES_HOME` differs between the CLI and the gateway, and nothing warns you.** The `hermes`
> CLI defaults to `~/.hermes`; the gateway's systemd unit sets
> `HERMES_HOME=/home/leif/projects/hermes`, which is where the real `config.yaml`, `.env` and
> `cron/jobs.json` live. A plain `hermes cron create` therefore writes the job into a **second,
> otherwise-empty job store that the gateway never reads** — the job is listed, looks healthy, and
> never runs. Always export `HERMES_HOME` first, and confirm with `hermes cron list` that the three
> pre-existing jobs appear alongside the new one. If you only see your own job, you are writing to
> the wrong store.
>
> **Do not "fix" this by restarting the gateway.** `hermes gateway restart` rewrites the unit to the
> CLI's default home (observed 2026-08-10), which silently repoints the gateway at the empty store:
> the three real jobs stop being scheduled and every platform drops out with
> `WARNING gateway.run: No messaging platforms enabled`. Telegram delivery stays dead until the unit
> is put back. That outage was caused by the restart, not by the thing it was meant to fix.

`0 8` is **08:00 UTC** — vm-225 runs `Etc/UTC`, so that is 10:00 Oslo, and it sits ahead of the
08:30 learning drip in the same frame.

**`--no-agent` treats empty stdout as "say nothing".** That makes silence the default failure mode:
a dead MacMini, an expired ssh key or a failed report would all produce no file, and no message on
the phone is indistinguishable from a quiet fortnight. So `hermes-insights-digest.sh` speaks in
every case — it reports a missing summary, a summary older than 36 hours, and an empty one, rather
than exiting quietly. Stale matters as much as missing: without that check a broken push leaves the
last good file in place and every briefing looks healthy while the content silently ages.

The four digest paths are covered by the same `insights-negative-tests.sh`, which asserts the script
**said something** before it checks what it said.

The push itself is deliberately non-fatal to the report run: the report succeeded, and the Hermes
side announces its own absence rather than trusting bb's exit code.

### The estate watchdog

`no.justresults.estate-watchdog` runs on bb at **06:40 Oslo** and asserts 33 things across four
hosts, GitHub, and justresults.no: every launchd agent's program still exists and last exited 0, the
backup mirror is fresh, the five default aios containers are running, `/health` answers, vm-428's
disk is under 85%, the Hermes gateway is active with the **right `HERMES_HOME`** and all its jobs
present, and Ollama is reachable from vm-428. It pushes the report to vm-225, where
`hermes-watchdog-digest.sh` delivers it at 07:00 UTC.

Deploy it the same way as the insights report — the script is run from `~/.claude/scripts/`, not
from this checkout:

```
cp ansible/scripts/estate-watchdog.sh ~/.claude/scripts/
~/.claude/scripts/estate-watchdog.sh          # run it once and read the report
ansible/tests/ci-watchdog-tests.sh            # 5 tests
ansible/tests/analytics-watchdog-tests.sh     # 8 tests (2 skip without an API key)
```

**CI gates** (added 2026-08-13). The latest run of every *active* workflow on each listed repo's
default branch. aios CI was red on every run for a week and nothing surfaced it, because both jobs
died during dependency install and no gate ever executed. Three things this check learned the hard
way: the default branch is read from the API, never assumed (four repos here are still `master`);
only workflows that still exist are judged, because deleting a workflow does not delete its runs and
`deploy.yml` went on reporting red after removal; and "no run at all" is a failure, since an absent
gate reads as green to anyone glancing at the repo page. `CI_REPOS` is an explicit list rather than
"every repo with a ci.yml", so a repo losing its workflow fails here instead of dropping out.

**justresults.no analytics** (added 2026-08-13). Self-hosted Plausible. The fragile part is not the
analytics host but the *page*: a frontend deploy that drops the script tag leaves Plausible perfectly
healthy and collecting nothing, and the dashboard then reads zero — indistinguishable from a quiet
week, and invisible to any check pointed at the analytics host alone. So it asserts the beacon
serves 200 **and** that the served page still references that exact URL with the right
`data-domain`, then reports visitors and pageviews. Read-only by construction: proving ingest works
means POSTing to `/api/event`, which writes a real synthetic pageview into production stats and must
never happen on a schedule. The API key lives in `~/.config/plausible-token` (mode 600, bare token
or `KEY=value`); without it the stats line prints as `info` rather than registering as a check,
because a check that cannot answer must not report ok.

**Successful checks print their evidence**, not just a tick — `7d: 9 visitors, 14 pageviews`,
`main green (CI)`, `aios-2026-08-13.dump 12h`. The first version discarded a passing check's output,
so the report asserted things were fine without ever saying what it measured, and a number nobody
sees is a number nobody can notice halving.

Every check is there because something in its class failed silently — three agents pointing at a
path archived on 2026-08-09, a gateway restart that disabled Telegram, an `rsync` that copied
nothing. It watches itself too.

It deliberately does **not** check `aios-caddy`: that service sits behind `profiles: [caddy]`, so
`docker compose up` never starts it and its absence is correct. The first version did check it and
reported a problem every run — an alert that is always red is an alert nobody reads, which is the
same failure as one that never fires.

**Absence means exactly one thing.** bb pushes the report on every run, including clean ones, and
the *delivery* side decides whether to speak: problems always go out, a clean report goes out on
Mondays as a heartbeat, and only a fresh, clean, non-Monday report is silent. A missing or >30h
report is reported loudly, because that means the watchdog itself stopped — strictly worse news
than anything it could have found. An earlier draft deleted the remote report on quiet days, which
would have made "nothing to report" and "bb is dead" the same signal.

**The exit code means "it ran", not "the estate is healthy."** Findings travel in the report. An
earlier version exited non-zero on a finding, which made its own launchd record read as broken and
meant it could never watch itself.

Two bugs from its first run are worth knowing, since both are house bug classes:

- `SSH="ssh -o ..."` used unquoted. **zsh does not word-split unquoted parameters**, so it looked
  for a command literally named `ssh -o BatchMode=yes -o ConnectTimeout=15` and every remote check
  failed for the wrong reason. It is an array now.
- `body=$(run_checks)` ran the checks in a **subshell**, so the failure counter never came back and
  the summary read `all clear · 0 checks, 0 problems` above a body listing 17 failures.

### The aios database backup — nightly, proved by restoring

The dump itself runs on `vm-428`, where the stack lives (`~/projects/aios/scripts/aios-backup.sh`,
cron `17 3 * * *` UTC). bb's part is the offsite copy: `no.justresults.aios-backup-pull` rsyncs
`vm-428:~/backups/aios/` to `~/backups/aios-vm428/` at **06:12 Oslo**, after the dump.

**bb pulls; vm-428 does not push.** vm-428 holds no ssh credential for bb (verified 2026-08-10:
`Permission denied (publickey)`), and that is the right direction to leave it — a backup host that
the backed-up host can write to is a backup host that a compromise of that VM can erase.

Both halves refuse to pass vacuously:

- The dump script restores every backup into a scratch database and compares the schema before
  pruning. `pg_dump` can exit 0 having written a truncated archive, and a backup nobody has restored
  is a hypothesis. `--verify-only <dump>` re-runs just that check against an older file.
- **`pg_restore --list` does not catch truncation.** The table of contents sits at the head of a
  custom-format archive, so listing a cut-off dump succeeds. Only the real restore catches it —
  which is the entire argument for restoring on every run rather than listing. A negative test
  asserts exactly this (`scripts/aios-backup-tests.sh` on vm-428, 5 cases).
- The pull asserts a dump is present and newer than 36 hours. `rsync` exits 0 when it faithfully
  copies nothing, so an empty or frozen mirror would otherwise read as a healthy backup.

First run: 307MB database, 61MB archive, 48 seconds including the restore.

### Inventory groups

`inventory/proxmox_tag.py` emits four groups, all derived from Proxmox rather than a file:

| Group | Source | Used by |
| --- | --- | --- |
| `claude_vms` | the `claude_vms` tag | `deploy-claude-standard.yml`, `verify.yml` |
| `linux_vms` | running, non-template guests with `ostype: l26` | `update.yml` |
| `prod` / `dvlp` | the VMID range — 2xx/3xx prod, 4xx dvlp | reboot policy |

Class comes from the VMID range, not the description prefix, because descriptions rot: `vm-420` and
`vm-421` still read `temp-nfs-ubuntu206`, inherited from template 8001 and never updated. An
unrecognised VMID is classed `other` and therefore never auto-rebooted.

## Use
1. On the laptop (`bb-laptop`): change `~/.claude`, **commit and push**. An edit that stays in the
   working tree reaches no VM.
2. On the MacMini: `git -C ~/Claude-Workspace/sources/claude-config pull`.
3. From `ansible/`:
   - Dry run:  `ansible-playbook deploy-claude-standard.yml --check --diff`
   - Deploy:   `ansible-playbook deploy-claude-standard.yml`
   - One host: add `--limit vm-225`

Steps 1–2 are what the preflight below enforces, so forgetting either is a failed play, not a quiet
mis-deploy.

The run is idempotent — a second run reports `changed=0`, and that means it. The syncs compare
checksums with `times: false`, because a `git pull` rewrites every mtime and rsync would otherwise
report a change over nothing.

## Preflight — the deploy refuses a stale standard

Deploying an out-of-date checkout succeeds and looks exactly like a correct deploy; nothing about the
result says "this is last week's standard". So the play checks freshness first, once, on the control
node, before any host is touched:

| Check | On failure |
| --- | --- |
| Checkout behind `origin/master`, or dirty | **fails** — `git -C <checkout> pull` |
| `bb-laptop` has unpushed commits or uncommitted files | **fails** — commit and push there, then pull |
| `bb-laptop` unreachable | **warns**, names the commit being deployed, continues |

The second check is the one no local state can answer: the checkout can match `origin` perfectly
while the laptop holds the newer work. A sleeping laptop must not block a deploy, so that case is
reported rather than treated as a pass.

Deliberately deploying an older or local-only state:

```
ansible-playbook deploy-claude-standard.yml -e allow_stale_source=true
```

`golden_author_host` (default `bb-laptop`) names the authoring machine; it needs a working ssh alias
on the control node.

## Verifying a host
```
cd ansible && ansible-playbook verify.yml        # whole fleet
ansible-playbook verify.yml --limit vm-225       # one host
```
`verify.yml` is **assert-only** — it installs nothing and deploys nothing, and reports `changed=0` on
a healthy fleet. Run it after every deploy, and weekly:

```
0 6 * * 1  cd ~/projects/claude-vm-standard/ansible && ansible-playbook verify.yml
```

It checks the 23 files of the standard, that every `@~/.claude/house/*` import in `CLAUDE.md`
resolves, that the 18 **mirrored** files are byte-identical to the golden checkout, that
`permissions` is null, that `settings.json` kept the standard's keys, that the `PostToolUse` hook
reads stdin rather than `$CLAUDE_TOOL_*`, that all seven tools resolve **in a login zsh**, that
`guard.py context` exits 0 — and finally it feeds the hook a malformed `.py` and asserts it comes
back reformatted. That last check is the only one that writes anything: one file under `/tmp`,
removed in `always`.

The byte-identical check is newer than the rest (2026-08-05) and closes the gap the others left:
presence is not currency. Four hosts carried the previous Tier 0 `CLAUDE.md` for hours while this
playbook called them healthy, because every check asked whether a file *existed*, never whether it
was the one the standard currently says. `settings.json` is excluded by design — it is merged into
whatever the VM has, so it is never byte-identical — and `skills/` entries are directories, so they
still get presence only.

Each check is a defect that actually shipped. Six survived the 2026-07-31 migration only because
nothing looked.

A verify playbook that cannot fail is worthless, so `ansible/tests/negative-tests.sh` breaks one
thing at a time in a throwaway fixture and asserts `verify.yml` catches it, for the stated reason.
It runs `verify.yml` itself against the fixture rather than a copy of its assertions, so the tests
cannot drift from what they test.

```
ansible/tests/negative-tests.sh    # 6 passed, 0 failed
```

Still worth doing by hand once per host, since no playbook can see it: in a scratch repo whose
`CLAUDE.md` imports `@~/.claude/house/python.md`, `/memory` must list that module as loaded.

## Hook contract — read stdin, not the environment
Claude Code passes hook input as **JSON on stdin**; there is no `$CLAUDE_TOOL_*` environment
variable. The `PostToolUse` autoformat therefore starts with
`f=$(jq -r '.tool_input.file_path // empty')`, the same field `guard.py` reads. It read a
nonexistent env var until 2026-07-31 and had been a silent no-op the whole time — if you add a hook,
verify it against a live payload rather than assuming it fired.

That hook is also why `ruff` and `pyright` are asserted rather than optional: without them on `PATH`
the `case` body fails and the file is left unformatted, again silently. A missing formatter must be
a failed play, not a warning. The laptop was missing both until 2026-07-31 (`uv tool install ruff
pyright` — it has no `npm`); the VMs now get them from Proxmox template 8003. Where the tools land is
not uniform — `vm-225` still resolves pyright from `~/.npm-global/bin` — which is why the PATH line
covers `.profile`, `.zprofile`, `.zshrc` and `.bashrc`: zsh is the login shell on these hosts and
reads none of the others when non-interactive.
