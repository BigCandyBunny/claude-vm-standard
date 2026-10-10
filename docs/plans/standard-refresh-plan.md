# Standard refresh: one settings standard, opus-5-5, slim Tier 0, Insights kernels

## Context

Three sources disagree on the standard, and nothing asserts the disagreement:

| Key | `settings.standard.json` (deployed) | `claude-config/settings.json` | bb live | .22 |
| --- | --- | --- | --- | --- |
| model | `claude-opus-5` | `fable` | `opus` (uncommitted) | `claude-opus-5-5` |
| effortLevel | medium | high (+ `modelSettings.claude-opus-5: high`) | high | medium |
| ci hook timeout | none | 960 on origin (d54fd6d); golden checkout is 1 behind | none | 960 |

The deploy merge (`deploy-claude-standard.yml:378-403`, Jinja `combine(recursive=True)`) cannot delete,
so `.22`'s dangling `SessionStart → herdr-agent-state.sh` and trade-flow `autoMode` block survive every
deploy, and `verify.yml` asserts neither model, effort, timeout nor that a hook's script exists.
Tier 0 `CLAUDE.md` is 186 lines and imports nothing; 58% is response-length and agent-roster prose.
The Insights report (13 sessions, all trade-flow on .22) names three generalisable failures.

Decisions taken: merge + prune + assert; moved Tier 0 sections are repo-imported only; Insights
kernels global, specifics to trade-flow; graphify block stripped from .22.

Outcome: every `claude_vms` host and bb on `claude-opus-5-5` / medium / ci timeout 960, verified by
assertion; Tier 0 near 100 lines; project deviations stay in `<repo>/.claude/` and Tier 2.

## Phase 0 — record and measure (no changes)

- Copy this plan to `docs/plans/standard-refresh-plan.md` (house rule for multi-host work).
- `ansible/scripts/preflight.sh` → show PASS/FAIL table. Stop on FAIL.
- `ansible-inventory --graph claude_vms` → the exact host/IP list goes into the plan file.
- `ansible-playbook verify.yml` → baseline. Settles the UNVERIFIED claim that .22 fails byte-identity
  on `CLAUDE.md` and `hooks/guard.py`.

### Phase 0 result — 2026-10-10

`claude_vms` (9, from `ansible-inventory --graph`): vm-222 .22, vm-224 .24, vm-225 .25, vm-229 .29,
vm-230 .30 (prod); vm-420 .20, vm-421 .21, vm-423 .23, vm-428 .28 (dvlp). Control node bb .15.

Preflight 17/18: FAIL `golden checkout current` (1 behind d54fd6d, expected; fixed by Phase 3 step a).
WARN `bb-laptop` 192.0.2.16 unreachable — unpushed work there not checked.
Verify baseline not run: held until preflight is green.

## Phase 1 — claude-config (branch, PRs, no host touched)

1. **Merge `fix/brief-acceptance-only`** (678e74f, `hooks/guard.py` +11 −11, no PR exists): open PR, `make check`, merge.
2. **`settings.json`**: `model` → `claude-opus-5-5`; `effortLevel` → `medium`; delete the
   `modelSettings.claude-opus-5` block (keyed on a model no longer used). ci timeout 960 already on origin.
3. **Tier 0 `CLAUDE.md` slim** (target ≈100 lines):
   - `### The roster` + model-tier rationale + shadowing + history (L154-186) → new `house/agents.md`.
     Tier 0 keeps the four-level escalation list and one line pointing at the module.
   - Fleet targeting, preflight, multi-host plan rule (L41-49) → new `house/fleet.md`.
   - Layering stays in Tier 0; the import example list gains `verification.md`, `typescript.md`,
     `agents.md`, `fleet.md`.
   - Dated anecdotes (L94-95, L112-113, L132-135) cut to one line each.
   - Fix the two false statements: main loop pinned to `claude-opus-5-5` (L167); roster table says
     `adversary`/`vue-adversary` = `fable`, frontmatter says `opus` — table follows frontmatter.
4. **Insights kernels** (generalised, trade-flow examples stripped):
   - `house/verification.md` §4 "Environment facts are measured, not assumed": which host, disk
     layout via `lsblk`/`findmnt` not `df` on a symlink, data presence checked before claimed,
     precise units when reporting counts.
   - `house/verification.md` §5 "Self-check before the adversary": silent success, save/load
     ordering, does each new test fail with the fix reverted, comments still true.
   - `house/agents.md`: background work is reported from the task's actual state — what runs, how to
     see it, last verified result, stale tasks flagged.
5. `githooks/precommit.py` allowlist already admits `house/<name>.md`; no change.

