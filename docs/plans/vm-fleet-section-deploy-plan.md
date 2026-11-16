# Deploy plan — the VM Fleet section to every Claude VM

Ships claude-config `fa5e7e8` (#32): the `## VM Fleet` table in the user-global `CLAUDE.md`. Written
2026-11-16. **Run on 2026-11-16; the result is under *Outcome* at the end.**

## What changes

`git diff --stat HEAD origin/master` in the golden checkout (`~/Claude-Workspace/sources/claude-config`,
1 behind) shows only `CLAUDE.md | 23 +++`. claude-vm-standard `main` has changed since the last fleet
deploy (#82), but only by adding a check-mode `debug` task, which does nothing on a real run. So on each
VM the only expected change is `~/.claude/CLAUDE.md`: changed=1 per host.

## Hosts

From `ansible-inventory --graph claude_vms`: vm-222 .22, vm-224 .24, vm-225 .25, vm-229 .29,
vm-230 .30 (prod); vm-420 .20, vm-421 .21, vm-423 .23, vm-428 .28 (dvlp). bb .15 already has it, since its
`~/.claude` is the clone. bb-laptop .16 is an author host with its own clone, so the playbook doesn't reach it.

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 1 | Golden checkout current | bb | `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only` | HEAD = `fa5e7e8` | `git reset --hard 695ba11` there |
| 2 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS | — |
| 3 | Canary, dry | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | only `CLAUDE.md` in the diff, the +23 lines | nothing written |
| 4 | Canary, real | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420` | changed=1; `verify.yml --limit vm-420` failed=0; `grep -c '^## VM Fleet' ~/.claude/CLAUDE.md` = 1 there | revert #32 in claude-config, phase 1, redeploy |
| 5 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | changed=1 on each new host, 0 on vm-420; `verify.yml` failed=0 on 9 | as phase 4, on `claude_vms` |
| 6 | Laptop | bb-laptop | `ssh bb-laptop "git -C ~/.claude pull --ff-only"` | `git -C ~/.claude log -1` = `fa5e7e8` | `git -C ~/.claude reset --hard` to the previous HEAD |

## Assumptions not verified by a command

1. The diff in phase 3 carries nothing beyond `CLAUDE.md`. The deploy also syncs `house/`, `hooks/`,
   `agents/` and the rest. A host that drifted since the last deploy would show more, and I would stop
   there.
2. bb-laptop is reachable (Wi-Fi or tailnet), and its `~/.claude` has no local commits that would block
   a fast-forward. Preflight's `no unpushed standard on bb-laptop` covers the second.

## Outcome (2026-11-16)

| # | Result |
| --- | --- |
| 1 | Golden checkout fast-forwarded to `fa5e7e8`. |
| 2 | `preflight.sh` ALL PASS. |
| 3 | vm-420 `--check --diff`: changed=1, one file (`~/.claude/CLAUDE.md`), +23 −0. Assumption 1 held. |
| 4 | vm-420: changed=1; `verify.yml --limit vm-420` ok=71 failed=0; `## VM Fleet` present. |
| 5 | Fleet: changed=1 on the 8 others, changed=0 on vm-420, failed=0 everywhere. `verify.yml` failed=0 on 9; `## VM Fleet` present on 9. The first host in a run shows a higher `ok` count (29 vs 21 for the deploy, 71 vs 67 for verify), consistent with control-node tasks counted against it. |
| 6 | bb-laptop: 1 behind → fast-forwarded to `fa5e7e8`; `## VM Fleet` present. |
