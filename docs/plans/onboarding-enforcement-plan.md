# Rollout plan — a repo that is not onboarded is refused, not ignored

Ships the `guard.py` change in `claude-config` PR #12 (`feat/onboarding-is-not-optional`, `08ebfb2`)
to every host. Source: `~/Downloads/sdd_tdd_enforcement_miss.md` (modern-statarb, vm-222, 2026-10-12).
**Run on 2026-10-13, phases 0 and 2 to 6; the result is under *Outcome* at the end.**

## What was found, 2026-10-13

Preflight from bb: 20 checks, ALL PASS. Then a read-only audit of `~/projects`, `/mnt/projects` and
`~/research` (depth 2) on the nine VMs and bb.

**The host layer is uniform.** All ten carry `hooks/guard.py` sha256 `0f3858ce2492…`, the six modes
(`ci context interactive review spec tdd`) wired in `settings.json`, and nine house files. vm-222 was
never missing the standard. The deploy did its job.

**The repo layer is where it fails.** 34 repos:

| State | Repos | What the hooks do there today |
| --- | --- | --- |
| all four sections | 3 (`jev-case`, `modern-statarb`, `trade-flow`, all vm-222) | everything |
| some sections | 15 | the missing sections' hooks are silent |
| code, no `guard.toml` | 8 | nothing, silently |
| no code marker, no `guard.toml` | 8 | nothing, correctly |

The 15 and the 8:

| Host | Repo | Declares | Last commit |
| --- | --- | --- | --- |
| bb | AIS-OS | ci | 2026-10-13 |
| bb | aios | ci, spec | 2026-09-25 |
| bb | claude-vm-standard | ci | 2026-10-12 |
| bb | homepage-app | ci | 2026-08-25 |
| bb | jrc_marketing | ci | 2026-08-24 |
| bb | knowledge-system | ci | 2026-08-24 |
| bb | newsletter | ci | 2026-08-24 |
| bb | operations-predictive-mntnce | ci | 2026-08-24 |
| bb | outreach | ci, tdd | 2026-08-25 |
| bb | proxmox-estate | ci | 2026-09-17 |
| vm-420 | jrc-web | ci | 2026-09-18 |
| vm-428 | agent-value | spec | 2026-08-31 |
| vm-428 | agentic_guardrails | ci | 2026-08-13 |
| vm-428 | aios | ci, spec | 2026-09-25 |
| vm-428 | homepage-app | ci | 2026-08-31 |
| vm-225 | crawl4ai | — | 2025-05-12 |
| vm-225 | doc-read | — | 2026-01-04 |
| vm-225 | generic-docs-crawler | — | 2025-05-02 |
| vm-420 | ais-os-cockpit | — | 2026-05-29 |
| vm-421 | predictive-failure-agent | — | 2026-05-25 |
| vm-423 | log-opt | — | 2026-09-06 |
| vm-428 | knowledge-scout/knowledge-scout | — | 2026-03-23 |
| vm-428 | ops-pred | — | 2026-06-01 |

On vm-222 nothing was added to `~/.claude` on 2026-10-12: the enforcement created there is the three
repos' own `guard.toml` and `specs/`. It is correct and it is local to those repos.

## The change (`claude-config`, one file of logic)

`hooks/guard.py`, 93 new checks in `tests/guard-onboarding-tests.sh` (41 of 41 mutants of the new
code killed), `make check` rc=0. Two adversary rounds: NO-GO, then GO.

1. **Absence is refused.** A repo that tracks `pyproject.toml`, `package.json` or `src/` and has no
   `guard.toml`, or a `guard.toml` missing any of `[tdd] [spec] [review] [ci]`, is announced on every
   prompt and its behaviour-changing commits are refused. The way out is written down:
   `[off] spec = "<reason>"`, or `[off] all = "<reason>"`.
2. **TDD at the commit.** Guarded `.py` whose content a commit adds or modifies, with no test in the
   same commit, is refused, however the file was edited. Deletions, pure renames, mode changes,
   message-only amends and merge conclusions are not asked. `[tdd] exempt = [...]` names a file with
   no testable seam.
3. **Sprint before the first source edit**, in a repo with `[spec]`.