## Phase 2 — claude-vm-standard (branch `feat/standard-refresh`, TDD)

Red first, each new assert gets a negative case in `ansible/tests/negative-tests.sh` (pattern: cases 4-8):

1. **`ansible/files/merge_settings.py`** (new, stdlib-only, pure `merge(host, standard, prune) -> dict`)
   with sibling `ansible/tests/test_merge_settings.py`, added to `make check`. Replaces the inline
   Jinja; this is the first test the merge has ever had. Cases: host-only keys survive, event lists
   replaced, pruned keys removed, prune of an absent key is a no-op, idempotent second run.
   Called from the play with `delegate_to: localhost`, host JSON on stdin.
2. **Prune list** (play var `settings_prune`): top-level `autoMode`; any `hooks.SessionStart` entry
   whose command names `herdr-agent-state.sh`. Explicit list, not a heuristic.
3. **`settings.standard.json`**: `model` → `claude-opus-5-5`; ci hook `"timeout": 960`; `effortLevel` stays medium.
4. **`verify.yml`** new asserts: `model == claude-opus-5-5`; `effortLevel == medium`; ci hook timeout
   ≥ 960; every hook command's `~/.claude/...` script path exists (catches the herdr class, not just
   that instance). Update the stale lists: `house_modules` += ci, agents, fleet; `golden_skills` +=
   ci-standard; `golden_agents` += the four `jr-*`. Fix "All 7 tools" → 8.
5. **Agreement test** in `negative-tests.sh` (check-fleet, needs the golden checkout): keys present in
   both `settings.standard.json` and `claude-config/settings.json` must be equal. This is what stops
   the three-values problem recurring.
6. **This repo's `CLAUDE.md`**: import `house/fleet.md` and `house/agents.md`. Fix the three
   contradictions on `effortLevel` (deploy.yml:34-36, estate-watchdog.sh:133-135, README:786) and
   README:62 ("hooks replaced wholesale" → per-event list). README synced before commit.
7. `make check`, then `make check-all` from bb. `adversary` review before push (the merge rewrite is the risky part).

## Phase 3 — rollout

| Step | Hosts | Command | Rollback | Check |
| --- | --- | --- | --- | --- |
| a | bb | `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only`; in `~/.claude`: discard the uncommitted `model` edit, `pull --ff-only` | `git reset --hard 2b49cb5` | `jq .model ~/.claude/settings.json` = `claude-opus-5-5` |
| b | bb | `preflight.sh` | — | ALL PASS |
| c | canary `vm-420` | `deploy-claude-standard.yml --check --diff --limit vm-420`, then for real | `settings.json` backup written by `backup: true`; redeploy from previous golden sha | `verify.yml --limit vm-420`, second deploy `changed=0` |
| d | `vm-222` (.22) | same, `--limit vm-222` | same | verify green; `autoMode` and herdr hook gone; graphify block gone from `CLAUDE.md` |
| e | all `claude_vms` | `deploy-claude-standard.yml` | same | `verify.yml` green fleet-wide, `changed=0` on rerun |
| f | bb | `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` | — | fresh `~/.vm-verify-status` |

Before step d: move `.22`'s `autoMode` block into `trade-flow/.claude/settings.local.json` so pruning
loses nothing.

## Phase 4 — trade-flow (separate repo, .22)

Its `CLAUDE.md` gains the project-specific Insights items: IBKR timetable check before gateway or
reconciler commands; host facts (.22 server, sdb spinning ZFS); run `make check` early. Import
`house/agents.md`. Not part of the fleet deploy.

## Local-setup contract (unchanged, restated in `docs/PROJECT_CLAUDE_TEMPLATE.md`)

Tier 2 `CLAUDE.md` with a loud override line · `<repo>/.claude/agents/` shadowing · `<repo>/.claude/guard.toml`
opt-in · `<repo>/.claude/settings.json` and `settings.local.json`. The deploy touches none of these
and never `settings.local.json`; host-only top-level keys not on the prune list still survive the merge.

## Assumptions not verified by a command

- WRONG, checked 2026-10-10 against code.claude.com/docs/en/auto-mode-config: `autoMode` is read from
  user settings, managed settings and `--settings` only, never from a project file. `.22`'s block
  stays in its user settings; `autoMode` is off the prune list and nothing moves into trade-flow.
- UNVERIFIED: `vm-222` carries the `claude_vms` tag (Phase 0 inventory settles it).
- UNVERIFIED: `claude-opus-5-5` is accepted by the Claude Code version on every VM
  (`claude-version-tests.sh` in check-fleet; canary step c is the live proof).
