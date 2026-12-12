# claude-vm-standard

Pushes the golden Claude Code baseline to every Ubuntu VM so `claude` behaves identically everywhere.

## Where the standard comes from

**`claude-config` on GitHub is canonical. No machine is.** Every `~/.claude` in this estate **is**
that git repo — `git@github.com:BigCandyBunny/claude-config.git`, with an allowlist `.gitignore`
plus a pre-commit hook that refuses credentials — rather than a copy of it, so the golden tree is
already versioned wherever you happen to be typing. This repo deploys from a read-only checkout of
`origin`:

```
any ~/.claude ──git push──▶ claude-config (canonical) ──git pull──▶ MacMini checkout ──ansible──▶ VMs
                                    ▲                                       │
                                    └───── preflight: does any machine hold work this has not got?
```

Nothing reads any machine's live `~/.claude` at deploy time, which is what makes `origin` canonical
by *construction* rather than by convention. **Edit the standard anywhere and push it**; the VMs get
whatever `claude-config` says, and the preflight refuses to run when some machine holds work that
never got there.

**Being the orchestrator does not make `bb` the source of truth** — if anything it argues the other
way, since an edit made on the deployer would otherwise reach ten VMs without crossing a reviewable
surface. Where work can hide on its way to `origin` is a *list* (`golden_author_hosts`, default
`bb-laptop,localhost`), checked by the deploy, by the preflight, and daily by the estate watchdog.
It became a list on 2026-08-16, when it had been a single hardcoded `bb-laptop` for long enough that
the machine actually being edited was invisible: preflight reported ALL PASS about a laptop that had
authored nothing in weeks, while `bb` held 2098 lines in no commit at all. **`.16` was canonical
over the summer; nothing but this paragraph said so, and it stopped being true silently.**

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
- `skills/` — the user-global set (`adversary`, `ci-standard`, `code-challenge`, `sdd-start`,
  `storm-research`), mirrored: a skill the standard drops is deleted. `skills/synced/` is Claude
  Code's copy of the account's claude.ai skills and is excluded, so the mirror leaves it alone.
  Project-local `<repo>/.claude/skills` is never touched. A skill only one host's projects use
  belongs there, not here: the 15 `vbt-*` skills went back to vm-222's `modern-statarb` on 2026-10-23.
- `agents/` — `adversary`, `builder`, `scout`, `vue-adversary`, **additive**: each VM's own agents
  stay.