Not built, from the note's seven: the Tier 0 prose line (5), because the `context` hook now says it
mechanically; the single onboarding command (2, first half) and the weekly audit (6, 7), which are
phase 6 below.

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Land the code | none | merge PR #12 once CI is green; `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only` | `make check` rc=0 on `master` | revert the merge |
| 1 | trade-flow's guard suite | vm-222 (192.0.2.22) | in a session on vm-222: give `test_writing_source_after_touching_tests_is_allowed` an active sprint in its fixture | `make check` there, against the new `guard.py` | — |
| 2 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS table | — |
| 3 | Canary, dry | vm-420 (192.0.2.20) | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | diff is `hooks/guard.py`, `house/enforcement.md`, two `SKILL.md` | nothing written |
| 4 | Canary, real | vm-420 | same, without `--check` | `verify.yml --limit vm-420` green; the probe below | see *Rollback* |
| 5 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | `verify.yml` green on 9; second deploy `changed=0` | see *Rollback* |
| 6 | bb and bb-laptop | 192.0.2.15, bb-laptop | `git -C ~/.claude pull --ff-only` on each | the probe below, in `~/projects/proxmox-estate` | `git -C ~/.claude reset --hard @{1}` |
| 7 | The backstop (next PR) | — | `guard.py audit` mode, called by the estate watchdog per host | a planted bare repo appears in the report | — |

**The probe, phases 4 and 6.** Proves the refusal fires on the host, not that the file arrived:

```bash
ssh leif@192.0.2.20 'cd ~/projects/jrc-web && echo "{\"cwd\":\"$PWD\"}" | python3 ~/.claude/hooks/guard.py context'
```

Expected: `Half onboarded: .claude/guard.toml does not declare [tdd], [spec], [review] in a form its
hook can use.`

## What happens after phase 5

The 23 repos above are refused at their next behaviour-changing commit and say so at the next
prompt. Nothing has to be onboarded in advance: each repo is declared when it is next worked in, by
the session that is working in it. Docs-only commits and pushes are unaffected.

`crawl4ai` on vm-225 is an upstream clone and will be announced on every prompt in a session there
until it gets an untracked `.claude/guard.toml` with `[off] all = "<reason>"`. Whether the other
seven are ours to onboard or to opt out is a decision per repo.

The `context` hook costs one more `git` call per prompt: median 35.0 ms before, 47.9 ms after
(30 runs each, on bb, four directories).

## Rollback

`hooks/` is mirrored by checksum, so reverting the merge, pulling the golden checkout and redeploying
restores the old `guard.py` on every VM. A `guard.toml` that gained an `[off]` table in the meantime
is harmless to the old guard, which does not read it.

## Not verified

- **Phase 1 is a real dependency.** Run against the new `guard.py`, trade-flow's
  `tests/test_claude_guards.py` is 198 passed, 1 failed (199 passed against the current one; measured
  on bb with a copy of the file). trade-flow's `make check` runs that suite against the installed
  hook, so after phase 5 its pre-push gate is red until the fixture is fixed. Whether CI is also
  affected: no, by the suite's own header it skips on a runner. Not run there.
- **A commit with a pathspec is judged on the index, not on the named paths**
  (`git commit -m x src/a.py` exits 0 on unstaged source). Found by the second review, inherited from
  the `spec` rule, listed first under known gaps in `house/enforcement.md`. Not fixed.
- The audit looked two levels deep under three roots. A repo elsewhere on a host is not in the 34.
- The three markers decide who is asked. Of the 8 silent repos, `bot` (vm-224, 4 code files) and
  `justresults-gtm` (bb, 2) hold code and none of the markers, and stay silent.
- `[tdd]` guards `.py` only (unchanged). A TypeScript or Vue change is not held to a test by either
  hook.
- `git commit --dry-run` is judged as a commit, and `ls -la && git commit` as `commit -a`.
- `ci`, `review` and `spec`'s log rule read `guard.toml` from the session cwd. Measured for `ci`: a
  failing gate refuses `git push` from the repo root (exit 2) and passes it from `src/deep` (exit 0).
  Pre-existing and not fixed by this change; the new checks resolve the root.
- Rollback by redeploy has not been exercised for `hooks/`.
- bb-laptop was not audited (not in `claude_vms`).

## Outcome (2026-10-13)

| # | Phase | Result |
| --- | --- | --- |
| 0 | Land the code | PR #12 merged as `4a3d57c`, CI green on `master`; golden checkout pulled |
| 1 | trade-flow's guard suite | closed: trade-flow `3728c92` (#200). On vm-222 against the installed guard, `tests/test_claude_guards.py` is 199 passed; `verify.yml --limit vm-222` is `ok=63 failed=0` |
| 2 | Preflight | 20 checks, ALL PASS, before the canary and again before the fleet |
| 3 | Canary, dry | `changed=3`: `guard.py`, `enforcement.md`, `ci-standard/SKILL.md`, `sdd-start/SKILL.md` |
| 4 | Canary, real | vm-420 `changed=3 failed=0`; `verify.yml` `ok=63 changed=0 failed=0`; second deploy `changed=0` |
| 5 | Fleet | the other 8 `changed=3 failed=0`; `verify.yml` `failed=0 changed=0` on 9; second deploy `changed=0` on 9 |
| 6 | bb and bb-laptop | `git -C ~/.claude pull --ff-only` on each, both at `4a3d57c` |
| 7 | The backstop | not started |

