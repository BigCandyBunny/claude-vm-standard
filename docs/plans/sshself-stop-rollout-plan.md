# Rollout plan — the sshself and Stop hooks on every Claude VM

Wires claude-config #33's two `guard.py` modes on the nine `claude_vms`:
- `sshself` on Bash: refuses ssh/scp/sftp/rsync to the host it runs on;
- `stop` on turn end: reports a red `[ci] gate`, and never blocks.

The Insights report's motivating mistake, surveying .22 over ssh from .22 itself, happened on a VM. VMs take
their hooks only from `ansible/files/settings.standard.json`. Branch `feat/vm-sshself-stop`. Written 2026-11-16.
**Run on 2026-11-16; the result is under *Outcome* at the end.**

## Preconditions

1. **claude-config #33 is merged**, and the golden checkout (`~/Claude-Workspace/sources/claude-config`) has
   pulled it. Without that, the deploy mirrors a `guard.py` with no `sshself`/`stop` mode. It falls to
   `else: return 0`, which is harmless but does nothing. **Met 2026-11-16:** golden at `225136f`, and its
   `guard.py` has both modes. The verify smoke below now catches the stale-golden case; the mode assert
   alone did not, because it reads settings.json, not what guard.py does.
2. **The heredoc-unwrap fix** (claude-config, stacked on #33) is either merged first or ships in a later
   deploy. It is independent of this rollout.

## What changes on a VM

- **`~/.claude/settings.json`:** `hooks.PreToolUse[Bash]` gains `guard.py sshself`, and `hooks.Stop` is added
  with `guard.py stop`, timeout 960.
- **`~/.claude/hooks/guard.py`:** mirrored from the golden checkout, as on every deploy; it now carries both
  modes.
- **Measured 2026-11-16:** no VM has a `hooks.Stop` of its own (`null` on all nine). The merge replaces lists,
  so the standard's `Stop` removes nothing today. From now on the standard owns `hooks.Stop`, as it already
  owns `PreToolUse`.

## Code (phase 0, test-first)

1. **Red** (`ansible/tests/test_merge_settings.py`): the standard wires `guard.py sshself` on Bash and
   exactly one Stop hook, `guard.py stop` with timeout 960; `verify.yml` asserts `hooks.Stop` survived the
   merge. Run 2026-11-16: 2 failed, 26 passed.
2. **Green:** both hooks in `settings.standard.json`, plus `.Stop is defined` in verify's
   "keys survived" assert. Verify's mode assert derives the expected modes from the standard, so it
   covers the WIRING of `sshself` and `stop`. It does not cover their behaviour.
3. **Behaviour, not wiring** (adversary NO-GO, finding 2). `ansible/tests/test_verify_sshself_smoke.py`
   requires a verify smoke that fires `guard.py sshself` on the VM:
   - `ssh 127.0.0.1 true` and `ssh $(hostname) true` must be refused (2);
   - `ssh 127.0.0.1 -p 2222 true` must be allowed (0);
   - guard.py must dispatch `mode == "stop"`.

   A guard.py without the modes gives `0 0 0 0` and fails the assert. Red run 2026-11-16: 3 failed.
4. Update the README's settings section. `make check` rc=0, then `make check-all` from bb (CLAUDE.md
   requires it after touching `verify.yml`). Adversary review, because `[review]` covers
   `ansible/files/*` and `ansible/*.yml`.

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Land the code | none | PR, CI, squash-merge, `pull --ff-only` on bb | `make check` rc=0 on main | revert the merge |
| 1 | Golden checkout current | bb | `git -C ~/Claude-Workspace/sources/claude-config pull --ff-only` | HEAD carries #33 — **done 2026-11-16, `225136f`** | a revert PR on claude-config, then pull. Not `reset --hard`: preflight refuses a golden behind origin, and overriding it (`allow_stale_source`) ships a guard.py without the modes |
| 2 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS | — |
| 3 | Canary, dry | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | the diff shows `settings.json` (+sshself, +Stop) and #33's files: `hooks/guard.py`, `CLAUDE.md`, `house/enforcement.md`, `skills/ship/SKILL.md`. Anything else: stop | nothing written |
| 4 | Canary, real | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420` | `verify.yml --limit vm-420` failed=0, including the new sshself smoke (`2 0 2 1`). On vm-420, also refused: `ssh 192.0.2.20 true`, `ssh $(hostname) true`, `ssh vm-420 true` | one PR that reverts phase 0 **and** adds `guard.py stop` and `guard.py sshself` to `settings_prune_hooks`, then redeploy. Both in one PR: `merge_settings` refuses to prune what the standard still ships, and a revert alone leaves `hooks.Stop` on the host, because the merge keeps a key the standard stops naming (both verified by probe). Check afterwards: `jq .hooks.Stop ~/.claude/settings.json` is `null` on the host |
| 5 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | `verify.yml` failed=0 on 9; a second deploy changed=0; `make check-all` from bb | as phase 4, on `claude_vms` |
| 6 | Laptop | bb-laptop | `ssh bb-laptop "git -C ~/.claude pull --ff-only"` | `git log -1` there = #33's merge — **done 2026-11-16, `225136f`** | `git -C ~/.claude reset --hard` to the previous HEAD there: an author host, not deploy-managed |

## Assumptions not verified by a command

1. **`ip -o addr` on the VMs** matches the shape the tests feed through `GUARD_IFACE_OUTPUT`. Phase 4 checks
   it for real on vm-420. A VM refuses its inventory name (`ssh vm-420`) only when `hostname` or an
   ssh_config `HostName` matches it. Template-8003 VMs report other hostnames (`web`, `aiec`, ...), so phase
   4's `ssh vm-420` check may show this gap. If it does, record it and do not fix it inside this rollout.
2. **Stop cost on VMs.** A turn ending with a new dirty tree state in a repo with a `[ci] gate` waits for
   the gate (29 s for claude-config on bb). Not measured on VM repos.
3. **A remote-control or herdr session on a VM** gets no disruption from a Stop hook that prints a
   `systemMessage`. Not tested.

## Outcome (2026-11-16)

| # | Result |
| --- | --- |
| 0 | claude-config #33 and #34, and claude-vm-standard #85 (`1ab5f0c`), merged. Three adversary rounds on #85; the last was NO-GO on the own-address gap, which was fixed before the merge. |
| 1 | Golden checkout at `db3bf3e` (#34). |
| 2 | `preflight.sh` ALL PASS. |
| 3 | vm-420 `--check --diff`: changed=5 — `CLAUDE.md`, `house/`, `hooks/guard.py`, `skills/ship/`, `settings.json` (+`guard.py sshself`, +`guard.py stop`). Nothing else. |
| 4 | vm-420: changed=5; `verify.yml --limit vm-420` ok=73 failed=0, sshself smoke green. On the host: `ssh 192.0.2.20` exit 2, `ssh web` (its hostname) exit 2, `ssh 192.0.2.21` exit 0. **`ssh vm-420` exit 0**: the inventory name is not a name the host knows itself by (assumption 1). It is recorded here and not fixed in this rollout. |
| 5 | Fleet: changed=5 on the 8 others, failed=0 everywhere. `verify.yml` failed=0 on 9, sshself smoke passed on 9. Second deploy changed=0 on 9. `make check-all` rc=0. |
| 6 | bb-laptop fast-forwarded to `db3bf3e` (#34). |
