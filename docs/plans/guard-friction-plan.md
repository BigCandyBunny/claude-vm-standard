# Guard friction from .22, and the starship prompt — rollout plan

2026-10-26. Two changes, one rollout.

1. **claude-config `fix/guard-friction`** (`d550df7`): the friction found on .22 on 2026-10-25.
   - `review` lets a push delete through, and it judges a push whose branch or commit is created
     earlier in the same command on a superset of what that command can ship. Before this, the
     commit case let a risky file ship unreviewed.
   - `tdd` reads a red whose `N failed` summary was cut off by `head`.
   - A source edit sent in the same batch as its test run gets its own message.
   - `house/enforcement.md` notes that `spec`/`review`/`ci` refuse a `cd` only the shell can
     resolve.
   - Suites: `guard-review-push-tests.sh` (new, 17 cases) and `guard-red-run-tests.sh` (+4); 11 of
     11 mutants killed; `make check` rc=0.
2. **claude-vm-standard `feat/starship-username-git`**: vm-222's `~/.config/starship.toml`, edited
   on 2026-10-25, becomes `ansible/files/starship.standard.toml`. Leif confirmed the edit is
   intended. It is the one fault behind the watchdog's Telegram alert: verify of 2026-10-26 05:31
   exited 2, failing only vm-222's `starship.toml`.

No settings change: the hooks already wired on the VMs are the ones that change. `guard.py`
reaches the VMs through the deploy's mirror.

## Hosts

From preflight's inventory, 2026-10-26: vm-222 .22, vm-224 .24, vm-225 .25, vm-229 .29, vm-230 .30,
vm-420 .20, vm-421 .21, vm-423 .23, vm-428 .28. Author hosts: bb (.15, localhost) and bb-laptop
(.16, hostname `omarchy`).

## Phases

| # | What | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS | — |
| 1 | Both PRs merged; bb pulls | .15 | `git -C ~/.claude pull --ff-only`; same in `~/Claude-Workspace/sources/claude-config` | both at the merge sha | `git reset --hard <old sha>` |
| 2 | Claude standard | 9 VMs | `ansible-playbook deploy-claude-standard.yml`, twice | rc=0, failed=0; second run changed=0 | redeploy from the previous claude-config sha |
| 3 | Shell standard, canary first | vm-420, then 9 VMs | `ansible-playbook provision-shell.yml --limit vm-420`, then without `--limit`, then again | rc=0; last run changed=0 | provision from `main` before this PR |
| 4 | Verify | 9 VMs | `ansible-playbook verify.yml` | rc=0, failed=0 on 9/9 | — |
| 5 | Close the alert | .15 | `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify`, then the watchdog | `~/.vm-verify-status` reads PASS | — |
| 6 | .16 | .16 | `ssh bb-laptop 'git -C ~/.claude pull --ff-only'` | at the merge sha, clean | `git reset --hard <old sha>` |
| 7 | Live checks | vm-225 | the review and tdd cases fired against the deployed `guard.py` in a scratch repo | delete exit 0; `commit -am risky && push` exit 2 | — |

## Assumptions not verified by a command

- **A1** Starship goes to the 9 VMs, and by hand to .16, which Leif asked for on 2026-10-26: done
  that day, the file byte-identical to the standard, the old one kept as
  `~/.config/starship.toml.bak-2026-10-26` (rollback: move it back). .15 keeps its own.
  `provision-shell.yml` targets neither, so verify does not watch .16's copy.
- **A2** vm-222's file is the whole intended edit. It was adopted byte for byte, comments
  included.