All eleven machines carry `hooks/guard.py` sha256 `b2c6d33a8e1f…` (read on each host after the deploy).

**The suite ran on Linux.** `tests/guard-onboarding-tests.sh` against the installed guard on vm-420
(Python 3.12.3): 93 of 93. Before this it had only run on bb.

**What each VM repo is now told**, from `guard.py context` run on the host in each repo under
`~/projects` (two levels):

| Host | Half onboarded | Not onboarded |
| --- | --- | --- |
| vm-420 | jrc-web | ais-os-cockpit |
| vm-421 | | predictive-failure-agent |
| vm-423 | | log-opt |
| vm-225 | | crawl4ai, doc-read, hermes/hermes-agent, hermes/hermes-agent-next |
| vm-428 | agent-value, agentic_guardrails, aios, homepage-app | ops-pred, knowledge-scout |

14 on the VMs, where the audit predicted 13. Two differences, both from the audit and not the guard:

- `generic-docs-crawler` (vm-225) is quiet. The audit counted its marker by `exists()`; the guard asks
  git, and git does not track it.
- `hermes/hermes-agent` and `hermes/hermes-agent-next` (vm-225) are repos nested inside the `hermes`
  repo. The audit did not descend into a directory that was itself a repo. They are upstream code:
  `[off] all = "<reason>"` in an untracked `.claude/guard.toml` is what quiets them, as for `crawl4ai`.

On vm-222 the three declared repos are unchanged: `modern-statarb` and `trade-flow` report their
active sprint, `jev-case` reports none active.

bb's ten half-onboarded repos were not re-probed one by one; `proxmox-estate` reports
`Half onboarded: … [tdd], [spec], [review]`. This repo is one of the ten.

### After the rollout, same day

**bb's ten repos are declared**, each by a PR that passed its own gate locally and in CI:
AIS-OS #2, aios #16, claude-vm-standard #64, homepage-app #8, jrc-marketing #3, knowledge-system #2,
newsletter #2, ops-pred #3, outreach #2, proxmox-estate #4. `[spec]` is on in six (aios,
homepage-app, knowledge-system, newsletter, ops-pred, outreach) and opted out with a reason in four.
outreach's checkout on bb stays half onboarded until `feat/ostfold-kommuner` takes `main`.

**aios did not need vm-428.** Its gate needs redis on `localhost:6379`. `redis-server` is installed
on bb (Homebrew) and was not running. With a throwaway instance started for the push, `make check`
on bb is 630 passed, 5 skipped.

**The adversary changed** (`claude-config` #13, on all eleven machines): a NO-GO needs a blocker or
a major, a second round is a delta, and the full suite is the gate's. trade-flow ships its own
`.claude/agents/adversary.md`, which shadows it; that file is unchanged.

**The 14 on the VMs**, later still. Twelve are declared or opted out; a re-probe of every repo on
the nine VMs reports two undeclared, both held back by uncommitted work in the checkout.

| How | Repos |
| --- | --- |
| Already declared on GitHub, checkout fast-forwarded | jrc-web (vm-420), aios and homepage-app (vm-428) |
| Declared by PR from a clone on bb, checkout fast-forwarded | log-opt #1 (vm-423), agent-value #1 (vm-428) |
| Opted out as dormant by PR, `[off] all` with the last commit date | ais-os-cockpit #1, predictive-failure-agent #1, doc-read #1 |
| Opted out by an untracked local file | crawl4ai, hermes/hermes-agent, hermes/hermes-agent-next (vm-225); knowledge-scout (vm-428) |
| Declared on GitHub, checkout **not** updated | agentic_guardrails #4 (on `feat/ci-gate`, 1 commit ahead, 1 file modified); ops-pred (a modified `README.md` blocks the fast-forward). Both vm-428 |

- **log-opt got a gate, not an opt-out.** Fresh clone on bb: ruff format and check clean, pyright 0
  errors, 49 tests passed. `make check`, `ci.yml`, sprint `001-one-gate-command`, and `Gate`
  required on `main` with `enforce_admins`.
- **agent-value has `[off] ci`.** `make gate` exists but needs Postgres through docker compose and
  no workflow runs it; bb has no docker, so it was not run. To be wired from vm-428.
- **knowledge-scout's origin is gone.** `git ls-remote` from vm-428 answers "Repository not found",
  and the checkout holds 7 modified and 43 untracked files that exist nowhere else.

Open: the two checkouts above, outreach's on bb (`feat/ostfold-kommuner`), and phase 7.
