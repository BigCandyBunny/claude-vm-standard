# claude-vm-standard

Pushes the golden Claude Code baseline to every Ubuntu VM so `claude` behaves identically everywhere.

## Where the standard comes from

The laptop (`leif@192.0.2.16`) is the canonical machine. Its `~/.claude` **is a git repo** —
`git@github.com:BigCandyBunny/claude-config.git`, with an allowlist `.gitignore` plus a pre-commit
hook that refuses credentials — so the golden tree is already versioned. This repo does not copy it;
it deploys from a read-only checkout of it:

```
laptop ~/.claude ──git push──▶ claude-config ──git pull──▶ MacMini checkout ──ansible──▶ VMs
```

Nothing reads any machine's live `~/.claude` at deploy time. **Edit the standard on the laptop and
push it**; the VMs get whatever `claude-config` says.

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
- Toolchain the standard depends on: `ruff` (via `uv tool install`), `pyright` (via `npm -g`), the
  `pyright-lsp@claude-plugins-official` plugin, and a PATH line in `.profile`/`.zprofile`/`.zshrc`/
  `.bashrc` so `~/.local/bin` + `~/.npm-global/bin` resolve in whatever shell Claude Code spawns.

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

On each VM: `python3 >= 3.11` (guard.py needs `tomllib`), `jq`, `git`, `rsync`. The playbook asserts
these and fails loudly rather than installing a standard that cannot run.

## Use
1. On the laptop: make the change in `~/.claude`, commit, push.
2. On the MacMini: `git -C ~/Claude-Workspace/sources/claude-config pull`.
3. From `ansible/`:
   - Dry run:  `ansible-playbook deploy-claude-standard.yml --check --diff`
   - Deploy:   `ansible-playbook deploy-claude-standard.yml`
   - One host: add `--limit vm-425`

The run is idempotent — a second run reports `changed=0`.

## Verifying a host
```
ls ~/.claude/house                       # 7 modules
python3 ~/.claude/hooks/guard.py context # exits 0 (no guard.toml ⇒ no-op)
jq -r '.model, (.permissions.defaultMode|tostring)' ~/.claude/settings.json   # claude-opus-5, null
zsh -lc 'command -v ruff pyright claude'
```
Then in a scratch repo whose `CLAUDE.md` imports `@~/.claude/house/python.md`, `/memory` must list
that module as loaded.

## Hook contract — read stdin, not the environment
Claude Code passes hook input as **JSON on stdin**; there is no `$CLAUDE_TOOL_*` environment
variable. The `PostToolUse` autoformat therefore starts with
`f=$(jq -r '.tool_input.file_path // empty')`, the same field `guard.py` reads. It read a
nonexistent env var until 2026-07-31 and had been a silent no-op the whole time — if you add a hook,
verify it against a live payload rather than assuming it fired.

That hook is also why `ruff` and `pyright` are part of the deploy: without them on `PATH` the `case`
body fails and the file is left unformatted, again silently. The laptop was missing both until
2026-07-31 (`uv tool install ruff pyright` — it has no `npm`); the VMs get them from this playbook,
via `npm` for pyright where `npm` exists.