- `.22`'s `~/.claude` is a half-made git checkout (unborn HEAD). The deploy ignores git state, and the
  repo-level files it lacks (`Makefile`, `tests/`, `githooks/`) are not deployed anywhere by design.
  Left alone unless you want `.22` as an authoring host — then it joins `golden_author_hosts` in all
  three places `authoring-host-tests.sh` checks.
- bb is not in the deploy host pattern; its standard arrives by `git pull` (step a) and `verify.yml`'s
  claude play cannot run on it. bb's `permissions.defaultMode: auto`, `tui` and `env` stay bb-only.

## Verification

`make check` and `make check-all` green; `verify.yml` green on the full fleet with the four new
asserts; second deploy `changed=0`; on `.22` `jq '.model,.effortLevel,.autoMode,.hooks.SessionStart'`
returns `claude-opus-5-5`, `medium`, `null`, `null`; `wc -l ~/.claude/CLAUDE.md` ≈ 100; `/memory` in
this repo shows `house/fleet.md` and `house/agents.md` loaded.

## Outcome — 2026-10-10

Merged: claude-config #8 (guard brief fix) and #9 (settings, Tier 0, house modules) → `d4cd2ca`;
claude-vm-standard #45 → `bea2c5d`. Preflight 19/19 before the first host was touched.

| Step | Hosts | Result |
| --- | --- | --- |
| a | bb | golden checkout and `~/.claude` at `d4cd2ca`; `model` `claude-opus-5-5`, `effortLevel` `medium` |
| c | vm-420 (.20) | deploy `changed=4 failed=0`; verify claude play `ok=31 failed=0`; redeploy `changed=0` |
| d | vm-222 (.22) | deploy `changed=4 failed=0`; verify claude play `ok=31 failed=0`; redeploy `changed=0` |
| e | all nine | deploy `failed=0` (seven hosts `changed=4`); redeploy `changed=0` on all nine |

On vm-222 the only semantic change to `settings.json` was the removal of
`hooks.SessionStart` → `bash '/home/leif/.claude/hooks/herdr-agent-state.sh' session`. `autoMode`,
`extraKnownMarketplaces` and every other host key survived. The graphify block is gone from its
`CLAUDE.md` (146 lines, byte-identical to golden).

Verify baseline before the deploy: 9/9 failed on `house/agents.md, house/fleet.md` missing. It fails
fast there, so it never reached the byte-identity check and the claim that vm-222 drifted on
`CLAUDE.md` and `hooks/guard.py` stays UNVERIFIED by verify itself — the deploy reported both as
changed on vm-222, which is consistent with it.

### Closed the same evening

After step e the full `verify.yml` was 8/9: vm-222 failed the shell play, because its `~/.zshrc`
carried one line the standard did not, `export XDG_RUNTIME_DIR=/run/user/$(id -u)`, mtime
2026-10-07. Not caused by this rollout and not touched by it. The line was adopted into
`files/zshrc.standard` (#47), which made the file byte-identical to vm-222's.

| Step | Hosts | Result |
| --- | --- | --- |
| shell canary | vm-420 (.20) | `provision-shell.yml` `failed=0`; verify shell play `failed=0`; `XDG_RUNTIME_DIR=/run/user/1000`, directory exists |
| shell fleet | all nine | `provision-shell.yml` `failed=0` |
| verify | all nine | full `verify.yml` exit 0, `failed=0` on all nine |
| f | bb | `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` → `~/.vm-verify-status`: `OK 2026-10-10 21:44 · 9 hosts, 0 failed` |

The hosts were provisioned from the #47 branch. Until #47 is on `main`, a verify run from a `main`
checkout fails all nine on `.zshrc`.

### Not closed

- Tier 0 is 146 lines against a target of about 100.
- `make check-all` not run on bb: `claude-version-tests.sh` and `insights-negative-tests.sh` outstanding.
- Phase 3's plan text above still says `autoMode` is pruned and moved into trade-flow. It was not; see
  "Assumptions".
- **Phase 4 not done, deliberately.** Nothing was pushed to trade-flow:
  - the IBKR timetable rule is already an active sprint there, `specs/037-ibkr-schedule-guard`
    (log entries dated 2026-10-10), as a guard rather than prose;
  - "sdb is spinning ZFS" cannot be measured from the guest. On vm-222 (`vbtpro.home`, `kvm`)
    `lsblk -d -o NAME,ROTA` reports `sdb` as a 500G QEMU disk with `ROTA=0`, and there is no `zpool`.
    Whatever is spinning is under the hypervisor, so the sentence as Insights worded it would teach
    the wrong check;
  - trade-flow's own CLAUDE.md requires a spec before a change and has Leif open its PRs.
  What remains for that repo is one line: `@~/.claude/house/agents.md`.