- `projects/*/memory/*.md` — project memory notes, **additive**: a note the VM lacks is added, and one it already has is never touched (`--ignore-existing`, since 2026-12-01, when `--checksum` rolled vm-222's resume note back six weeks). The cost: an edit in claude-config to a note a host already has never reaches that host, and nothing reports it; see "Project memory" below for the
  path-key rule that decides whether a note actually loads.
- `statusline-command.sh`.
- `settings.json` — the curated `ansible/files/settings.standard.json` merged into whatever the VM
  already has by `ansible/files/merge_settings.py`, so local keys survive. `settings.local.json`
  untouched. It sets `model` (`claude-opus-5-5`), `effortLevel` (`medium`) and a 960 s timeout on
  the `ci` hook, above the 900 s the gate itself is allowed.
  **A merge can only add**, so the deploy also **prunes** what the standard has retired — the
  explicit `settings_prune_keys` / `settings_prune_hooks` lists in the play, never a heuristic,
  because "delete what the standard does not name" would take a host's own plugins and
  marketplaces with it. The list exists because `.22` carried a `SessionStart` hook wired to a
  script on no host through every deploy. Repo-specific settings belong in
  `<repo>/.claude/settings.json` or `settings.local.json`, which the deploy never touches — with
  one exception that is not ours to change: `autoMode` is read from user settings only, so `.22`'s
  trade-flow block stays in its `~/.claude/settings.json` and is deliberately not pruned.
  It wires nine `guard.py` modes: `standard` and `tdd` on edits and on Bash (where `tdd` judges a
  `.py` a command writes, since 2026-10-23), `spec` / `review` / `interactive` / `sshself` / `ci` on
  Bash, `context` on the prompt, and `stop` at the end of a turn. `sshself` (2026-11-16) refuses an
  ssh/scp/rsync to the host it runs on; `stop` reports a red `[ci] gate` and never blocks. The
  standard owns `hooks.Stop` whole, as it does `PreToolUse`: a host's own Stop hook is replaced. **`ci` joined that list on 2026-08-24**, and its absence is worth
  recording: `ci_block` had been implemented since 2026-08-16 and wired by hand on `bb` and `.22`
  only, so on seven hosts the gate a repo declared in its own `guard.toml` had never run once. The
  merge is recursive but not additive **within** a list — each hook event's list is replaced whole — so the
  hand-wired copy on `.22` was removed by the very deploy that would have carried it, had it been
  in the standard. Anything wired on one machine is wired nowhere until it is in this file, and
  `verify.yml` now asserts the modes themselves rather than only that `PreToolUse` exists — that
  older check is true of a host with a single hook in it, which is how seven hosts passed.
- The `pyright-lsp@claude-plugins-official` plugin, and a PATH line in
  `.profile`/`.zprofile`/`.bashrc` so `~/.local/bin` + `~/.npm-global/bin` resolve in
  whatever shell Claude Code spawns. **`.zshrc` is not in that list** — `provision-shell.yml`
  owns that file whole, and zsh reads it only when *interactive*, so `zsh -lc` (what the hooks
  and `verify.yml` use) never sourced the line anyway.
- The user-scope MCP servers in `mcp_servers` — today only Context7, the hosted endpoint
  `https://mcp.context7.com/mcp` (read-only, no key). They live in `~/.claude.json`, which Claude
  Code rewrites itself, so the play registers them with `claude mcp add` when `claude mcp get`
  says they are absent, rather than shipping a file. Read-only servers only: an `mcp__*` call never
  reaches `guard.py`. `verify.yml` asserts each is registered with its URL, not that it connects.

`ruff` and `pyright` are **no longer installed here** — they are prerequisites, asserted like the
others. Proxmox template 8003 bakes them; see "Prerequisites" below. That rule covers the Claude
toolchain only: the **shell** standard works the other way and installs what it needs — see
"The shell standard" below for why the two differ.

## How `claude` is meant to run: quiet, at medium effort

**Non-verbose, and `effortLevel: "medium"`.** Both are the intended way to run Claude Code on every
machine this repo touches, and neither is a per-host preference to be tuned in the moment.

`effortLevel` is **enforced**: `settings.standard.json` sets `"effortLevel": "medium"`, every
deploy merges it in, and `verify.yml` asserts the host's value equals the standard's — as it does
for `model`. Until 2026-10-10 neither was read back, and three sources named three models.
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

`claude-config/settings.json` is what the control node runs and `settings.standard.json` is what
the VMs get. `negative-tests.sh` fails if the two disagree on any key both name.

### The `env` block: what an alias means

`model` speaks for the main loop only. The agents name **aliases** (`model: sonnet`, `opus`,
`haiku`), an alias resolves per *binary version*, and each VM updates itself — so two hosts a few
releases apart could run different subagent models under a green `model` assert. Since 2026-10-11
`settings.standard.json` pins every alias in `env`:

| Variable | Pinned to |
| --- | --- |
| `ANTHROPIC_DEFAULT_OPUS_MODEL` | `claude-opus-5-5` |
| `ANTHROPIC_DEFAULT_SONNET_MODEL` | `claude-sonnet-5-5` |
| `ANTHROPIC_DEFAULT_HAIKU_MODEL` | `claude-haiku-5-5` |
| `ANTHROPIC_DEFAULT_FABLE_MODEL` | `claude-fable-5-1` |

`verify.yml` reads all of `env` back against the standard, and closes the two ways round a pin:

- `env.CLAUDE_CODE_SUBAGENT_MODEL` and `env.ANTHROPIC_MODEL` in a host's `settings.json`. The first
  puts every subagent on one model whatever its frontmatter says. The deploy **prunes** both and
  verify refuses them; a test fails if those two lists disagree.
- A model variable exported by the login shell (`~/.zshenv`, `~/.zprofile`), which sits outside
  `settings.json` altogether. `~/.zshrc` is already held byte-identical by the shell play.

Bumping a model is one PR here, plus the same value in `claude-config/settings.json`.

## What it deliberately does **not** deploy
- **`permissions`** — the laptop runs `defaultMode: "auto"`; auto-approve is a per-machine security
  choice and each VM keeps its own.
- Machine preferences: `theme`, `tui`, notification toggles, `isolatePeerMachines`.
- `githooks/`, `tests/`.

`projects/*/memory/**` **is** deployed as of 2026-08-17 — it used to be excluded here as
"path-keyed to the laptop". See "Project memory" below for what changed and what it costs.

## Project memory

`~/.claude/projects/<path-key>/memory/*.md` is keyed by the repo's **absolute path on that host**,
with `/` rewritten to `-`. A note only loads where the path matches, and a miss is **silent** — Claude
Code finds an empty directory and says nothing.

That cost a day on 2026-08-16/17. `.22` ran with 4 memory notes where the repo had 51, because the
key was `-mnt-projects-trade-flow` (`.16`'s path) and `.22`'s repo is at `~/projects/trade-flow`.
Both halves were broken: the key was wrong, **and** nothing copied `projects/` to the VMs at all.

The canonical key is now `-home-leif-projects-<repo>` — the real path on `.21`, `.22`, `.24`, `.25`,
`.30`. Two hosts cannot match it and alias instead:

| Host | Why it differs | Alias |
| --- | --- | --- |
| bb (MacMini) | macOS has no `/home` | `-Users-leifnaess-projects-trade-flow/memory` → `../-home-leif-projects-trade-flow/memory` |

**Symlink `memory/`, never the key directory.** The key directory is also where Claude Code writes
session transcripts (`*.jsonl`, gitignored), and those belong to the path the host actually uses. On
`.16` the key directory survived the rename holding 23 transcript entries, so a key-level symlink
lands *inside* it and the real `memory/` stays empty — the same silent miss, inverted.

**Do not try to make the absolute paths agree** — the disk layout and macOS both forbid it. Alias at
the key, not at the filesystem.

Verify an alias by counting through it, never by reading the link:

```bash
ls ~/.claude/projects/<host-key>/memory/*.md | wc -l    # must match the repo's count
```

`trade-flow` lives on `.22` alone, which is why `-home-leif-projects-trade-flow` is the canonical key
and bb is the only host still needing an alias. `.16`'s copy was retired on 2026-08-18 — repo, stale
lake, its `tradeflow-lake-refresh` timer and the `-mnt-` alias all removed — once `.22`'s 23:01 run on
2026-08-17 was seen adding a full session: 1,215,648 min5 (+2,106) and 15,660 daily (+27) across 27
symbols, which is exactly 78 five-minute bars x 27. `.16` keeps its 47 historical session transcripts
under the old key; only the `memory` alias went.

`catalyze-ai`, `obsidian` and `agentic-guardrails` exist **only** on `.16`, where `/mnt/projects/…`
*is* the true path, so their `-mnt-` keys are correct and must not be renamed. They ride along to
every VM as inert directories — the cost of syncing the whole tree rather than one hardcoded key.

The sync is **additive** (`delete: false`): every VM writes its own notes under the same tree, and a
mirroring sync would erase them.

## CI and the gate

```bash
make check        # THE gate — ci.yml and the pre-push hook both run this
make check-fleet  # what CI cannot: needs the golden checkout and live SSH
make check-all    # both; run this from the MacMini after touching verify.yml
make deps         # ansible-galaxy collection install -r ansible/requirements.yml
```

`check` is `lint syntax test`: `ansible-lint` at profile `production`, `--syntax-check` on every
playbook, then the suites that need no fleet — 712 checks in all:

| Suite | Covers |
| --- | --- |
| `test_proxmox_tag.py` | the dynamic inventory, stdlib-only |
| `test_insights_summary.py` | the At-a-Glance extractor |
| `test_vm_usage.py` | the VM usage report: cores not fractions, steal since the last run, an empty source raises |
| `test_disk_check.py` | the watchdog's disk verdicts: 80% a note, 90% a failure, backups of deleted or excluded guests, an empty source raises |
| `test_interpreter_pin.py` | the watchdog and the insights runner pin the same absolute, versioned interpreter (`/opt/homebrew/bin/python3.13`) |
| `test_host_contract.py` | each host's contract: a malformed declaration is refused by name, a probe cut short raises, two failed runs are two findings, a container that stays down is one |
| `test_lazy_lock.py` | the LazyVim lock is held: the commit compare, and a restore that repeats until it holds |
| `test_merge_settings.py` | the settings merge and prune, and the deploy's own tasks run against a fixture |
| `test_deploy_floor.py` | the deploy refuses a fleet of fewer than `FLEET_MIN_HOSTS` (5) claude_vms, or one that disagrees with `host_contract.json` |
| `test_deploy_mcp.py` | the MCP registration: one `mcp_servers` list in deploy and verify, probe-then-add, `--check` names what it would add, verify asserts the URL |
| `test_verify_sshself_smoke.py` | verify fires `guard.py sshself` on the VM (refuses 127.0.0.1 and its hostname, allows a forwarded port) and finds the `stop` mode; run here against a real and a stale guard |
| `shell-negative-tests.sh` | the shell play, and the control-node ssh account |
| `devtools-negative-tests.sh` | the dev-tools play: the LazyVim standard, the lock, the pin agreement, and `gh` against stub binaries |
| `gh-current-tests.sh` | the watchdog's check of bb's own `gh`: a release over 75 days old fails, an unreadable one is not healthy |
| `test_vm_isolation.py` | no VM reaches another: the key, reach and Proxmox verdicts, the probe, and the play run against a stub `ssh` |
| `test_gh_standard.py` | `gh`: the order that keeps Ubuntu's 2.45.0 out, and the monthly upgrade on bb |
| `digest-negative-tests.sh` | the Hermes digest must never stay silent |
| `openrouter-credit-tests.sh` | the credit floor, driven offline through an SSH stub |
| `disk-check-tests.sh` | the watchdog's disk wiring: an unreachable VM or pve fails, one check per pve finding |
| `host-contract-tests.sh` | the contract's wiring: hosts from the contract, an unreadable contract or host fails, a note stays a note |
| `purge-caches-tests.sh` | the monthly cache purge: what it freed, nothing as an empty line, a failure named, even when the timeout's watcher is slow to die |
| `vm-verify-tests.sh` | the weekly verify — the wrapper, the watchdog's reader, and one-run-one-finding |
| `watchdog-findings-tests.sh` | NEW vs REPEAT, when a repeat can clear, and the self-clearing state file |
| `authoring-host-tests.sh` | unpushed standard work, the machine list, and which paths a robot writes |
| `preflight-negative-tests.sh` | preflight itself: a preflight that cannot fail is decoration |
| `tradeflow-bars-tests.sh` | the nightly's delta, and a count that goes backwards |
| `agent-coverage-tests.sh` | every plist this repo ships is watched by the watchdog |
| `env-file-tests.sh` | the control node's `.env` and LAN prefix: the loader, the loud checks, one name per value, and no `192.168` address outside `docs/` |
| `watchdog-catchup-tests.sh` | the run after a boot that missed 06:40: the slot decision, the second agent, the network wait |
| `aios-backup-pull-tests.sh` | the backup pull at login: runs at load, waits for the source, fails loudly without it |
| `aios-mirror-dir-tests.sh` | one mirror location (`AIOS_MIRROR_DIR`) read by the pull and the watchdog; a missing mirror directory is named, not reported as "no dump" |
| `watchdog-digest-tests.sh` | the Hermes side of the watchdog: yesterday's report is stale, this morning's is not |
| `watchdog-golden-cron-tests.sh` | the golden checkout is on `master` and current (a branch with no upstream is named, not garbled); every Hermes cron job is present by name |

Exclusions live in `ansible/.ansible-lint`, each named with the condition that would end it —
never a profile downgrade.

**`preflight-negative-tests.sh` ran nowhere at all until 2026-08-16** — no Makefile target, no
workflow, no mention here. It had been written, it passed when anyone ran it by hand, and nothing
ever did. Wiring it in immediately found two of its eight cases already broken: one set
`PREFLIGHT_AUTHOR_HOST` after that option had become a list, so it configured nothing and the case
passed against the default; the other asserted "a healthy estate passes" against the **live** estate,
which had a real finding in it that day. Both passing cases are fixture-driven now — a temp golden
checkout with its own bare origin, and a temp `~/.claude` via `PREFLIGHT_AUTHOR_HOME` — so the suite
proves preflight's logic rather than the estate's mood, and runs anywhere. Two cases were added with
that fixture: untracked work on an author machine fails, and a locally modified `settings.json`
still passes.

`check-fleet` is excluded from the gate by name, not by silence. `negative-tests.sh` builds its
fixture out of the golden checkout (a separate private repo); `claude-version-tests.sh` ssh's to the
VMs, asserting that an unreachable host **fails** — on a GitHub runner every host is unreachable, so
it would go red for the one reason that proves nothing; and `insights-negative-tests.sh` is
macOS-only, which the first CI run demonstrated rather than anyone assuming. That suite exercises
`scripts/insights-report.sh`, which hardcodes `/Users/leifnaess/.local/bin/claude`, and the test
itself uses BSD `sed -i ''` — GNU sed reads the expression as a filename. Its portable half was
split out into `digest-negative-tests.sh` on 2026-08-14 and now runs in the gate; only the five
runner cases remain fleet-bound.

**Turning the gate on found a real dependency bug.** `ansible.posix` was never installed on the
control node at all: it happened to ship inside the Homebrew `ansible` formula, so every deploy had
been relying on that, and `ansible-lint` — which runs in its own environment — could not resolve
`ansible.posix.synchronize`. It is now declared in `ansible/requirements.yml` and installed by
`make deps`.

## Prerequisites (control node = MacMini)
- `ansible-core`, `ansible-lint`, and the collections in `ansible/requirements.yml`
  (`make deps`). Do **not** rely on the Homebrew `ansible` bundle to supply `ansible.posix` —
  that is what hid the missing declaration until CI was added.
- The golden checkout:
  `git clone git@github.com:BigCandyBunny/claude-config.git ~/Claude-Workspace/sources/claude-config`
- SSH access to each VM as the user that owns `~/.claude` there.
- Each VM authenticates to GitHub with its own `~/.ssh/id_ed25519`. The standard is
  `house/git.md` § GitHub access; this repo **verifies** credentials, it never provisions them.

- `.env` at the repo root: `cp .env.example .env`. See *The control node's `.env`* below.
- `~/.config/lan-prefix`: the LAN's first three octets, one line, mode 600. See *The LAN prefix* below.

On each VM: `python3 >= 3.11` (guard.py needs `tomllib`), `jq`, `git`, `rsync`, `ruff`, `pyright`.
The playbook asserts these and fails loudly rather than installing a standard that cannot run.

Clone VMs from **Proxmox template 8003** (`ubuntu-24.04-golden`), which bakes all of them plus the
`~/.zprofile` PATH line. A host that fails this assert predates the template; either rebuild it from
8003 or `uv tool install ruff pyright` by hand. The playbook used to install the toolchain itself,
through a ladder of `uv`-else-`npm`-else-warn guards written for five VMs with five different
substrates — that ladder is gone, because the template removed the class of problem.

**What `provision-shell.yml` requires: nothing.** It installs `starship` (version-pinned) and
`micro` itself, on every Linux VM, every run. That is a deliberate reversal of the rule above, and
the reason is in the measurement — see the next section.

## The shell standard

`ansible-playbook provision-shell.yml` gives every Linux VM one identical interactive shell, so a
Ghostty/tmux pane looks the same whichever host it is attached to. It deploys `~/.zshrc`,
`~/.config/starship.toml` and `~/.config/micro/settings.json` from `ansible/files/`, installs
`micro`, and pins `starship` to a single version declared once as `starship_version`. Since
2026-09-16 the `.zshrc` also carries `alias lg=lazygit` and `EDITOR=nvim`, for the tools the
dev-tools standard installs. Since 2026-10-21 the prompt is `.22`'s two-line layout (input on its
own line, so a long command gets the full width), and the `.zshrc` pins `LC_CTYPE=en_US.UTF-8`
so æøå survive the Mac's forwarded `LC_CTYPE=UTF-8`; the play asserts `en_US.utf8` exists. Since
2026-10-26 the prompt also shows the user, and the git branch and status in their own colours
(`.22`'s edit of 2026-10-25, adopted as the standard).

**Why this one installs when `deploy-claude-standard.yml` asserts.** The difference is ownership,
not inconsistency. Claude Code's prerequisites have an owner — template 8003 bakes `ruff` and
`pyright` — so a host missing them predates the template and should be rebuilt rather than patched.
`starship` has no owner. It reached all eleven hosts through `curl | sh` at whatever moment each
host happened to be built, and a survey on 2026-08-14 measured the result: **six** starship versions
(1.21.1 → 1.26.0), **ten distinct `~/.zshrc` hashes across eleven hosts**, `micro` missing on three,
and two divergent `starship.toml`. An assert can name that drift on every run, forever, and never
end it. Where a tool has no other owner, Ansible takes ownership — which means installing and
pinning.

The source of `~/.zshrc` was `<lan>.31` ("infer"), decommissioned in the same work; the repo now
holds the only copy. It is that host's file minus the duplicated `starship init` and its three
redundant PATH exports (`~/.zprofile` owns PATH), with two lines guarded: `~/.local/bin/env` and the
`uvx` completion are absent on the appliance hosts — `.26` (NFS), `.29` (docker/cloudflared) and
`.30` (n8n) run no Python and have no `uv` by design — and unguarded they print an error on every
interactive shell there. Since 2026-10-21 a third guarded line sources gcloud's zsh completion from
`/usr/share/google-cloud-sdk/completion.zsh.inc`, which exists only where the apt package
`google-cloud-cli` is installed (`.22` today); everywhere else it is a no-op.

`tmux` is deliberately out of scope, as is the MacMini control node: the play targets `linux_vms`.

**It also owns one block of `~/.ssh/config`: the account to use for the control node.** The VMs log
in as `leif`; `bb` is macOS, where the account is `leifnaess`. So `ssh <lan>.15` from a VM
offered a user that does not exist there and failed at authentication — measured on `.28`, `.29` and
`.20` before this landed, and `.29`/`.28` had no `~/.ssh/config` at all. The block is written at the
top of the file, and it is a `Match final`, not a `Host`:

```
# BEGIN ANSIBLE MANAGED BLOCK: control node account
Match final host <lan>.15,bb,bb.jrc,bb.justresults.no
  User leifnaess
# END ANSIBLE MANAGED BLOCK: control node account
```

- `Host <lan>.15` would fire only when that literal string is typed. `final` forces ssh's second
  config pass, which is the only point at which `HostName` substitution has happened — so an alias
  pointing at the control node is covered too. `vm-420` already has one (`macmini-tunnel`).
- **First-obtained-value wins in `ssh_config`**, which is why the block goes at BOF. Below an
  existing `User`, it would parse cleanly, change nothing, and read as if it applied. An alias that
  sets its *own* `User` still outranks it — deliberate: a local override should beat an estate
  default.
- `blockinfile`'s `validate` runs `ssh -G -F %s`, so a file ssh cannot parse never lands. That also
  makes the OpenSSH floor loud rather than silent: `Match final` needs 8.4+ (the estate is 9.6), and
  an older host would fail the task instead of ignoring a block that reads as if it worked.

`verify.yml --tags shell` checks this by **outcome**, not by grep — it runs `ssh -G` (which resolves
config without touching the network) for all four names and asserts each comes back `leifnaess`.
That is the only probe that tells "the block is in the file" apart from "the block wins".
`tests/shell-negative-tests.sh` covers four ways it can be wrong, including a local `Host` block
above the managed one and the tidy-looking `Host`-instead-of-`Match final` simplification. Those
cases run against a **sentinel** account, not `leifnaess`: the control node runs the suite *as*
`leifnaess`, so a fixture with no block at all would print the right answer by default and pass
while broken. The real value is pinned by the cross-playbook agreement check instead.

```bash
ansible-playbook provision-shell.yml --check --diff   # dry run
ansible-playbook provision-shell.yml --limit vm-420   # canary, then LOOK at the prompt
ansible-playbook provision-shell.yml                  # the fleet
ansible-playbook verify.yml --tags shell              # assert it stayed converged
```

## Fleet SSH host keys — `known-hosts.yml`

Every machine (the VMs, `bb-laptop` and bb itself) gets `~/.ssh/known_hosts.fleet`, one line per
machine pinning its ed25519 key under its address, `<name>.justresults.no` and `<name>.jrc`, and a
`Host *` block at the top of `~/.ssh/config` that makes ssh read it after the user's own file:

```
Host *
  UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts.fleet
```

Why: on 2026-12-10, after the LAN renumber, yolo's report on vm-222 failed to reach vm-225 with
`Host key verification failed`. Nothing managed host keys between machines.

- **User-level, not `/etc/ssh/ssh_known_hosts`.** `sudo` needs a password on bb and the laptop, and
  every push between machines runs as the user. Root and service accounts do not get the file.
- **Refuse, never drop.** `files/fleet_known_hosts.py` builds the file on bb and fails on a machine
  with no key, no PTR record in `justresults.no`, a name whose address points elsewhere, or a key
  that **differs from the one bb's own `~/.ssh/known_hosts` holds** for that address or name, or that bb marks `@revoked`. That
  anchor matters because Ansible connects with `host_key_checking = False`.
- **Every VM and bb must answer;** a sleeping laptop is warned about and left out of every file
  until the next run. A silent VM ends the run before anything is written. bb's own config is
  refreshed only by a full run: `--limit localhost` matches nothing, localhost being implicit.
- **`--limit` still writes the whole fleet:** the keys are read by a delegated, run-once `setup`.
- **Proved, not assumed:** the play asserts with `ssh -G` that ssh reads both files, the user's first.
- **Run on its own, not by the deploy.** The deploy's author-hosts play must stay last, and a play
  whose every host fails ends the playbook, so importing it would couple a bad laptop to the keys.
  `verify.yml --tags known_hosts` checks every VM weekly, so a renumber or a new VM is a FAIL until
  this is run. Tests: `tests/test_fleet_known_hosts.py`.

```bash
ansible-playbook known-hosts.yml --check --diff --limit vm-428   # dry run, one host
ansible-playbook known-hosts.yml                                 # every machine
ansible-playbook verify.yml --tags known_hosts                   # assert it stayed so
```

Rollback, per machine: delete `~/.ssh/known_hosts.fleet` and the block marked
`ANSIBLE MANAGED BLOCK: fleet known hosts`. The users' own `known_hosts` files are never written.

## No VM reaches another

Production, development and the agent host are separate so that one of them going wrong stays there.
What separates them is set in four places (SSH keys, the tailnet policy, ufw, the Proxmox firewall),
and none of them can say whether the whole still holds. `verify.yml --tags isolation`, weekly through
`vm-verify`, asks the machines:

- **Keys.** No VM, nor the Proxmox node, bb or the laptop, accepts a key a VM holds, unless the line
  has `restrict` and `command=`. Forwarding stays off, or both `permitopen=` and `permitlisten=` hold
  it to named loopback ports: the first limits only `-L`, the second only `-R`. Keys are read from
  the private files on each VM at run time, so nothing is listed here.
- **Reach.** Each VM tries every TCP port the others listen on at that moment, over the LAN and the
  tailnet, IPv4 and IPv6. A refusal counts as an answer: the packet got through.
- **The approved links answer, and nothing else does.** They are in `~/.config/vm-links.json` on bb,
  mode 600 and not in this repo, because the list is a map of the estate. No file, no check: it fails.
- **Proxmox filters every running guest**, so a new VM without a rule file, `firewall=1` or its
  `claude_vms` tag is named.
- **Tailscale SSH is off.** It ignores `authorized_keys`.

A VM that cannot be asked, that reaches nothing at all (the Proxmox node is the control), or whose
answer cannot be true (no login key, port 22 not open, not read as root) is a failure. A laptop that
is away is a note; one that refuses bb is a failure. It does not see UDP, keys kept outside `~/.ssh`,
root's logins on bb and the laptop, the ports of a machine that is not a VM, what a `command=`
program itself allows, or the port `tailscaled` opens for its own traffic, which no policy closes.

```bash
ansible-playbook verify.yml --tags isolation     # about 30 s
```

A new link is a line in `~/.config/vm-links.json`:
`{"from": "vm-1", "to": "vm-2", "port": 22, "net": "lan", "why": "…"}`, `net` being `lan` or `tailnet`.

## The dev-tools standard — yazi, lazygit, LazyVim, gh

`ansible-playbook provision-devtools.yml` installs `yazi` (with `ya`), `lazygit`, Neovim with the
LazyVim starter, and `tree-sitter` on every Ubuntu VM, each pinned to one version declared once
in the play. Same ownership argument as the shell standard: none of these has another owner. The
reference is the MacMini, where all three arrived via brew and `~/.config/nvim` is the stock
`LazyVim/starter` (verified byte-identical to upstream on 2026-09-16) plus its `lazy-lock.json`.

The three tools cannot come from Ubuntu 24.04's archive: it has no `yazi` or `lazygit`, and its
`neovim` is 0.9.5 where LazyVim requires >= 0.11.2. So each is a **GitHub release asset pinned by
version and sha256**, probed before download (a converged host makes zero network requests) and
asserted after install. `yazi` is the release `.deb`, so dpkg tracks it; `lazygit` and
`tree-sitter` land in `/usr/local/bin`; `nvim` unpacks to `/opt/nvim-linux-x86_64` with a symlink
on the PATH.

| Pin | Version | Note |
| --- | --- | --- |
| `yazi_version` | 26.9.1 | = the MacMini |
| `lazygit_version` | 0.65.1 | = the MacMini |
| `nvim_version` | 0.12.5 | current release; the MacMini is on brew's 0.11.5 |
| `tree_sitter_version` | 0.27.0 | LazyVim lists it for nvim-treesitter |

yazi's optional features come from apt where 24.04 can supply them: `file`, `7zip`,
`poppler-utils`, `fd-find` (plus a `/usr/local/bin/fd` symlink — Ubuntu ships it as `fdfind`),
`ripgrep`, `fzf`, `zoxide`, `xclip`, and `gcc` for treesitter parsers. **Deliberately not
installed**: `ffmpeg` (97 packages for video thumbnails no headless VM renders), ImageMagick (yazi
needs >= 7.1.1, 24.04 has 6.9), `resvg` (cargo-only). `~/.zshrc` is not this play's to touch:
`provision-shell.yml` owns it whole, which is where `alias lg=lazygit` and `EDITOR=nvim` live.

**LazyVim** is `ansible/files/nvim-standard/`, the MacMini's `~/.config/nvim` captured whole,
copied to each host (with `backup: true`) and then bootstrapped headless with
`nvim --headless "+Lazy! restore" +qa`, which installs every plugin at the commit the lock names.
The fleet and the MacMini therefore run the same 32 plugins at the same commits. The restore runs
only when the standard changed or the plugin tree is absent. It goes through
`ansible/files/lazy_lock.py`, which restores and then compares every plugin's checked-out commit
with the lock, repeating up to three times until the lock holds — measured on vm-420 on
2026-09-16: on an empty tree the first restore left `gitsigns.nvim` and `nvim-treesitter` at
their branch heads with lazy exiting 0, and the second pinned them. lazy's exit code is not the
verdict; the commit comparison is, and the play asserts it whether or not the restore ran. Mason's language servers install on first interactive launch,
as LazyVim does everywhere.

`verify.yml --tags devtools` compares the standard's files byte for byte (the lock included, so a
`:Lazy update` on one VM shows as drift — the standard moves by re-capturing the MacMini, never
from a VM), validates `lazyvim.json` (LazyVim rewrites its `news` key, so it is parsed rather than
compared), repeats the commit compare through the same script, asserts the four pins, checks the `nvim` symlink
points into the pinned tree, and resolves every apt dependency through a login shell.
`tests/devtools-negative-tests.sh` breaks each of the filesystem checks in a fixture and asserts
verify fails for that reason; the version probes need a Linux VM and are covered by running
verify against the fleet.

```bash
ansible-playbook provision-devtools.yml --check --diff   # dry run; downloads and the restore are skipped
ansible-playbook provision-devtools.yml --limit vm-420   # canary, then ssh in and open nvim, yazi, lazygit
ansible-playbook provision-devtools.yml                  # the fleet
ansible-playbook verify.yml --tags devtools              # assert it stayed converged
```

Rollout record: `docs/plans/devtools-rollout-plan.md`.

**`gh` is in the same play and is not pinned**: what is wanted is the current release. Ubuntu
24.04's archive has 2.45.0 and stays there, so the play adds GitHub's own apt repo (signing keyring
pinned by sha256), installs `gh` from it, and adds that repo to the `unattended-upgrades` origins in
`/etc/apt/apt.conf.d/52github-cli`. The daily upgrade run then keeps it current. `gh_min_version`
is a floor that tells GitHub's build from Ubuntu's. `verify.yml --tags gh` asserts the floor, the
repo, the origin, and that the installed release is at most 75 days old: GitHub releases every few
weeks, so an older one means the upgrades have stopped. The other two machines are not this play's.
The MacMini's `gh` is upgraded by `monthly-update.sh` through brew, with the same 75-day bound in
the watchdog ("gh on bb"); the laptop's comes with `omarchy-update`, and nothing checks it. Installing `gh` does not log it in: `gh auth login` is interactive, per host.
Plan and rollout record: `docs/plans/gh-standard-plan.md`.

**Monthly maintenance also reclaims the Docker build cache** on hosts that have Docker
(`update.yml`). `builder prune` only — never `system prune -a`, which would delete tagged images no
container currently runs, and `vm-428` keeps `aios-app:rollback-20260811` precisely so a bad deploy
can be backed out. Added after the watchdog's "disk under 85%" check fired on `vm-428`: one
`aios --prod` rebuild had left 10.7 GB of build cache, 4.3 GB of it reclaimable and none in use.

**It also purges three other caches** (`files/purge-caches.sh`, since 2026-12-07): `uv cache prune`
as the login user (13 GB on vm-222, 8.8 GB on vm-428 when measured), and as root `apt-get clean` and
`journalctl --vacuum-size=500M` (`journal_max_size`). The summary's `caches freed:` line says what
each host gave back; a purge that failed is named there and never marks the host unpatched. The uv
prune is bounded at 300 s: it otherwise waits for ever while another uv process holds the cache, which
would stall the serial run at that host.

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

Since 2026-09-05 template 8003 also sets `ipconfig0=ip=dhcp`, so a fresh clone comes up on the
network rather than with a dead NIC and an unreachable login. `ip=dhcp` is not a literal address,
though, so such a clone still resolves through the VMID convention above. Give any clone that takes
the `claude_vms` tag a static `ipconfig0` matching its octet — otherwise the inventory addresses a
host the lease never assigned. See `docs/pve-8003-ipconfig0-change.md`.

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

The apt tasks are guarded to `ansible_os_family == "Debian"` rather than run unconditionally, so a
guest that is not Debian falls through to the rescue and is reported as errored — running one distro's
patching command on another is a worse outcome than a skipped host.

**vm-326 (`.26`, Omarchy) is not part of the standard** (since 2026-09-25). It is a desktop distro with
its own update flow, excluded in `inventory/proxmox_tag.py` (`EXCLUDED_VMIDS`) from `linux_vms` — so no
provisioning, no verify and no monthly patching. The `pacman` branch that patched it from 2026-08-29,
and the `community.general` collection it needed, were removed with it.

The problem this solves is not out-of-date Ubuntu. Every Ubuntu VM is already on 24.04.4 LTS with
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

**It needs a token that does not expire.** The interactive sign-in has a fixed end date that
`claude auth login` does not move, and launchd cannot renew it. The wrapper hands
`CLAUDE_CODE_OAUTH_TOKEN`, read from `~/.config/claude-oauth-token`, to the `claude` call alone (not
to rsync, ssh or the scp to Hermes), and warns in the log when the file is missing or empty. Once,
in your own terminal on bb:

```bash
claude setup-token                      # interactive; prints the token
umask 077; pbpaste > ~/.config/claude-oauth-token   # after copying it
```

**It unsets `ANTHROPIC_API_KEY` before the call.** `claude -p` prefers an API key over the Max
token, and launchd passes this job the key bb's shell sets (`launchctl setenv`), so until
2026-12-09 every report was billed to the API. The key stays set everywhere else.

It **asserts a new report file appeared** rather than trusting the exit code. `claude -p` returns 0
having produced nothing if the command is unrecognised or the session data is unreadable — the same
vacuous-success shape as the <5-host guard above. `ansible/tests/insights-negative-tests.sh` covers
it with 5 cases — missing binary, rc=0 with no report, an empty report, a missing report directory,
and a positive control proving the runner still accepts a real one.

**It covers the fleet, not just bb.** `/insights` reads only the local `~/.claude/projects`, so
before it runs the wrapper pulls every `claude_vms` host's `~/.claude/projects/*/*.jsonl` into
bb's, with GNU rsync in batch mode. Host project dirs are named after their own paths and sessions
by UUID, so nothing collides with bb's; `*.jsonl` is git-ignored in `~/.claude`, so none of it
reaches `claude-config`. An inventory below `FLEET_MIN_HOSTS` fails the run **before** claude, and
so does a fleet that answers but sends **zero transcripts** — rsync exits 0 when its filters match
nothing, so each host's count is read from `--stats` (`reg:`, what matched, stable on a rerun) and
logged as `N transcript(s) present on <host>`. An unreachable host is logged, the report is still
generated, the summary pushed to Hermes is marked **partial**, and the run then **fails naming the
host** — so does any later failure, which restates it. Every host unreachable fails as such, not as
a filter fault. rsync rc 24 (a transcript deleted mid-pull by Claude Code's cleanup) is a WARN, not
a failed host. Fifteen more cases in the same suite cover this, running the real rsync against a
fixture fleet, so reordering or dropping a filter, dropping `-m`, or counting transfers instead of
matches, turns them red. First live run, 2026-11-16 under
`env -i`: 9/9 hosts, 70 transcripts (33 from vm-222), 283 MB, 9 s.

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

`no.justresults.estate-watchdog` runs on bb at **06:40 Oslo** and asserts 40 things across four
hosts, GitHub, and justresults.no: every launchd agent's program still exists and last exited 0, the
backup mirror is fresh, `/health` answers, the Hermes gateway has the **right `HERMES_HOME`** and all its jobs
present, the weekly fleet verify ran and passed, and no machine is holding standard work GitHub has
not got. **Disk and backups** (since 2026-12-07, judged in `scripts/disk_check.py`): each fleet VM's
root and each enabled pve storage is a note at 80% and a failure at 90%, and an inactive storage
fails; backups of a VMID that is no longer a guest, and of an excluded guest beyond its newest, are a
note that prints the `pvesm free` command. Nothing is deleted for you. It pushes the report to vm-225, where `hermes-watchdog-digest.sh` delivers it at 07:00 UTC.

**Each host's contract** (since 2026-12-08, `scripts/host_contract.json`, judged in
`scripts/host_contract.py`). Every VM declares what must be true on it: ports that listen, units
that are active, timers whose last run is recent and succeeded, containers that run. A host that
declares nothing says why. The watchdog sends each host one probe over ssh and judges the answer
live; every host is also swept for failed units nobody declared, which are a note. A failed timer
names its run's start time and its innermost error, so a new failed run is a NEW finding even when
the error repeats. A probe that does not reach its `END` marker is a failure, never a clean host.
The file is also the watchdog's host list: retiring a VM is one entry removed there.

Added after 2026-12-08: IB Gateway on vm-222 had been down since Sunday's 07:45 auto-restart, no
check looked at it, and the one vm-222 check, which read the nightly's last `Result`, reported the
new fault as a three-day-old repeat of a different one because its text had not changed.

Deploy it the same way as the insights report. **The agent runs the script straight from this
checkout** — there is no copy step, so a `git pull` is the whole deploy:

```
cp ansible/scripts/no.justresults.estate-watchdog.plist ~/Library/LaunchAgents/
cp ansible/scripts/no.justresults.estate-watchdog-catchup.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/no.justresults.estate-watchdog-catchup.plist
ansible/scripts/estate-watchdog.sh            # run it once and read the report
ansible/tests/watchdog-catchup-tests.sh       # 13 tests; the run after a boot that missed 06:40
ansible/tests/ci-watchdog-tests.sh            # 5 tests
ansible/tests/analytics-watchdog-tests.sh     # 8 tests (2 skip without an API key)
ansible/tests/vm-verify-tests.sh              # 20 tests; the weekly verify, both halves
ansible/tests/watchdog-findings-tests.sh      # 40 tests; NEW vs REPEAT, and when a repeat can clear
ansible/tests/authoring-host-tests.sh         # 26 tests; unpushed standard work, author hosts current, the one list
ansible/tests/agent-coverage-tests.sh         # 4 tests; no scheduled job may go unwatched
ansible/tests/claude-version-tests.sh         # 19 tests; the fleet against itself AND against the release
```

**The catch-up run.** launchd runs a missed 06:40 at the next *wake*, and not at all after a
power-off: bb was shut down over 06:40 on 2026-10-11 and that morning's watchdog never ran, while the
day-old report was still inside the digest's 30 h staleness bound. `estate-watchdog-catchup` is a
second agent that fires at login and runs the same script with `--if-missed`: it does nothing if the
last 06:40 slot already has a run after it (a manual one counts), and otherwise waits up to five
minutes for the network and runs the full watchdog. It is a separate agent because a
`launchctl kickstart` of the daily one must always run, and one plist cannot tell the two triggers
apart. What it does **not** do is make Hermes speak: the digest reads the report at 07:00 UTC only,
so a catch-up after that hour refreshes the report and the findings state but reaches the phone the
next morning, if at all.

**What Hermes says when the morning's run did not arrive.** `hermes-watchdog-digest.sh` on vm-225
calls the report stale once it is more than **6 hours** old (30 until 2026-10-11). A report that
arrived this morning is 1 h 20 to 2 h 20 old when the digest reads it, so six leaves room for a late
run and none for yesterday's. At 30 a single missed morning was invisible: yesterday's report, 26 h
old, was read as today's — silence if it was clean, yesterday's findings re-sent if it was not. A
bound wider than the interval between runs only fires on the second miss. The stale message now
carries the two commands to run on bb.

**It must not report its own history** (added 2026-08-25). On that morning the report carried
3 PROBLEMs and there was one fault. Two lines were the *previous Monday's* vm-222 failure — read
once from launchd's exit code and once from `~/.vm-verify-status`, both of them records of a job
that fires weekly, so neither could change before the next Monday however thoroughly the fault was
fixed. The third was a `projects/*/memory/*.md` note that **Claude Code's auto-memory had written**,
reported as "standard work on one disk only". One class, three mechanisms: a watchdog restating what
it already said, in the voice it uses for a fire.

The header has always reasoned about the false-*green* half of this — launchd keeps
`last exit code = 0` for ever. This is the false-*red* mirror, and nothing is suppressed to fix it:

- **`finding_key` gives a finding an identity** that survives a day passing (the `(25h ago)` suffix
  is normalised) but not a changed fault (`vm-222` and `vm-223` stay distinct, and so do exit 2 and
  exit 4). `~/.estate-watchdog-findings` remembers when each was first seen, so the headline reads
  `NEW` or `REPEAT since 08-24 (1d)`. The file is rewritten to exactly the current set, so a cleared
  finding falls out — it is self-clearing, never a growing mute list.
- **A repeat carries the two facts that make it actionable**: `cannot clear before Mon 2026-08-31
  05:30 (in 6d)`, read from the *installed* plist's `StartCalendarInterval` (`launchctl print` does
  not expose a next-fire date), and the `launchctl kickstart -k` line that forces it sooner.
