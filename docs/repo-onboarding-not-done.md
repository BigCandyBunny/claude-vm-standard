# Why the repos were not onboarded on 2026-10-13, and what it takes

**Written**: 2026-10-13, after the rollout in `docs/plans/onboarding-enforcement-plan.md`.
**Status, later the same day**: the ten repos on bb are declared, and the trade-flow fixture and
`claude-vm-standard`'s own declaration are closed (see the plan's *Outcome*). What follows is the
statement as written; of its 24 repos, the 14 on the VMs remain.
**Question asked**: why were all VMs and their repositories not onboarded, when earlier work managed it?

## State after the rollout

All eleven machines carry the new `guard.py` (sha256 `b2c6d33a8e1f…`). It announces and refuses a
repo that has not declared itself. It does not declare anything for a repo. 24 repos are still
undeclared: 10 on bb, 14 on the VMs (listed in the plan's *Outcome*). Three are fully declared, all
on vm-222.

## The reason

**Scoping, not an obstacle.** The goal was "enforce a practical implementation of the standard for
all VMs". It was read as "make a missing declaration impossible to miss", and the work stopped
there. The plan said nothing needed onboarding in advance. Onboarding the 24 repos was never put to
Leif as a choice. That reading was narrower than the goal.

## The constraints that are real

None of them blocks the work.

- **Remote commits are refused.** `guard.py` refuses `ssh host "git commit"` from bb. A VM repo is
  changed from a local clone on bb and sent through a PR, or from a session on that VM. A routing
  detail.
- **Each repo needs real answers, not a template.** `[tdd]` needs the repo's actual source
  directories. `[ci]` needs a gate that passes. Nine of the 24 have no CI workflow.
- **Sprints and reviews are a judgement per repo.** Four VM repos are upstream code and should opt
  out. Several others have not been touched since the spring.
- **Caution about repos written by someone else.** A wrong `[tdd] source` or a failing gate locks
  the next session out of committing.

## On "earlier versions managed it"

There is no record available of a prior session onboarding repos fleet-wide, so no comparison can be
made. What the notes do show: the CI rollout of 2026-08-24, where four `ci/one-gate-command` branches
(CatalyzeAI, newsletter, jrc-marketing, knowledge-system) were merged from local checkouts on bb.
The same route was open on 2026-10-13 and was not taken.

## What it takes

Doable from bb. The ten repos there are local. A VM repo with a GitHub remote is cloned on bb and
onboarded by PR.

1. **Repos with commits since August** (about 14): all four sections, with real values. Where there
   is no gate, add one with `ci-standard`.
2. **Dormant repos** (`predictive-failure-agent`, `ais-os-cockpit`, `doc-read`, `ops-pred`,
   `knowledge-scout`): `[off] all = "dormant since <date>; declare before the next change"`.
3. **Upstream clones** (`crawl4ai`, `hermes-agent`, `hermes-agent-next`, all vm-225): an untracked
   `.claude/guard.toml` with `[off] all`. This is a write on vm-225, run by Leif.

## The decision still open

`[spec]` and `[review]` on for every active repo means each needs an active sprint and an adversary
run before its next push. The alternative is `[tdd]` and `[ci]` only, with spec and review opted out
with a reason. Not decided.

## Also open

- trade-flow's fixture on vm-222 (`test_writing_source_after_touching_tests_is_allowed`); its
  pre-push gate is red there until it has an active sprint.
- `claude-vm-standard` itself is `[ci]`-only.
- The watchdog audit (phase 7 of the plan) is not started.
