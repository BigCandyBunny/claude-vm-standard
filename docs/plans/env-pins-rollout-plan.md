# Rollout plan — the `env` alias pins (Tier B)

Pushes the `env` block now in `ansible/files/settings.standard.json` to every Claude VM, and prunes
`env.CLAUDE_CODE_SUBAGENT_MODEL` / `env.ANTHROPIC_MODEL` where a host has them. Branch
`feat/env-standard`. **Run on 2026-10-11; the result is under *Outcome* at the end.**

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

## Outcome — 2026-10-11

Merged: claude-vm-standard #50 → `ce11a3b` and #51 → `a58f503`; claude-config #11 → `6d13779`.
Preflight 20/20 from `main` at `a58f503` before the first host was touched.

| Phase | Hosts | Result |
| --- | --- | --- |
| 1 | bb | `~/.claude` and the golden checkout at `6d13779`; `negative-tests.sh` 20 passed, 0 failed |
| 3 | vm-420 (.20) | `--check --diff`: `changed=1`, the `env` block added to `settings.json`, nothing removed |
| 4 | vm-420 (.20) | deploy `changed=1 failed=0`; redeploy `changed=0`; verify `ok=63 failed=0`; backup `settings.json.75426.2026-10-11@13:41:21~` |
| 5 | all nine | deploy run by Leif; verify exit 0, `failed=0 changed=0` on all nine; a check-mode deploy `changed=0` on all nine; the four pins read back identical from every host with `jq` |
| 6 | bb | `make check-all` rc=0; `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` → `~/.vm-verify-status`: `OK 2026-10-11 16:01 · 9 hosts, 0 failed` |
| 7 | bb-laptop | see below |

### The alias check

Run on vm-420 once its login was renewed, and on bb, both on 2.1.296:

| Call | Model that ran |
| --- | --- |
| `--model haiku` | `claude-haiku-5-5` |
| `--model sonnet` | `claude-sonnet-5-5` |
| `--model haiku`, `--settings` mapping the haiku pin to sonnet | `claude-sonnet-5-5` |
| `--model haiku`, the process environment mapping the haiku pin to sonnet (bb only) | `claude-haiku-5-5` |

The third row is the one that can fail: it shows the pin in settings `env` decides what an alias
resolves to. The fourth answers assumption 3 — `settings.json` beats a shell export of the same
variable.

### Found during the rollout

- **verify's login-shell assert fired on inherited variables.** Claude Code hands `settings.json`'s
  `env` to every child, so once bb carried the pins a local-connection verify run from inside a
  session reported them as a login-shell export and stopped there: `negative-tests.sh` went to 14
  passed, 5 failed. Fixed in #51 (`env -u` before the login shell is asked), with a regression case.
  Fleet runs over ssh were never affected.
- **vm-420's Claude login had expired.** Every `claude -p`, with or without `--model`, returned
  `OAuth session expired and could not be refreshed`. Unrelated to the pins; renewed by hand. The
  other eight hosts were not checked for the same.
- **The laptop was not on the standard at all.** `~/.claude/settings.json` on bb-laptop was a
  6-line local file — no hooks, no `env`, no `effortLevel` — and the checkout was 5 commits behind,
  at `2b49cb5`. The author-host check exempts `settings.json`, so preflight reported it clean.
  Phase 7 became: local file saved to `~/claude-settings.local-2026-10-11.bak`, committed file
  restored, fast-forwarded to `6d13779`. Side effects: `permissions.defaultMode: "auto"` is now set
  there, and `theme`, `agentPushNotifEnabled` and `inputNeededNotifEnabled` are no longer in the
  live file.
- **The fleet deploy cannot be run from a Claude Code session in auto mode** — the classifier
  refuses it as a production deploy. Phase 5 was run from Leif's terminal.

### Assumptions, after the run

1. Settled for `--model <alias>` on the main loop, on a VM. A subagent spawned from agent
   frontmatter is still UNVERIFIED.
2. Settled for `haiku` and `sonnet`. `claude-opus-5-5` is the fleet's `model` and already in use;
   `claude-fable-5-1` was not exercised.
3. Settled: `settings.json` wins (measured on bb).
4. Settled: the task passed on all nine Ubuntu hosts.
5. Settled: the phase-3 diff and the fleet deploy showed no removal.
6. Still UNVERIFIED. The laptop is on 2.1.292 and nothing updates it on a schedule.

### Not closed

- The estate watchdog has not fired with its new `control-node .env` line; next at 06:40, or
  `launchctl kickstart -k gui/$(id -u)/no.justresults.estate-watchdog`.
- Whether the laptop has what the hooks call (`jq`, `ruff`, `pyright`, `python3` ≥ 3.11). It is
  not in `claude_vms`, so `verify.yml` never looks.
- The stale `bb-laptop` tailnet node was removed by Leif; `tailscale status` lists only `omarchy`.
  bb reaches the laptop by LAN first and the tailnet second (`~/.ssh/config` on bb, not in this repo).
