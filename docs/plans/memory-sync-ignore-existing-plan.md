# Memory sync never overwrites a host's notes

2026-12-01. Reported by Leif after a deploy to vm-222.

## What happened

`deploy-claude-standard.yml --limit vm-222` ran "Sync projects/ memory additively" at 13:28. The task's rsync used `--checksum`, so it replaced every note whose content differed from the golden checkout. Two notes on vm-222 were rolled back:

- `current-state-2026-07.md`, trade-flow's resume note, from 2026-12-01 to 2026-10-22;
- `MEMORY.md`, its index, which lost one entry.

Both were restored from that day's session transcript. The other 56 trade-flow notes were byte-identical to the golden copies, so nothing else changed.

## Change

`--checksum` is replaced by `--ignore-existing`. A note the host lacks is added, and a note it has is never touched.

**Cost:** a deliberate edit to an existing note made in claude-config no longer reaches a host that already has that note. That is accepted: hosts write their notes, and the golden checkout only harvests them.

## Rollout

1. Merge.
2. On bb: pull the checkout, then `ansible-playbook deploy-claude-standard.yml --limit vm-420` as a canary, then the fleet, then `verify.yml`.

## Verified

- `ansible/tests/test_deploy_memory.py` lifts the task's `rsync_opts` from the playbook and runs them through rsync on a fixture.
- Red before the change: the host's 2026-12-01 note became the golden 2026-10-22 copy.
- Green after it: 3 of 3 (host note untouched, missing note added, host-only note kept).
