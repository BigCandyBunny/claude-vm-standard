# One Standard, Every Machine — How We Run AI-Assisted Engineering

*An overview of the `claude-vm-standard` approach, written for readers outside the team.
Host names, addresses, accounts, credentials, schedules and known enforcement gaps are
deliberately omitted.*

---

## 1. The problem

An AI coding assistant is only as trustworthy as the controls around it. Left to itself it
produces plausible code, reports success confidently, and behaves differently on every machine
depending on what happens to be installed there. Across a fleet of development and production
virtual machines, that turns into drift: different rules, different models, different safety
checks — and no one can say which machine is running which standard.

We treat this the way a process plant treats a control system: one master recipe, interlocks that
cannot be skipped, and instruments that are themselves tested.

## 2. The governing principle: a failure must be loud

Almost every mechanism described below exists because an earlier version failed **silently** and
looked like success. The costliest bug class is *absence of evidence read as evidence of
absence*:

- an empty inventory that "succeeds" while patching nothing;
- a hook reading a variable that does not exist, and so never firing — for weeks;
- a test suite that passed whenever anyone ran it, wired into nothing, so nobody did;
- a status check that is true by construction and therefore proves nothing.

So every check must be able to fail, and must be shown to fail. "No problems found" and "no
problems looked for" must never produce the same answer. This is the same failure as a stuck
sensor reading normal, and it is engineered against in the same way.

## 3. Architecture: GitHub is canonical, no machine is

```
any workstation ──push──▶ configuration repo (GitHub) ──pull──▶ read-only checkout
                                 ▲ canonical                       on the control node
                                                                          │
                                                                       Ansible
                                                                          ▼
                                                                  every VM's ~/.claude
```

- The standard lives in a version-controlled repository. Every change passes through a
  reviewable pull request.
- The control node deploys **from a read-only checkout**, never from any machine's live
  configuration. Being the deployer does not make it the source of truth — an edit made there
  would otherwise reach the whole fleet without review.
- Deployed copies are **mirrors**. A hook refuses edits to the standard's files on a mirror, so a
  host cannot quietly fork the configuration.
- **The deploy refuses a stale standard.** Preflight fails if the checkout is behind origin, is
  dirty, or if any machine allowed to author the standard holds unpushed work.
- **The deploy refuses a suspiciously small fleet.** Inventory comes from the hypervisor's API; a
  missing credential yields an empty fleet, which automation tools count as success. Below a
  minimum host count, the run stops.
- **Runs are idempotent and say so.** A second deploy reports zero changes and means it; file
  syncs compare checksums, not timestamps.

### Three tiers of instruction, one canonical copy of each rule

| Tier | Holds | Loaded |
| --- | --- | --- |
| 0 | how the engineer works — tone, evidence standards, escalation ladder | everywhere, always |
| 1 | **house rules** — Python, git, CI, verification, spec-driven development, fleet work | imported by name |
| 2 | what a specific repository is, plus its **explicit, loudly stated** deviations | that repository |

Tier 1 is why the deployment exists: a project that imports a house rule imports **nothing at
all** on a machine where that rule is absent — and nothing says so. Distributing the house rules
to every machine closes that silent gap. Rules are written once and imported, never pasted, so
they cannot drift between repositories.

## 4. What the standard deploys

- the Tier 0 instructions and the Tier 1 house rules (mirrored — removals propagate);
- the **enforcement hooks** (one engine, several modes — §5);
- the user-global **skills** (§6) and the core **specialist agents** (§7);
- curated settings, *merged* into each host's own so local preferences survive, with an explicit
  prune list for retired keys — never a heuristic "delete what we do not name";
- pinned model identifiers for every model alias, so two hosts a few releases apart cannot
  silently run different subagent models;
- a uniform shell and developer-tool environment, version-pinned.

What it deliberately does **not** deploy: per-machine security choices such as permission modes,
and personal preferences. Ownership decides: a prerequisite that the VM template owns is
*asserted* (a missing one fails the play — the host should be rebuilt); a tool with no other owner
is *installed and pinned* outright.

A separate **assert-only verify playbook** reads every value back — model, effort level, the hook
modes actually wired, the absence of overrides — and reports zero changes on a healthy fleet. It
runs weekly and after every deploy.

