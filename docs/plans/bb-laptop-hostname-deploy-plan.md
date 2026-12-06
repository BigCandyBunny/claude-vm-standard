# Deploy plan: bb-laptop's hostname in the fleet table

Ships claude-config #41 (`d6bb656` on its branch): the `.16` row of the user-global `CLAUDE.md`
now names hostname `bb-laptop`, not `omarchy`. Written 2026-12-06. Same shape as
`vm-fleet-section-deploy-plan.md`.

## What changes

The golden checkout is at `d5a1844` (#40) and current with origin. `verify.yml` (2026-12-06,
before this deploy) failed once on every one of the nine VMs, on the same assert:
`house/ci.md` differs from the checkout. That is #39 not yet deployed. #40 changes only six
`projects/*/memory/*.md` files. So the expected change per VM is `house/ci.md`, `CLAUDE.md`, and
whichever of those memory files the host carries.

## Hosts

From preflight 2026-12-06, all on `<new>`: vm-222 .22, vm-224 .24, vm-225 .25, vm-229 .29,
vm-230 .30 (prod); vm-420 .20, vm-421 .21, vm-423 .23, vm-428 .28 (dvlp). bb gets the change by
its own clone. bb-laptop .16 is an author host with its own clone; the playbook does not reach it.

## Preconditions (Leif)

1. Merge #41.
2. bb-laptop: an Omarchy update at 10:17 today symlinked `skills/omarchy-*` into `~/.claude`;
   only `/skills/omarchy` and `/skills/diagnose-crash` are in `.git/info/exclude`, so preflight
   FAILs "no unpushed standard on bb-laptop". Fix:
   `ssh bb-laptop "echo '/skills/omarchy-*' >> ~/.claude/.git/info/exclude"`

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 1 | bb clone + golden checkout current | bb | `git -C ~/.claude switch master && git -C ~/.claude pull --ff-only && git -C ~/.claude branch -D docs/bb-laptop-hostname`; `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only` | checkout HEAD = #41's squash commit | `git reset --hard d5a1844` in the checkout |
| 2 | Preflight | all | `ansible/scripts/preflight.sh` | 22/22 PASS | — |
| 3 | Canary, dry | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | diff touches only `CLAUDE.md`, `house/ci.md`, memory files | nothing written |
| 4 | Canary, real | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420` | `verify.yml --limit vm-420` failed=0; `grep -c 'bb-laptop (\`bb-laptop\`)' ~/.claude/CLAUDE.md` = 1 there | revert #41, phase 1, redeploy |
| 5 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | `verify.yml` failed=0 on 9 | as phase 4 |
| 6 | Laptop | bb-laptop | `ssh bb-laptop "git -C ~/.claude pull --ff-only"` | its `git log -1` = #41's squash commit | `git -C ~/.claude reset --hard` to the previous HEAD |

## Assumptions not verified by a command

- The verify run stopped at the first failed assert on each host (ok=8 of the usual set), so the
  asserts after the mirror check have not been seen on the new subnet. Phase 5's verify is the
  first full check of the fleet on `<new>`.
- #41 also rewrites the `.16` note: the laptop is in the standard only when wired (static `.16`).
  bb's `ssh bb-laptop` now goes to `<new>.16` (tailnet if that port is closed), `HostKeyAlias
  bb-laptop`; verified by `ssh -G` and a BatchMode login landing on `<new>.16`. Backups:
  `~/.ssh/config.pre-laptop-wired`, `~/.ssh/known_hosts.pre-laptop-wired`.

## Outcome (2026-12-06)

- #41 merged as `37e33bb`; bb's clone, the golden checkout and bb-laptop (pulled by Leif, after
  `/skills/omarchy-*` went into its `.git/info/exclude`) all at `37e33bb`. Preflight 22/22 PASS.
- Canary vm-420: changed=3 (`CLAUDE.md`, `house/ci.md`, `skills/shipgh/SKILL.md`; the last two
  are #39), verify ok=73 failed=0.
- Fleet: changed=3 on seven VMs, 4 on vm-222 (plus the #40 memory sync), 0 on vm-420.
  `verify.yml` failed=0 on all nine, every host addressed on `<new>`.
