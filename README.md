# claude-vm-standard

Portable Claude Code baseline, pushed from the MacMini (source of truth) to all Ubuntu VMs so
`claude` behaves identically everywhere.

## What it deploys (to each VM's `~/.claude/`)
- `CLAUDE.md` — lean universal baseline: layering contract, TDD default, working-style, skill pointer.
- `skills/code-challenge/` — the operational-readiness gate skill.
- `agents/challenge-*.md` — its 4 challenger agents.

Skills/agents are read from each machine's **local** `~/.claude/`; there is no shared lookup, so every
VM needs its own copy. The MacMini keeps its copy and is the source.

## Prerequisites (control node = MacMini)
- `ansible-core` plus the `ansible.posix` collection
  (`ansible-galaxy collection install ansible.posix`).
- SSH access to each VM as the user that owns `~/.claude` there.

## Use
1. Edit `ansible/inventory.ini` — list your VMs under `[claude_vms]`.
2. From `ansible/`:
   - Dry run:  `ansible-playbook deploy-claude-standard.yml --check --diff`
   - Deploy:   `ansible-playbook deploy-claude-standard.yml`
   - One host: add `--limit <host>`

Re-run any time the standard changes. The skill sync mirrors the Mac (`delete: true`); the agents
sync is additive (other agents on the VM are left untouched). The global `CLAUDE.md` is backed up
on each change.

## Layering
This installs the **user-global** `~/.claude/CLAUDE.md`. Project `CLAUDE.md` files are concatenated
with no override resolution — keep project-specific rules in the project, and state any deviation
from the global explicitly there.