## 5. Hooks — the rules are interlocks, not suggestions

The house rules were prose for a week and held for none of it. An unenforced rule broken silently
is the same bug class the code is full of, pointed at the process that writes the code. So the
rules are implemented as Claude Code **hooks**: a pre-tool hook that exits non-zero *blocks the
action* and returns the reason to the agent.

| Mode | Fires on | Blocks unless |
| --- | --- | --- |
| **tdd** | a source edit (via the editor tools or a shell write) | a test run has been seen to **fail on an assertion** since the last test edit |
| **spec** | a commit that changes behaviour | a sprint is active, its learnings log was updated, and the commit carries a test |
| **spec (close)** | a commit marking a sprint done | no acceptance criterion is still open |
| **review** | a push carrying a declared risky path | an adversarial reviewer **finished** in this session |
| **ci** | a push | the repository's own gate command passes |
| **standard** | an edit into a mirrored configuration | the host is a declared authoring host |
| **interactive** | a shell command | it is not a prompt-driven flow the non-interactive shell would hang on |
| **context** | every prompt | — informs: what the repo has not declared, and the active sprint's open criteria |

Design points that make the hooks trustworthy rather than annoying:

- **Each repository declares its own shape** in a small config file: which directories are
  source, where specs live, which paths are risky, what the gate is. **Opting out is a line with
  a reason, never an absence** — "never onboarded" and "deliberately outside" must not look alike.
- **Unknown means refuse.** If git cannot say what a commit contains, or a gate times out, or a
  config value is malformed, the action is refused — unknown never reads as "nothing".
- **Hooks fire on the act, not the substring.** An early version blocked its own test harness for
  merely quoting the words "git commit". A guard that cries wolf gets muted, which leaves you
  where you started — so false positives are treated as defects.
- **Completion is read structurally.** Agent launches are asynchronous; the launch
  acknowledgement looks like a result. Measured across real transcripts, most "results" were
  launch acknowledgements — so the review hook checks for the agent's actual completion record,
  not for the presence of a reply.
- **The hooks are mutation-tested.** Faults are injected into the guard code and each must be
  caught by the guard's own test suite. Recorded rounds: 22 of 22 and 28 of 28 mutants killed. A
  first round once killed 9 of 9 while the product was broken, because the fixture encoded the
  assumption under test — so fixtures are built from captured reality.
- **Limitations are written down.** The documentation records what each hook cannot yet see, so
  nobody mistakes partial coverage for complete coverage.

## 6. Skills — repeatable workflows, packaged

Skills are packaged instructions that load into a session when a task calls for them. The fleet
standard ships a small, deliberate set; anything only one project needs stays in that project.

| Skill | Purpose |
| --- | --- |
| **sdd-start** + `/sprint` | adopt spec-driven development in a repo; create, log, tick, defer and close sprints |
| **code-challenge** | a parallel panel of adversarial reviewers that *run and probe* a change in an isolated worktree, returning ranked findings and GO / NO-GO |
| **adversary** | an independent review of the current branch before merge |
| **ci-standard** | audit, scaffold or repair a repository's CI against the one-gate contract |
| **storm-research** | multi-perspective research with a contradiction map and citation verification |

## 7. Agents — specialists with fresh context

Subagents run with a clean context and a narrow brief, so their judgement is not anchored on the
author's. The core roster:

- **builder** — implements one scoped change test-first, end to end, in parallel with others;
- **scout** — read-only reconnaissance: where code lives, how data flows;
- **adversary** / **vue-adversary** — read-only pre-ship review for the silent-success class,
  correctness and test adequacy;
- **challenge panel** — *does it actually run*, *failure modes*, *security*, *operational
  readiness*.

Effort is matched to the task: direct work for almost everything; a subagent or two for parallel
work or a fresh-eyes review; the challenge panel before shipping risky code; large fan-outs only by
explicit opt-in. Medium reasoning effort is the enforced default — depth is a deliberate
escalation, not a tax on routine work.

## 8. The four disciplines and why each matters

### Spec-driven development (SDD)

Each piece of work is a living, version-controlled spec: an **outcome**, **acceptance criteria**,
and a **decisions & learnings log**. One rule keeps specs honest: *a behaviour change is not done
until the log says why*. The log records the constraint that ruled out the obvious approach, the
measurement that contradicted an assumption, the dead end — what would cost the next reader an hour
to rediscover. Two oracles, both enforced by hooks: the log (why) and the checkboxes (what is
delivered). A sprint cannot close while it still claims undelivered work.

