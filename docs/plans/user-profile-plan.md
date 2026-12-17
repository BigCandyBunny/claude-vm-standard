# Plan — a user profile in the standard

Status: phases 1–2 done; phase 3 in review. 2026-12-17.

This repo is public, so this plan names files and mechanisms only. The profile's **content** lives
in `claude-config`, which is private (`gh repo view BigCandyBunny/claude-config` → `PRIVATE`), and
it never appears here.

## Why

On 2026-12-16 a pilot on vm-428 re-scored the same 69 items (techniques extracted from YouTube
videos) against two reader profiles:

| Profile | What it held | Result |
| --- | --- | --- |
| v1 | skills and goals, ~120 words | generic: the model alone had given 20 items a novelty of 4 |
| v2 | v1 + dated career anchors + **the systems already built** | 2 at novelty 4; 26 flagged as overlapping something already built |

The anchors did the work because they were concrete: they gave the model something to measure
novelty against. The standard had no such profile. Tier 0 carried one paragraph, and the rest was
scattered across Claude-written `type: user` memories on five hosts, some of them stale.

## Design

Two files in `claude-config`, under a new `~/.claude/me/`:

1. **`me/profile.md`** (~450 words), `@`-imported by Tier 0 and so loaded in every session. It
   opens with a reader paragraph that a pipeline can paste into a prompt as-is.
2. **`me/background.md`**, the long form, **not** imported. Tier 0 points to it with a plain path
   and says when to read it.

Tier 0 grows by five lines: the import and the pointer replace its own expertise paragraph.
Detail specific to a project (trading, for one) stays in that repo's own `CLAUDE.md`.

## Phases

| # | Where | What | Verify | Rollback |
| --- | --- | --- | --- | --- |
| 1 | bb, a non-git working folder | Draft both files; Leif reviews | Leif's OK | delete the drafts |
| 2 | `claude-config` | Add `me/` (allowlist, `.gitignore`), Tier 0 imports `profile.md` — **merged, #46** | a fresh `claude -p` answers from `profile.md` alone | revert |
| 3 | this repo | The deploy mirrors `me/` like `house/`; verify asserts both files and resolves **every** `@~/.claude/` import, not only `house/` | `make check`; `negative-tests.sh`; `deploy --check --diff` | revert |
| 4 | fleet (all `claude_vms`) | Preflight, deploy, `verify.yml` | verify green on every host | previous deploy |
| 5 | `claude-config` `agents/` | Agents that restate a goal inline point to `me/profile.md` instead | grep finds no inline goal | revert |

Phase 3 found a gap: verify resolved only `@~/.claude/house/*` imports, so the new
`@~/.claude/me/profile.md` would have dangled on every VM without a word. The negative tests now
cover a dangling import outside `house/` and a missing `me/background.md`.

Not touched: other agents' personas, and Claude-written memories (machine-written state, per
CLAUDE.md §3).

## Assumptions not verified by a command

- ~450 words always loaded is cheap enough on every host. That is a judgement, not a measurement.