- **One run is one finding.** `AGENT_STATUS_READER` names the agents whose verdict a status file
  already carries; for those, a non-zero exit code becomes corroboration —
  `rc 2 — verdict carried by "weekly fleet verify"` — not a second problem. Safe only because
  `vm-verify.sh` writes that file on **every** path out including its refusals; another agent needs
  the same proof, not the assumption.
- **Machine-written paths are a note, not an alarm.** `STANDARD_ROBOT` is `projects/*/memory/*.md`,
  which is the whole of what `~/.claude/.gitignore` admits from that tree. They stay counted
  (`1 memory note(s) uncommitted (machine-written)`) and visible on every problem day and on the
  Monday heartbeat, so nothing sits unseen for more than a week — they simply stop raising an alarm
  about work no human did.

**The fix's own first bug, found one run later.** Plenty of evidence is not a single line — a failed
`git fetch` prints four and a blank — and the state file is one tab-separated record per finding. So
a key holding a newline wrote a record that read back truncated at its first line, never matched the
full key again, and would have reported `NEW` every morning for ever: the precise failure the file
exists to prevent, surviving in the case the first version did not test. `finding_key` now collapses
whitespace (**collapses, never truncates** — the later lines are where a failure says what went
wrong, and two faults sharing an opening line must stay two findings), and `render_finding` indents
every evidence line under its bullet and drops blank ones, so a multi-line finding cannot read as
several on a phone.

