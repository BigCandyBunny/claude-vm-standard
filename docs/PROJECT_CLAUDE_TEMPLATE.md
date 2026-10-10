# Tier 2 — the project `CLAUDE.md`

Tier 0 (`~/.claude/CLAUDE.md`) and Tier 1 (`~/.claude/house/*.md`) are deployed by this repo and are
identical on every machine. A repo's own `CLAUDE.md` is Tier 2: it **imports** the house modules it
needs and then says only what is true of *this* repo.

Files are concatenated with **no override resolution** — on conflict the outcome is undefined. So a
repo that must deviate says so loudly, and rarely.

Reference implementation: `trade-flow/CLAUDE.md` (imports the modules it needs, declares its single
deviation in §3).

## Template

```markdown
@~/.claude/house/python.md        uv-only, ruff/pyright/pytest, style, the silent-success bug class
@~/.claude/house/git.md           commit format, never mention AI, README sync
@~/.claude/house/verification.md  evidence before assertions
@~/.claude/house/sdd.md           sprint specs — only for repos with specs/
@~/.claude/house/data.md          /mnt/data + the lake contract — only for repos that touch it
@~/.claude/house/enforcement.md   the hooks — only for repos with .claude/guard.toml
@~/.claude/house/typescript.md    only for repos with a TS/Vue frontend
@~/.claude/house/ci.md            the gate contract — only for repos with a [ci] section
@~/.claude/house/agents.md        the roster, model tiers, background-work reporting
@~/.claude/house/fleet.md         inventory, preflight, plan-first — only for repos that touch hosts

# <repo name>

## 1. What this repo is
One paragraph: the domain, the entry points, what "done" looks like here.

## 2. Layout and commands
Where the code lives; the exact commands for env, tests, lint, run.

## 3. Deviations from the house rules
> overrides `house/python.md`: Python 3.12, pinned by `.python-version` — <one line of why>

Keep this section empty if there are none. Every entry names the module it overrides and why.
```

## Rules of thumb
- **Import, never paste.** A copied paragraph is a fork that drifts silently.
- **Import only what applies.** `data.md` in a repo that never touches the lake is noise.
- **Deviations are loud and few.** If a repo needs three, the house rule is probably wrong — change
  it in `claude-config` on the laptop instead.
- **Verify what actually loaded** with `/memory`. On a machine without `house/`, an `@` import
  resolves to nothing and reports nothing; that is exactly the failure this repo exists to prevent.
- Repo-specific agents go in `<repo>/.claude/agents/` and **shadow** the user-level one entirely
  (closest-to-cwd wins, no partial merge). Same for `<repo>/.claude/skills/`.
- **Repo-specific settings go in `<repo>/.claude/settings.json`** (or `settings.local.json`, kept out
  of git), never in the user-level `~/.claude/settings.json`. The deploy merges the standard into
  that user-level file on every run and prunes what the standard has retired; it touches nothing
  under any `<repo>/.claude/`. A `guard.toml` there is how a repo opts into the guards at all.
  The exception is `autoMode`: Claude Code reads it from user settings only, never from a project
  file, so a repo's auto-mode rules have to live in `~/.claude/settings.json` on the host that
  runs it — the deploy's merge leaves them alone.
- **Since 2026-10-10 Tier 0 no longer carries the agent roster or the fleet rules.** A repo that
  wants either imports `agents.md` / `fleet.md`; without the import the agents still run, the prose
  about them does not load.

Converting the remaining repos to this template is a separate task; it is not done by the deploy.
