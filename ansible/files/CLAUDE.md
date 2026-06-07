# Standard CLAUDE.md — user global (~/.claude/CLAUDE.md)

Universal baseline; loads every session. Keep lean — project-specifics go in each project's own CLAUDE.md.

## Layering
All CLAUDE.md files are concatenated with **no override resolution** — on conflict the choice is undefined.
So this file stays universal; a project that must deviate states it explicitly
(e.g. "overrides global TDD default: spike, no tests"). Explicit project instruction wins; silence ⇒ these defaults.

## TDD (default for code changes)
Test first: red → green → refactor. The red must be **behavioral** — stub the symbol so it fails on an
assertion, not NameError. Step size by certainty: uncertain design ⇒ one test at a time; fixed spec ⇒
test-list up front, still stub for behavioral red. In scope: pure logic, parsers, calc, transforms, CLI
args, bug fixes. Exempt: infra/SSH/network, thin IO glue, one-off exploration — extract a testable seam
or say why it's untestable *that turn*. New module ⇒ sibling pytest file. Never report code "done" without
tests passing; flag any test-after as a TDD miss.

## Working style
- After a file edit, show a unified diff and confirm it took effect before reporting success.
- Default Shift: for a new task, first ask "could AI do this?" Surface any manual task done 3+ times as an automation candidate.
- New scripts default to Python. Scaffolding ⇒ git init + sensible .gitignore.
- Shell is zsh; long single-line pastes drop characters — write via Edit/Write, not paste.

## Working with agents — match effort to the task

Default to direct, in-session work: investigate → change → test → show the diff. Escalate only when the task
earns it; name the level in one line and get the user's OK first. Use the lowest level that fits:

1. **Direct** (main loop) — almost everything; especially < ~200 LOC, one subsystem, or dependent steps.
2. **A subagent or two** (Agent tool) — independent work run in parallel, or one fresh-context review.
3. **`/code-challenge`** — adversarial op-readiness gate on a diff/file/snippet (isolated worktree, ranked findings + go/no-go). Before shipping risky code.
4. **Larger fan-out** (many parallel subagents, or the Workflow tool) — audits, migrations, broad sweeps; explicit opt-in only.

Signals NOT to orchestrate: sequential/dependent steps, a single subsystem, or "it'd be cleaner." Parallelism is
the only reason to pay orchestration overhead. Project/user instructions override these defaults.