The rule that generalises, and the reason the fix was worth more than the three patches:
**a fix is not done until the job that found it has run again.** Verified the same day — vm-222's
`guard.py` already matched the golden checkout, a kickstart flipped `~/.vm-verify-status` to
`OK · 9 hosts, 0 failed`, and the report went from 3 PROBLEMs to all clear.

**Is the standard all on GitHub?** (added 2026-08-16). Three lines: one per machine in
`golden_author_hosts`, plus the golden checkout the deploy reads. Preflight asks the same question,
but only when someone is deploying — between deploys a machine can sit on unpushed work for weeks,
which is precisely what had happened when this was written. `ahead` fails; `behind` passes and says
so, since origin already has more — and a second line per machine, **standard current on**, fails it
(added 2026-10-23), because an author host's `~/.claude` is a clone the deploy never reaches: its own
hooks are whatever it last pulled, and bb and bb-laptop had both sat 9 commits behind for ten days; untracked files count, because a commit count cannot see the
2098 lines of skills that were sitting on `bb` in no commit at all; `settings.json` is exempt as
per-machine. The probe sends a **literal** `~/.claude` rather than an expanded path — the first live
run reported "no checkout" about `bb-laptop` because the control node's `/Users/leifnaess` had been
baked into a command sent to a host whose home is `/home/leif`.