Infrastructure work that reaches hosts uses the same idea in plan form: a written plan per phase
with the exact targets, commands, rollback step and verification check, approved before execution,
with its outcome recorded afterwards.

### Test-driven development (TDD)

Red → green → refactor, and the red must be **behavioural**: the test fails on an assertion, not on
a missing name. The hook enforces the order — a source edit is refused until a test run has been
seen failing on an assertion — and the commit check requires that behaviour-changing code arrives
with its test. Test-after is not allowed. Bug fixes get regression tests.

The fleet automation itself is held to this: around two dozen suites, many of them **negative
tests** that deliberately break a fixture and assert the checks catch it. A preflight that cannot
fail is decoration.

### Adversarial analysis

The author has already decided the code is correct; that is exactly why the author cannot be the
last reviewer. Before risky code ships, fresh-context agents attack it: they name the input that
produces a wrong result, run the code rather than reason about it, and return GO or NO-GO. The
push hook makes the review compulsory for declared risky paths. Clear rules keep the cost bounded:
a GO with minor findings is a GO; after a NO-GO, a cheaper *delta* review confirms the blockers
are closed rather than starting over.

Lessons from reviews graduate into rules: a review catches an instance; when the instance
generalises, it becomes a house rule and never needs catching again.

### Continuous integration (CI)

**One gate, two callers.** Each repository names exactly one gate command. The CI workflow runs
it, and the pre-push hook runs it. This was introduced after a push went out having run some checks
locally but not others — the local habit and the CI job were two hand-maintained lists that had
drifted. With one list, drift is not something to stay vigilant about; it cannot happen.

For this repository the gate is lint at production profile, syntax checks on every playbook, and
over 300 checks from the suites that can build their own fixtures. Suites that genuinely need the
live fleet are excluded *by name*, with the reason, and run separately from the control node.

Further rules: never weaken a gate to get a green tick; a red default branch is an outage, fixed or
reverted the same day; a permanently red check is worse than none, because it trains people to
ignore red; a check that can be merged past is only advice.

## 9. After go-live: operations that watch themselves

- each VM updates its own AI tooling on a schedule, with no central dependency;
- the fleet is verified against the standard weekly;
- monthly patching: development hosts reboot automatically, production hosts are reported and
  never rebooted unattended; a broken host is recorded rather than allowed to abort the run;
- database backups are pulled daily and **proved by an actual restore**;
- a daily **estate watchdog** runs roughly forty checks and reports to a phone. A report that
  never arrives raises its own alarm.

Two lessons shape the watchdog:

1. **A scheduler's "last exit: success" survives forever.** A job that last ran months ago reports
   the same as one that ran this morning. Every scheduled job therefore writes a status file, and
   the watchdog judges its *age* before its contents.
2. **A record of a past run is not a live observation.** A weekly job's failure cannot change until
   it runs again, so the watchdog reports it once as a problem and thereafter as a labelled repeat,
   with when the owning job next runs and how to run it now. A finding you can neither act on nor
   date is noise, and noise is how a watchdog earns the right to be ignored.

And the operational rule no code can enforce: **a fix is not done until the job that found it has
run again.**

## 10. Why this is effective

- **Audit trail by construction.** Every change carries a spec, a test, a review and a CI record —
  who, what, why, and the evidence, like a batch record.
- **Interlocks, not intentions.** Each discipline is backed by a hook that blocks the action, and
  each hook is itself mutation-tested.
- **One canonical copy of everything.** One standard repository, one copy of each rule, one gate
  command. Drift is prevented structurally rather than policed.
- **Silent failure is hunted first.** Checks must be able to fail; unknown means refuse; absence
  is never read as success.
- **Cost-matched effort.** Heavy review and orchestration are deliberate escalations, not defaults.
- **Honest about limits.** Known gaps are documented next to the mechanism, so partial coverage is
  never mistaken for full coverage.

---

*What is intentionally not in this document:* host names and addresses, account and repository
names, credential locations, network topology, exact schedules, the hooks' escape hatch, and the
list of known enforcement gaps. Those live in the private repository.
