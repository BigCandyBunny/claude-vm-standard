# Rollout plan — the `env` alias pins (Tier B)

Pushes the `env` block now in `ansible/files/settings.standard.json` to every Claude VM, and prunes
`env.CLAUDE_CODE_SUBAGENT_MODEL` / `env.ANTHROPIC_MODEL` where a host has them. Branch
`feat/env-standard`, uncommitted as of writing. **Nothing below has been run.**

## Scope

Measured 2026-10-11 from bb (`ansible/scripts/preflight.sh`, 20 checks, ALL PASS; versions by
`ansible claude_vms -m shell -a "zsh -lc 'claude --version'"`):

| Host | IP | Claude Code |
| --- | --- | --- |
| vm-420 | 192.0.2.20 | 2.1.296 |
| vm-421 | 192.0.2.21 | 2.1.296 |
| vm-222 | 192.0.2.22 | 2.1.296 |
| vm-423 | 192.0.2.23 | 2.1.296 |
| vm-224 | 192.0.2.24 | 2.1.296 |
| vm-225 | 192.0.2.25 | 2.1.296 |
| vm-428 | 192.0.2.28 | 2.1.296 |
| vm-229 | 192.0.2.29 | 2.1.296 |
| vm-230 | 192.0.2.30 | 2.1.296 |

Plus, outside the playbook: bb (192.0.2.15, 2.1.296) and bb-laptop (192.0.2.16 / tailnet
100.64.0.16, 2.1.292), which take their `settings.json` from `claude-config`, not from this deploy.

The only file the deploy changes on a VM is `~/.claude/settings.json`, written with `backup: true`.

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Land the code | none | commit `feat/env-standard`, PR, CI green, merge, `git pull` on bb | `make check` rc=0 on `main` | revert the merge |
| 1 | Same pins in `claude-config` | bb | add the four `ANTHROPIC_DEFAULT_*_MODEL` keys to `~/.claude/settings.json` `env`, commit, push; `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only` | `ansible/tests/negative-tests.sh` — the agreement case still passes, now comparing five env keys | revert that commit, push, pull |
| 2 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS table | — |
| 3 | Canary, dry | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | diff shows only the `env` keys added to `settings.json` | nothing written |
| 4 | Canary, real | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420` | `ansible-playbook verify.yml --limit vm-420` green, including the three new env asserts; then the alias check below | see *Rollback* |
| 5 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | `ansible-playbook verify.yml` green on 9; a second deploy reports `changed=0` | see *Rollback* |
| 6 | Close the loop | bb | `make check-all`; `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` | `~/.vm-verify-status` is `OK`, mtime today | — |
| 7 | Laptop | bb-laptop | `ssh bb-laptop 'git -C ~/.claude pull --ff-only'` | `ssh bb-laptop 'jq .env ~/.claude/settings.json'` shows the pins | `git -C ~/.claude reset --hard @{1}` there |

**The alias check, phase 4.** This is what proves the pin does anything, as opposed to being
written. On vm-420, one small paid call per alias:

```bash
ssh leif@192.0.2.20 "zsh -lc 'claude -p --model sonnet --output-format json \"reply ok\"'" | jq '.modelUsage | keys'
```

Expected to name `claude-sonnet-5-5`. If it names anything else, stop: the pin is not being
honoured and phase 5 would ship decoration.

## Rollback

**Reverting the commit and redeploying does not undo it.** The merge only adds: a host keeps any key
the standard stops naming. Two ways that work:

- Per host, restore the backup the deploy wrote:
  `ssh leif@<ip> 'ls -t ~/.claude/settings.json.*~ | head -1'`, then copy it back over `settings.json`.
- Fleet-wide, remove the keys from `settings.standard.json`, add the four `env.ANTHROPIC_DEFAULT_*_MODEL`
  paths to `settings_prune_keys`, and deploy. `merge_settings.py` refuses a prune of a key the
  standard still ships, so the two edits have to go together.

## Assumptions not verified by a command

1. **That `ANTHROPIC_DEFAULT_*_MODEL` in `settings.json` `env` governs how a subagent's alias
   resolves.** Verified only that all four names exist in the 2.1.296 binary (`strings`). The phase-4
   alias check is the measurement; it covers `--model sonnet` on the main loop, not a subagent
   spawned from frontmatter, which remains UNVERIFIED after it.
2. **That the four model IDs are valid for this account.** Taken from the current model list, not
   from an API call. The alias check covers whichever aliases are run.
3. **Which wins when a shell exports a model variable and `settings.json` `env` sets it.** Not
   measured. `verify.yml` now fails on any such export, so the question should not arise.
4. **`zsh -lc env` on the VMs.** The new verify task was run against a fixture on bb only (macOS).
   Phase 4 is its first run on Ubuntu.
5. **No VM currently has `env.CLAUDE_CODE_SUBAGENT_MODEL` or `env.ANTHROPIC_MODEL`.** Not read. The
   phase-3 diff will show a removal if one does.
6. **bb-laptop's binary (2.1.292) knows `ANTHROPIC_DEFAULT_FABLE_MODEL`.** Not checked; the laptop
   is not in `claude_vms` and nothing updates it on a schedule.