**The weekly fleet verify** (added 2026-08-16). Two lines in the report, and they catch different
things. `vm-verify` is the ordinary agent check — the program exists, the last run exited 0. `weekly
fleet verify` reads `~/.vm-verify-status`, and it is there because of what an exit code cannot say:
launchd keeps `last exit code = 0` for ever, so an agent that stopped firing in July still reports
success in August, identical to a green run this morning. Only the file's **mtime** separates them,
so a status older than 8 days fails the check no matter what it records. Staleness is judged before
the recorded verdict deliberately — when a run failed *and* was three weeks ago, "this has not run
in three weeks" is the finding and the recorded failure is three-week-old information.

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

The dump itself runs on `vm-229`, where the stack lives since 2026-12-07 (before that `vm-428`;
`~/projects/aios/scripts/aios-backup.sh`, cron `17 3 * * *` UTC). The app publishes
`127.0.0.1:8010` there, since Coolify holds `:8000` (an untracked `docker-compose.override.yml`).
bb's part is the offsite copy: `no.justresults.aios-backup-pull` rsyncs
`vm-229:~/backups/aios/` to `~/backups/aios-mirror/` at **06:12 Oslo**, after the dump — and again at
every login. The location is `AIOS_MIRROR_DIR` in `.env`, read by the pull and by the watchdog's
"aios dump mirrored" check alike, so moving the mirror to an external volume is one edit. Unmounted,
the volume's path under root's `/Volumes` cannot be created, so the pull fails rather than writing
to the internal disk, and the watchdog reports the missing directory by name. launchd runs a missed slot at the next wake, not after a power-off: bb was shut down
over 06:12 on 2026-10-11 and the mirror reached 35 h of its 36 h limit while that morning's dump sat
on vm-428. A pull is idempotent, so the same agent simply also runs at load (`RunAtLoad`), with no
decision about whether a slot was missed. What it needs is patience: the script waits up to five
minutes for the aios host to answer before it fails, since at login the network may not be up yet.

