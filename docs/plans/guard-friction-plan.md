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

## Outcome — 2026-10-26

claude-config #31 (`695ba11`) and claude-vm-standard #76 (`2c388d5`) merged; issues claude-config
#28, #29 and #30 closed against #31.

The review took four rounds, each finding a wrong *allow* the previous fix had left:

| Round | Verdict | Finding |
| --- | --- | --- |
| 1 | NO-GO | `git push origin :` read as a delete, though it pushes every matching branch; a delete first hid a real push after it; a `stash pop` or shell write before a same-command commit shipped unreviewed |
| 2 | NO-GO | `checkout stash@{0} -- path`, or a checkout of a tag, before the push brought in content the superset never asks about |
| 3 | NO-GO | `api-request-blob` entries replay tool results too, so an old failing result after a newer test edit set a red |
| 4 | GO | — |

Round 3 also found the real cause of item 2's missed red. Claude Code 2.1.309 writes
`api-request-blob` entries that replay a turn's tool calls after their results. That is 648 of them
in one bb session, and they occur in 16 of .22's 20 latest transcripts. A replayed test edit reset
the red its run had just set, so batching had nothing to do with it. It also refused this session's
own edits twice. `red_state` now skips those entries; across 300 transcripts no call or result
appeared only in one.

Evidence:
- `tests/guard-review-push-tests.sh` (new) 30/30; `tests/guard-red-run-tests.sh` 92/92.
- 28 of 28 mutants killed. claude-config `make check` rc=0.
- claude-vm-standard: `shell-negative-tests.sh` 15/15, `make check` rc=0.

| # | Result |
| --- | --- |
| 0 | preflight 21/21 PASS, 9 hosts |
| 1 | bb `~/.claude` and the golden checkout at `695ba11`; stale remote-tracking refs pruned on .16 and the golden checkout |
| 2 | deploy rc=0, failed=0 (changed=3 on vm-222, 2 elsewhere); second deploy changed=0 on all 10 rows |
| 3 | vm-420 canary rc=0, changed=2, `starship.toml` identical to the standard; fleet rc=0, failed=0; second run changed=0 on 9/9. vm-222 changed only the package index |
| 4 | verify rc=0, failed=0, changed=0 on 9/9 |
| 5 | `~/.vm-verify-status`: `OK 2026-10-26 09:15 · 9 hosts, 0 failed`; watchdog 09:16 all clear, 42 checks, 0 problems |
| 6 | .16 at `695ba11`, clean; its `starship.toml` replaced (A1) |
| 7 | vm-225, deployed `guard.py review`: `push --delete` 0; `commit -am && push` 2; `stash pop && commit && push` 2; `checkout -b && push` 2, because the scratch tree held a dirty risky file (the superset's documented cost) |

Still open:
- a script that commits before the push (`sh ./do-commit.sh && git push`) is judged on HEAD;
- `files_touched` and `completed_reviews` still read blob entries (no wrong result found);
- a `git push` inside a heredoc fed to `python3` is read as a push. That is deliberate, since the
  script could push through `subprocess`, but it refused one of this session's commands.
