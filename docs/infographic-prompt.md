# Infographic prompt — the Claude Code VM standard

Paste everything below the line into NotebookLM (Studio → Infographic, or as a source plus this as
the instruction). Figures are from `README.md`, `CLAUDE.md` and `ansible-inventory --graph`,
2026-10-28.

---

Create a single, portrait-format infographic titled **"One Standard, Every Machine: How Claude Code
Runs Identically Across a Proxmox Fleet."** Subtitle: *GitHub defines it. Ansible delivers it.
Hooks enforce it. A watchdog proves it — every morning.*

Audience: technical leaders and engineers. Tone: precise, confident, engineering-grade. No
marketing fluff, no emojis. Use a clean flat style, a dark-navy/teal/amber palette, and amber
**only** for the "fail loudly" elements. Every number below is real — show it prominently.

## Panel 1 — The flow (hero diagram, left to right)

Draw a pipeline with five stations and arrows:

1. **Any author machine** (`~/.claude`) → *git push*
2. **GitHub `claude-config`** — badge: **"CANONICAL — no machine is"**
3. **MacMini control node "bb"** — read-only checkout → *git pull*
4. **Ansible** (preflight → sync)
5. **9 Ubuntu VMs on Proxmox** — split into **5 prod** (vm-222, 224, 225, 229, 230) and
   **4 dev** (vm-420, 421, 423, 428)

Feedback arrow from the control node back to the author machines, labelled: *"Preflight: does any
machine hold work GitHub hasn't got?"*

Caption: *The deploy never reads a live `~/.claude`. Origin is the standard by construction, not by
convention.*

## Panel 2 — The three tiers (stacked layers)

| Tier | File | Meaning |
| --- | --- | --- |
| 0 | `~/.claude/CLAUDE.md` | Who I am and how I work — loads everywhere |
| 1 | `~/.claude/house/*.md` | How we build — Python, git, CI, verification, fleet, enforcement |
| 2 | `<repo>/CLAUDE.md` | What this repo is, plus loud, explicit deviations |

Callout: *Tier 1 is why the repo exists — a project that imports `house/python.md` on a machine
without it imports nothing, and says so nowhere.*

## Panel 3 — What lands on every VM (icon grid)

- **CLAUDE.md + house rules** — mirrored, removals propagate
- **guard.py** — the enforcement hooks
- **Skills** — adversary, code-challenge, ci-standard, sdd-start, storm-research
- **Agents** — adversary, builder, scout, vue-adversary
- **settings.json** — merged, not overwritten; local keys survive
- **Pinned models** — main loop Opus 5.5 at **medium effort**; aliases pinned:
  Opus 5.5 · Sonnet 5.5 · Haiku 5.5 · Fable 5.1
- **Shell & dev tools** — starship, micro, zsh, yazi, lazygit, LazyVim, version-pinned

Small "deliberately NOT deployed" box: **permissions** (each machine's own security choice) and
**secrets**.

## Panel 4 — Guardrails: hooks, not suggestions (shield graphic)

Claude Code itself is held to the rules by `PreToolUse` hooks that **block** the action:

- **TDD** — no source edit until a test has failed on an assertion
- **Spec** — no behaviour-changing commit without its sprint log
- **Review** — no risky push until an adversarial reviewer *finished*
- **CI** — no push unless `make check` passes (same gate GitHub Actions runs: one list, two callers)
- **Standard** — a VM's `~/.claude` is a mirror; edits there are refused

Headline number: **`make check` = ansible-lint + syntax-check + 305 checks**, plus fleet-only
suites run from the control node.

## Panel 5 — The automated week (clock / timeline)

- **Every 6 h** — each VM updates Claude Code itself (no central dependency)
- **06:12 daily** — database backup pulled to bb, proved by restoring
- **06:40 daily** — **estate watchdog**: ~40 checks across 4 hosts, GitHub and the website
- **07:00 UTC** — Hermes (vm-225) delivers the digest to the phone; silence after 6 h is itself an alarm
- **Mondays 05:30** — `verify.yml` asserts every VM matches the standard; healthy = **changed=0**
- **Monthly** — patching; dev hosts reboot automatically, prod is reported, never rebooted
- **At login** — catch-up run if bb was powered off over 06:40

## Panel 6 — The governing principle (bold banner, amber)

**"A failure must be loud."** Every mechanism exists because an earlier version failed silently and
looked like success. Show three short before/after examples:

- Empty inventory read as success, nothing patched → **deploy refuses fewer than 5 hosts**
- Stale checkout deployed looked correct → **preflight refuses a stale or dirty standard**
- A job that stopped running still showed "exit 0" → **the watchdog judges freshness first**

## Panel 7 — How I work with Claude Code (footer strip)

Four steps, left to right: **Plan** (multi-host work starts with a written plan, approved first) →
**Preflight** (PASS/FAIL table, stop on any FAIL) → **Change test-first, via a PR** (squash-merged)
→ **Deploy, then verify** (`changed=0` on a second run, and a fix is not done until the job that
found it has run again).

Escalation ladder, smallest first: *direct work → one subagent → adversarial code-challenge panel →
large fan-out, opt-in only.*

Closing line at the bottom: **"GitHub is canonical. Ansible is the delivery. Proof, not trust."**