**bb pulls; the aios host does not push.** vm-428 held no ssh credential for bb (verified 2026-08-10:
`Permission denied (publickey)`), and that is the right direction to leave it — a backup host that
the backed-up host can write to is a backup host that a compromise of that VM can erase.

Both halves refuse to pass vacuously:

- The dump script restores every backup into a scratch database and compares the schema before
  pruning. `pg_dump` can exit 0 having written a truncated archive, and a backup nobody has restored
  is a hypothesis. `--verify-only <dump>` re-runs just that check against an older file.
- **`pg_restore --list` does not catch truncation.** The table of contents sits at the head of a
  custom-format archive, so listing a cut-off dump succeeds. Only the real restore catches it —
  which is the entire argument for restoring on every run rather than listing. A negative test
  asserts exactly this (`scripts/aios-backup-tests.sh` in the aios repo, 5 cases).
- The pull asserts a dump is present and newer than 36 hours. `rsync` exits 0 when it faithfully
  copies nothing, so an empty or frozen mirror would otherwise read as a healthy backup.

First run: 307MB database, 61MB archive, 48 seconds including the restore.

### VM usage — the input to sizing

`ansible/scripts/vm_usage.py`, run by hand on bb, reports for each running `claude_vms` VM its
CPU in cores over the last week (average, 95th percentile, peak, from Proxmox's own RRD) and the
guest's steal time (from `/proc/stat`: vCPUs runnable while the host ran something else). It
writes `~/reports/vm-usage/<date>.md` and appends to `history.csv` there, so steal is reported as
the delta since the last run. Run it weekly while sizing; a skipped week loses the week view's
finer buckets but not the month view. A source that returns nothing is a `FAILED` row and exit 1,
never an idle VM.

A VM's `sockets` setting is only the topology the guest sees: it does not place the VM on a
physical socket. Keeping a VM on one socket takes `numa: 1` and an `affinity` pin to that
socket's cores.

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

**One group is hand-kept, and it is not a VM.** `inventory/author_hosts.yml` adds `author_hosts`
(`bb-laptop`), read alongside the script via `ansible.cfg`'s `inventory =` list. The laptop's
`~/.claude` is a git clone of `claude-config` holding untracked skills of its own (`omarchy`,
`diagnose-crash`), which the `claude_vms` mirror's `rsync --delete` would remove; and it is Arch,
which the apt plays in `linux_vms` do not speak. So the deploy gives it one play of its own:
a bounded `git fetch` (60 s), a fast-forward proof, then `git merge --ff-only` on `master`.
A feature branch, a divergence, or an incoming path that would overwrite local work (a modified,
untracked or *ignored* file — git overwrites ignored ones silently) fails loudly, in `--check` too; a sleeping laptop
prints `WARN … NOT pulled`. It is the deploy's last play: a play whose every host fails ends the
playbook, so earlier in the order a laptop on the wrong branch cancelled all nine VMs. bb, the other author host, is the control
node and pulls its own `~/.claude`. `tests/test_author_hosts.py` runs the play against a fixture
clone and fails if any other play ever targets `author_hosts`, `bb-laptop` or `all`.

**"The fleet" is nine Linux guests, and the estate is not.** VM **327** (`.27`, name `win`) is
Windows Server 2025 — `ostype: win11`, OVMF, TPM — and carries neither tag, so it appears in no group
here and no playbook in this repo has ever addressed it. `proxmox-estate` records it as out of scope
for Tofu; this line exists because nothing in *this* repo did, and the omission reads as "there is no
such host" rather than "it is excluded on purpose". It answers SSH on 22 with a host key of its own,
so a LAN sweep finds it looking exactly like a fleet member. Scope host work to
`ansible-inventory --graph claude_vms` (or `linux_vms`), never to a /24 or a hand-typed list — the
hand-typed list is how `.23` went unwatched.

## Use
1. Wherever you edit `~/.claude` — the laptop, `bb`, either — **commit and push**. An edit that stays
   in a working tree reaches no VM, and preflight fails rather than deploying around it.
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
| Any machine in `golden_author_hosts` has unpushed commits or uncommitted paths | **fails** — commit and push there, then pull |
| A *remote* machine on that list is unreachable | **warns**, names the commit being deployed, continues |
| The *control node's* own `~/.claude` cannot be read | **fails** — this machine cannot be asleep |
| The control node's `rsync` deletes without reporting it (preflight only) | **fails** — `brew install rsync`; macOS's openrsync prints `*deleting` without the `--out-format` prefix `ansible.posix.synchronize` counts, so a removal-only deploy reads `changed=0` |

The second check is the one no local state can answer: the checkout can match `origin` perfectly
while some machine holds the newer work. A sleeping laptop must not block a deploy, so that case is
reported rather than treated as a pass — but the control node is not a sleeping laptop, which is why
it is judged differently.

**It is a list, and that is the fix for a real failure.** `golden_author_host` used to be a single
hardcoded `bb-laptop`, declared independently in the playbook and in `preflight.sh`. On 2026-08-16
that was still true while every edit had moved to `bb`: preflight reported **ALL PASS** about a
machine that had authored nothing in weeks, and never looked at the one being typed on — which held
2098 lines of skills in no commit at all. Green for the wrong reason is worse than red. The list is
now declared in three files (playbook, preflight, watchdog) and `tests/authoring-host-tests.sh`
fails if they disagree.

**`settings.json` is exempt** from the dirty count, on every machine. It carries
`permissions.defaultMode`, which is a per-machine choice by the same rule that
keeps `permissions` out of the deploy entirely — so it is legitimately dirty forever, and counting
it would make the check red by design. `house/enforcement.md` is explicit that a guard which cries
wolf gets muted. The exemption is one path, not a mood: real work beside it still fails.

**Anything else that is machine-local belongs in `claude-config`'s `.gitignore`, not in this
exemption list.** That repo is an allowlist, so ignoring is its native way of saying "on this disk,
not in the standard", and an ignored path never reaches the dirty count at all — no special case
here, and the check keeps its ability to go red for real work. `skills/graphify/` and
`skills/jmux-control/` went that way on 2026-08-16: 2098 lines of command reference for CLIs
installed at `~/.local/bin` on bb alone. Committing them would have deployed a skill to ten hosts
that would pick it up, follow it, and only then discover the binary is absent. The trade is stated
rather than hidden — they are bb-local and unbacked, and if either ever matters it wants its own
repo.

Deliberately deploying an older or local-only state:

```
ansible-playbook deploy-claude-standard.yml -e allow_stale_source=true
```

`golden_author_hosts` (`GOLDEN_AUTHOR_HOSTS` in `.env`, default `bb-laptop,localhost`) lists the machines whose `~/.claude` may hold
work `origin` has not got. It is **not** "the canonical machine" — GitHub is canonical, structurally:
this play deploys the read-only checkout and never any machine's live `~/.claude`, so `origin`
defines the standard by construction, and being the orchestrator does not make `bb` the source of
truth. Remote entries need a working ssh alias on the control node; `localhost` means this machine,
asked with plain git rather than a round trip through its own sshd.

An **unreachable** author host is a preflight `WARN`, not a `FAIL` (since 2026-09-25): a closed
laptop held every deploy red for days while it could hold nothing reachable. The deploy already warns
and continues on it. The daily watchdog reports it as a **note** since 2026-10-11 — in the report
body, not in the PROBLEM count — because a laptop shut down for a trip was a top-line alarm every
morning it stayed off. Only ssh's own failure is demoted: a host that answers and has no checkout,
or cannot fetch, still fails, and so does anything about the control node. The cost is stated: on a
clean day Hermes stays quiet, so a laptop that is off is visible only in the weekly heartbeat
report. A reachable host with unpushed work is
still a `FAIL`.

The preflight is itself tested — `preflight-negative-tests.sh`, in the gate since 2026-08-16, 19
cases driven against fixtures. `PREFLIGHT_GOLDEN_SRC`, `PREFLIGHT_AUTHOR_HOSTS`,
`PREFLIGHT_AUTHOR_HOME`, `PREFLIGHT_MIN_HOSTS`, `PREFLIGHT_HOST_CONTRACT_FILE` and
`PREFLIGHT_FLEET_HOSTS` (the inventory's stand-in) exist for exactly that: the suite steers the real
script rather than a copy of its logic, so the two cannot drift.

### The control node's `.env`

Gitignored, at the repo root, on bb only; `.env.example` is the tracked list of its keys. It holds
what is a fact about *this machine* or used to be declared in more than one script:

| Key | Read by |
| --- | --- |
| `GOLDEN_SRC` | deploy, verify, preflight, watchdog |
| `GOLDEN_AUTHOR_HOSTS` | deploy, preflight, watchdog — one name where there were three |
| `FLEET_MIN_HOSTS` | preflight, `vm-verify.sh`, `monthly-update.sh` |
| `WATCHDOG_CLAUDE_HOSTS` | watchdog |
| `PROXMOX_VE_ENDPOINT`, `PROXMOX_VE_NODE` | `inventory/proxmox_tag.py`; the endpoint also `vm_isolation.py` |
| `ANSIBLE_PRIVATE_KEY_FILE` | the launchd wrappers, `vm_isolation.py` |

**Nothing that defines the standard for the fleet goes in it.** An unreviewed file on the deployer
that reaches ten VMs is the hazard the read-only checkout exists to prevent; models and pins live
in `settings.standard.json`, which is reviewed, deployed and read back. Tokens stay in their
mode-600 files.

`scripts/load-env.sh` is the one loader, sourced by preflight, the watchdog and both launchd
wrappers — launchd hands a job no environment, so a value exported in a login shell would reach a
deploy typed by hand and none of the scheduled agents. `~/.zshenv` on bb sources the same loader
for interactive `ansible-playbook`. Precedence everywhere: the script's own override
(`PREFLIGHT_*`, `WATCHDOG_*`, `VM_VERIFY_*`) > `.env` > the tracked default.

Every consumer keeps a default, so a missing `.env` is a green run on the defaults. That is why
the loader is quiet and the *check* is loud: `preflight.sh env` and the watchdog's
`control-node .env` line fail when the file is missing or its keys differ from `.env.example`.

### The LAN prefix

This repo is public; the LAN's first three octets are not. They live in `~/.config/lan-prefix` on bb,
beside `~/.config/pve-token`, and proxmox-estate reads the same file. Written `<lan>` in this README.
The last octet stays in the code, because it is the estate's convention: a VMID's last two digits are
the host octet (vm-428 is `<lan>.28`, the control node `<lan>.15`, the PVE node `<lan>.11`).

| Reader | How |
| --- | --- |
| `inventory/proxmox_tag.py` | `LAN_PREFIX`, else the file: the convention address and the endpoint default |
| playbooks (`control_node_host`) | `group_vars/all.yml`: `LAN_PREFIX`, else the file, looked up on the controller |
| the scripts' host defaults | `load_env` exports `LAN_PREFIX` from the file |

**Unlike every `.env` key, the prefix has no tracked default**, because the default would be the
real prefix. A missing or malformed prefix makes the inventory exit non-zero and the playbooks fail
to template it (the message names the file), and it turns preflight's and the watchdog's `LAN prefix` line red. The check never
prints the value. Tests run under `192.0.2` (RFC 5737). `WATCHDOG_CLAUDE_HOSTS` and
`PROXMOX_VE_ENDPOINT` may stay empty in `.env`; their defaults are built from the prefix, so a
renumbered LAN means editing that one file.

```
ansible/scripts/preflight.sh                  # all groups
ansible/scripts/preflight.sh proxmox fleet    # just those
ansible/tests/preflight-negative-tests.sh     # 19 cases; a preflight must be able to fail
```

## Verifying a host
```
cd ansible && ansible-playbook verify.yml        # whole fleet
ansible-playbook verify.yml --limit vm-225       # one host
```
`verify.yml` is **assert-only** — it installs nothing and deploys nothing, and reports `changed=0` on
a healthy fleet. Run it after every deploy.

Three of its checks ask what a host *does*, not what it holds (added 2026-10-23):
- **`~/.claude` is a mirror, not a git clone.** vm-222's became a clone of claude-config on
  2026-10-15, three PRs were committed from it, and every file still matched golden. A clone on a VM
  is an author host nobody declared.
- **`guard.py tdd` refuses, and allows after a red.** In a scratch repo, a source edit whose test
  was never seen to fail must exit 2, and the same edit after a failing assertion must exit 0.
  `guard.py context` exiting 0 is true of a guard that refuses nothing.
- **`guard.py standard` refuses on a mirror, and allows on an author host.** Against a scratch
  `HOME`, a Write into `~/.claude/house/` must exit 2 with no `.git` and 0 with one. The mode is
  wired through `settings.standard.json`, which must agree with claude-config's `settings.json`.

The weekly run is scheduled:

```
cp ansible/scripts/no.justresults.vm-verify.plist ~/Library/LaunchAgents/
launchctl load -w ~/Library/LaunchAgents/no.justresults.vm-verify.plist
launchctl start no.justresults.vm-verify        # run now
tail -f ~/Library/Logs/claude-vm-verify.log
```

`no.justresults.vm-verify` runs `scripts/vm-verify.sh` at **05:30 on Mondays**, an hour before the
estate watchdog. Until 2026-08-16 this was a crontab line in this README that had never been
installed — `crontab -l` on bb said `no crontab for leifnaess`, and every full-fleet verify the
estate had ever had was typed by hand. It is launchd rather than cron for the reason given under
[Scheduling](#scheduling--launchd-not-cron): cron skips a job outright when the Mac is asleep at the
scheduled minute, which for 05:30 Monday is most weeks.

## Updating Claude Code — each VM updates itself

```
cd ansible && ansible-playbook claude-update.yml          # install/re-assert the cron, update now
ansible-playbook claude-update.yml --limit vm-420         # one host
ansible claude_vms -m cron -a "name=claude-update state=absent"   # remove
```

`claude-update.yml` installs a crontab entry named `claude-update` on every `claude_vms` host:
**every six hours** at a per-host minute, `zsh -lc 'claude update'`, logging to
`~/.cache/claude-update.log` on the VM. It then updates once and asserts each host ends with a
**parseable version**, read separately rather than parsed out of the updater's prose.

**Why the VMs and not bb.** Until 2026-09-25 the update was one launchd firing a week on bb
(`no.justresults.claude-update`). Every update needed bb awake, the Proxmox API up and the inventory
resolving. On 2026-09-21 04:30 the Proxmox API was down (`No route to host`), the inventory resolved
0 hosts, the run refused, and the next attempt was a week away — the fleet reached 12 releases behind
upstream. A per-VM cron has no central dependency, and a VM that was off catches up within six hours
of coming back. `update.yml` keeps its own `claude update` step as a harmless backstop.

**What watches it.** `estate-watchdog.sh` compares the fleet two ways: `CLAUDE_MAX_DRIFT` (**7**) —
oldest host against newest — and `CLAUDE_MAX_UPSTREAM_LAG` (**10**) — oldest host against the version
`claude update` would install, read from the CLI's own `claude-code-releases/latest` manifest, not npm.
The second is the one that matters: a fleet that stops updating *together* holds drift 0 and reads as
aligned at any age, which is what hid the 2026-08-24 and 2026-09-21 stalls until the upstream check
existed. A manifest that cannot be read is a failed check, never a passing one.

**A check is only as wide as its host list.** The watchdog's `CLAUDE_HOSTS` comes from
`scripts/host_contract.json`, not the inventory, on purpose — launchd hands the agent neither
`ansible` on `PATH` nor a Proxmox token. Preflight's `proxmox` group compares the two (since
2026-12-08, `contract matches inventory`): a host in one and not the other, or an octet that
disagrees, is a `FAIL` naming the host. The deploy's first play runs the same comparison and
refuses to deploy on any disagreement, so a newly tagged VM cannot be deployed to before the
watchdog watches it. An unreadable contract fails the
run's contract section and leaves the version check failing, never passing over no hosts.

### The weekly verify wrapper

The wrapper exists for the same three reasons `monthly-update.sh` does — launchd supplies no useful
`PATH`, no working directory and no ssh-agent — plus a fourth that is specific to a verifier: **a
run that reached no hosts must not report a healthy fleet.** Ansible counts "no hosts matched" as
success, so an expired Proxmox token would otherwise produce a clean `PLAY RECAP`, exit 0, and a
weekly all-clear about machines nothing looked at. `MIN_HOSTS=5` refuses that run and records why.

**It also runs at every login.** launchd runs a missed Monday 05:30 at the next wake, not after a
power-off — the gap that skipped the watchdog and the backup pull on 2026-10-11. A verify is
read-only and idempotent, so the agent simply has `RunAtLoad` and no missed-slot decision. Because
the network may not be up at login, an inventory under the floor is asked again for up to five
minutes before it is believed; otherwise `inventory resolved only 0 host(s)` would become the week's
recorded verdict. A dead Proxmox token still fails, five minutes later than it used to.

Every run writes one line to `~/.vm-verify-status` — `OK 2026-08-16 05:31 · 10 hosts, 0 failed`, or
`FAIL … verify exited 2; failed: vm-225, vm-229`, naming both the hosts that failed an assertion and
the hosts that were never reached, because an unreachable host is *unverified*, not passing. The
file is written on every path out of the script including the refusals: a failed run that wrote
nothing would be indistinguishable from a job that never fired.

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
still get presence only. What `settings.json` gets instead is value by value: `model` and
`effortLevel` equal the standard's, every hook timeout the standard declares is honoured, and every
`~/.claude` script any hook on the host names exists as a regular file, whether the command spells
the directory `~`, `$HOME` or the absolute path — the host's own hooks included, since the dangling
one on `.22` was not the standard's. A path built at run time is beyond it: it reads the command.

Each check is a defect that actually shipped. Six survived the 2026-07-31 migration only because
nothing looked.

A verify playbook that cannot fail is worthless, so `ansible/tests/negative-tests.sh` breaks one
thing at a time in a throwaway fixture and asserts `verify.yml` catches it, for the stated reason.
It runs `verify.yml` itself against the fixture rather than a copy of its assertions, so the tests
cannot drift from what they test.

```
ansible/tests/negative-tests.sh    # 16 passed, 0 failed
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
covers `.profile`, `.zprofile` and `.bashrc`: zsh is the login shell on these hosts and reads none
of the others when non-interactive. `.zshrc` was dropped from that list on 2026-08-14: zsh reads it
only when *interactive*, so `zsh -lc` never sourced the line and it was decoration — `~/.zprofile`
is what does the work. `provision-shell.yml` now owns `.zshrc` whole, and leaving both plays writing
to it made each revert the other on every run.
