# Rollout plan — the corrected standard on every VM and on .16

Two things ship together, because they reach the same hosts through the same deploy:

- the red-run tdd gate (`claude-config` branch `feat/red-run-gate`, worktree
  `~/projects/claude-config-red-run`), adversary GO on 2026-10-23 after one NO-GO round;
- the repair of what PR #20 (2026-10-22, authored in vm-222's `~/.claude` clone) put into the
  standard.

**Status: awaiting approval. Only the branch's local commits exist; no host has been touched.**

## The standard, unchanged — no special cases

```
any author host ──PR──▶ claude-config (GitHub) ──pull──▶ bb checkout ──ansible──▶ every VM (mirror)
```

- **Author hosts** are bb and .16 (`GOLDEN_AUTHOR_HOSTS="bb-laptop,localhost"`). `~/.claude` there
  is a clone of claude-config, updated by `git pull --ff-only`.
- **Every VM**, vm-222 included, is a **mirror**: `~/.claude` is written by the deploy, never a clone.
- Project-only tooling lives in that project's `.claude/`, never in the standard.

## What was found, 2026-10-23

| Fact | Command | Value |
| --- | --- | --- |
| vm-222's `~/.claude` is a clone | `git -C ~/.claude reflog` on .22 | since 2026-10-15 23:10 (`reset: moving to origin/master`) |
| #20, #21, #22 committed there | same reflog | branches `chore/vbt-skills-and-memory`, `docs/data-calendar-amendment`, `docs/ci-vbt-ssh` |
| vm-222 not an author host | bb `.env` | `GOLDEN_AUTHOR_HOSTS="bb-laptop,localhost"` |
| work origin lacks, on .22 | `git status` on .22 | 2 modified, 4 untracked memory paths |
| #20 into the standard | `git show --stat 63ccb64` | 15 `skills/vbt-*`; `settings.json` rewritten; allowlist narrowed; `.gitignore` lost `!/README.md`; memory from 5 projects |
| vbt skills left their project | `ls ~/projects/modern-statarb/.claude/skills` on .22 | empty |
| .16 is clean, only stale | `git status -sb` on .16 | clean, behind 9, last pull 2026-10-13 |
| .16 did not supply #20's files | sha of `settings.json` | .16 = pre-#20 `1d6ff08`; #20 = `bea25cd` |
| bb is stale too | `git status -sb` on bb | behind 9, guard.py from 2026-10-13 |

## Phases

### 0. Preflight

`ansible/scripts/preflight.sh` from bb; show the table; stop on any FAIL. Then
`ansible-inventory --graph claude_vms` and echo the hosts back.

### 1. claude-config: one PR that carries the corrected standard (no host touched)

On `feat/red-run-gate`, test-first where there is code:
- done: allowlist restored (`624f712`), red-run gate (`1b12d4f`, `b838085`, `1e5c10d`);
- `skills/vbt-*` removed from the standard (all 15);
- `settings.json` restored to pre-#20 (`1d6ff08`, identical to .16's live file);
- `.gitignore` gets `!/README.md` back.

#20's project memory (`projects/*/memory/*.md`) stays. It is trade-flow's notes, which the standard
carries by design, not a rule change. Push, PR. **Leif merges.**
Rollback: revert the merge.

**Done 2026-10-23:** `dec5906` removes the 15 skills, restores `settings.json` (sha `1d6ff08`) and
`.gitignore`. It touches no `[review]` path, so no further review round (house/enforcement.md). The
pre-push gate passed. PR: https://github.com/BigCandyBunny/claude-config/pull/23.

Decided by Leif: .22's 6 memory paths are **discarded**; the vbt skills go to `modern-statarb`
first; the other .22 repos using vbt are handled locally on .22, and modern-statarb's work is rebuilt.

### 2. vm-222: put the vbt skills where they belong, then make it a mirror again

Ordered so that nothing is lost, because a deploy rsyncs `skills/` with `delete: true`:
1. Leif decides on the 6 memory paths (push via PR from bb, or discard).
2. Copy `~/.claude/skills/vbt-*` into the `.claude/skills/` of the .22 project(s) that use them.
   **Leif streamlines which.** Until then the copy goes into `modern-statarb`, where they came from.
3. `mv ~/.claude/.git ~/.claude/backups/claude-config.git.2026-10-23`. That makes the directory a
   mirror again; reversible by moving it back.
4. Deploy with `--limit vm-222`, then `verify.yml --limit vm-222`.
Rollback: move `.git` back; the skills remain in the project either way.

**Done 2026-10-23**, after PR #23 merged (`703af76`), checkout pulled, preflight 20/20 PASS:
- memories: 15 `.md` files across the 6 paths into
  `~/.claude/backups/claude-config-clone.2026-10-23/discarded-memories.tgz`, then removed. Clone
  status after: 0 lines.
- 15 `vbt-*` skills copied into `~/projects/modern-statarb/.claude/skills/`, sha1 identical, untracked
  (modern-statarb is on `014-illustrative-day` with WIP; nothing committed there).
- `~/.claude/.git` moved to `…/claude-config-clone.2026-10-23/claude-config.git`.
- deploy `--limit vm-222`: `changed=3`; `~/.claude/skills` = the 5 standard skills; `guard.py`
  sha1 `4770afde3799` = golden. verify `--limit vm-222`: `ok=63 changed=0 failed=0`. Second deploy:
  `changed=0`.
- the deploy also removed `~/.claude/skills/synced/` (284 entries, Claude Code's claude.ai skill sync).
  vm-420 and vm-224 have none, so .22 now matches them.

**Found while doing it — the deploy cannot report a removal.** The control node's `/usr/bin/rsync` is
openrsync (protocol 29). It prints deletions as `*deleting …` without the `--out-format` prefix
`<<CHANGED>>` that `ansible.posix.synchronize` counts. So the check run reported the skills task `ok`
with 15 skill dirs and `synced/` about to go, and a deploy whose only change is a removal reports
`changed=0`. The deletions do happen. What fails is the report. Phase 3 gets a case: a fixture with an
extra skill dir must make the mirror task report `changed`. The fix candidates are to install
GNU rsync on bb and point `rsync_path`/PATH at it, or `--itemize-changes` parsing. Decide in phase 3.

### 3. Make the defect loud, so it cannot recur silently (this repo, test-first)

- `verify.yml`: **a deploy target whose `~/.claude/.git` exists fails.** That would have fired on
  2026-10-15. Red first in `tests/negative-tests.sh`: a fixture `~/.claude` with a `.git` must fail
  verify.
- `estate-watchdog.sh`: an author host's `~/.claude` **behind** `origin/master` is a finding, with
  `git -C ~/.claude pull --ff-only` printed beside it. Covers bb and .16, both stale 10 days with
  nothing saying so. Red first in `tests/authoring-host-tests.sh`.
- `verify.yml`: `guard.py tdd` must **refuse** a fixture edit (no red run → exit 2) and allow it after a
  red (exit 0), next to `Assert guard.py runs clean` (`verify.yml:520`), whose rc=0 can't fail.

**Done 2026-10-23 on branch `feat/mirror-invariants`**, each case red before its change:

| Check | Suite | Result |
| --- | --- | --- |
| `check_standard_current`, per author host, in the watchdog | `authoring-host-tests.sh` | 25/25; 6 red against a stub |
| verify: `~/.claude` is not a clone | `negative-tests.sh` case 14 | red ("passed a broken fixture"), then green |
| verify: `guard.py tdd` refuses without a red, allows after | cases 15-16, stubbed golden | red, then green |
| verify: intact fixture passes end to end | case 17 | replaces the header's stale "stops at the toolchain" |
| preflight: `rsync reports removals` | `preflight-negative-tests.sh` 13-14 | 14/14; 3 red first |

Live: verify on vm-222 `ok=67 failed=0`, with the tdd smoke passing. vm-420 fails earlier, at the mirror
checksum (`hooks/guard.py` out of date), which is expected until phase 4. `make check` rc=0.
**preflight on bb now FAILs `rsync reports removals`** (openrsync), so phase 4 cannot start until bb
has GNU rsync: `brew install rsync` (3.5.1; `/opt/homebrew/bin` precedes `/usr/bin` on bb's PATH).
`aios-backup-pull.sh` also calls rsync and would pick it up if its PATH includes `/opt/homebrew/bin`.
The gate total 294 in CLAUDE.md/README is the old 284 plus the 10 new checks, not a recount.

**Adversary review of `f5afe7f`: GO, five minors, fixed in the next commit** (house rule: no
further round). Each fix got a failing test first:
1. `check_standard_current` returned FAIL on the same cd/fetch failures `check_standard_pushed` already
   fails on, which made one fault two problems. It now returns a note naming the owning check.
2. preflight probed `rsync` from its own PATH while the deploy used ansible-playbook's. The deploy
   now pins `ansible_rsync_path: /opt/homebrew/bin/rsync` (`ansible.posix` 2.2.2,
   `action/synchronize.py:233`), preflight probes the same path, and a test pins the agreement.
   Proved by putting an openrsync `rsync` first on PATH: all 6 sync tasks still ran the pinned binary.
3. The rsync probe matched across lines. It now matches line by line.
4. The tdd smoke threw away the guard's stderr. A crash now shows its own error.
5. `verify.yml`'s "toolchain probe cannot pass on the MacMini" comment was false. Rewritten.

GNU rsync then exposed `skills/synced/`. Claude Code had recreated it on vm-222, the mirror
deleted it on every run, and the deploy reported `changed`. The skills mirror now uses
`--exclude=/synced/`, covered by `tests/test_deploy_mirror.py` (3/3, run against the real task, and the
openrsync mutant is killed). vm-222 deploys twice with `changed=0` and `synced/` kept; verify gives
`ok=67 failed=0`. bb has GNU rsync 3.5.1 (`brew install rsync`, by Leif).

Seen in passing, not fixed: with `/usr/bin` first on PATH, `python3` is the system one, the dynamic
inventory failed to run, Ansible parsed it as INI, and the deploy printed `skipping: no hosts matched`
with **rc=0** (CLAUDE.md §4's 2026-08-01 hazard). `monthly-update.sh` guards this with its 5-host
floor. The deploy itself has no such floor.

### 4. Deploy to every VM

From `ansible/`, after phase 1 is merged and the bb checkout is pulled:
1. `ansible-playbook deploy-claude-standard.yml --check --diff --limit vm-420`
2. `ansible-playbook deploy-claude-standard.yml --limit vm-420`, then `verify.yml --limit vm-420`
3. `ansible-playbook deploy-claude-standard.yml`, `verify.yml`, then the deploy again: `changed=0`
4. `make check-all` on bb (verify.yml changed)

### 5. The author hosts: bb and .16

The deploy does not reach them; the pull does.
1. Diff each host's live `settings.json` against the merged one first: exempt from the dirty check, so
   a pull could replace local keys unseen.
2. `git -C ~/.claude pull --ff-only` on bb, then `ssh bb-laptop 'git -C ~/.claude pull --ff-only'`.
3. Verify on each: `git status -sb` shows `master...origin/master` with nothing behind, and
   `ls ~/.claude/skills | grep -c vbt` is 0.
4. `launchctl kickstart -k gui/$(id -u)/no.justresults.estate-watchdog`, and read its report.
Rollback: `git -C ~/.claude reset --hard 1928c49` (today's HEAD on both).

## Outcome — phases 4 and 5, 2026-10-23

- **Phase 4**: #69 merged (`fb3545b`), golden at `703af76`, preflight 21/21 PASS. No VM's `~/.claude`
  has a `.git` (`ansible claude_vms -m stat`), and the fleet check run showed no deletion anywhere.
  vm-420 canary: deploy `changed=4`, verify `ok=67 failed=0`. Fleet: deploy `failed=0` on all 9 (7 at
  `changed=4`); verify `failed=0` on all 9; second deploy `changed=0` on all 9. Both new checks
  passed on all 9 hosts (`verify.yml -v`, host paired with message). `make check-all` rc=0.
- **Phase 5**: bb and .16 were clean, 10 behind, and their `settings.json` was identical to origin at
  HEAD and live, so the pull did not touch it. `git pull --ff-only` on both is now at `703af76`, no
  `vbt-*` skills, `guard.py` sha1 `4770afde3799` = golden. Watchdog kickstarted: *all clear*,
  `standard current on bb-laptop` / `on localhost`: `703af76, current`.
- Cleanup (squash-merge rule): `feat/mirror-invariants` and `feat/red-run-gate` deleted after an empty
  diff against their base; the claude-config worktree is removed.

## Open actions — recorded 2026-10-23, end of session

Status 2026-10-23, later: Leif reports 1 and 2 done. `gh secret list` shows only `VBT_SSH_KEY` on
modern-statarb and yolo. PR #17 still reads `OPEN`. Items 5-7 are approved.

Leif's (secrets and GitHub settings, all in his own terminal or the browser):
1. **Revoke the exposed token.** A classic PAT starting `ghp_0pxc` was stored as a secret *name* on
   equity-bond-flow, which makes it readable by anyone who can list secrets. The secret is deleted;
   whether the token was revoked at https://github.com/settings/tokens is **UNVERIFIED**.
2. **Delete the retired `VBT_TOKEN` secrets.** Nothing reads them since #27 and #15:
   `gh secret delete VBT_TOKEN -R BigCandyBunny/modern-statarb` and the same for `yolo`.
3. **Close modern-statarb PR #17** (sprint 002 active, 004 draft). Merging it would make 002 a
   second active sprint beside 013, and `active_spec` picks the first in sort order. The branch
   stays on GitHub for the rebuild.
   `gh pr close 17 -R BigCandyBunny/modern-statarb -c "Superseded: sprints 005-013 landed since; 013 is active. The 002/004 texts stay on this branch for the modern-statarb rebuild."`
4. On vm-222, his own work: rebuild modern-statarb, and move the other vbt repos' skills into
   project scope (`modern-statarb/.claude/skills/vbt-*` is untracked there now). trade-flow:
   decide on `feat/041-external-seam` (tip `2e8e084`, on main and reverted). Today's WIP is on the
   local branch `archive/2026-10-23-external-seam` (`ba95ff9`).

Next work, for approval:
5. **`standard` mode in `guard.py`** (claude-config). Deny `Write`/`Edit` into
   `~/.claude/{CLAUDE.md,house,hooks,skills,commands}`, and Bash `git init`/`git clone` into
   `~/.claude`, on any host whose `~/.claude` has no `.git` (a mirror). No host list is needed.
   `projects/*/memory`, `settings.json`, `agents/` and `skills/synced/` stay writable. Known gap:
   Bash writes by `sed` or a heredoc; verify's clone check stays as the backstop. Build test-first,
   adversary review, then deploy through phases 1-5 above.
6. **Correct `house/ci.md`** (claude-config). "The key can only read a repository" is false. The
   CI key `vbt CI (4 repos)` (id 167431116) is an *authentication* key on BigCandyBunny, so it can
   push to every repo that account reaches. It serves 3 repos, not 4 (`equity-bond-flow-effects` is
   a checkout of `equity-bond-flow`). The narrower option is a machine account with read access to
   vectorbt.pro only, if the vendor grants it.
7. Guard and deploy gaps found today, each recorded above with its evidence:
   - source written by Bash bypasses the tdd edit hook;
   - `unittest` output is not read as a red;
   - `BashOutput`/`Monitor` results are not paired with their test run;
   - `guard.py interactive` refuses `ssh -G`;
   - the deploy has no host-count floor: a failed inventory gives `no hosts matched`, rc=0.
8. This file's phase 4/5 outcome and this section are **uncommitted on `main`** in
   claude-vm-standard. Branch and commit them before anything else touches the repo.

Done today and verified, for reference: vbt CI is uniform (SSH key on equity-bond-flow,
modern-statarb, yolo; #27 and #15 green, then merged; worktrees removed). trade-flow on .22 is at
`f55e4fd` content via #213.

## Outcome — open actions, 2026-10-23 evening

| # | Outcome | Evidence |
| --- | --- | --- |
| 1 | Token revoked | Leif's report |
| 2 | `VBT_TOKEN` deleted | `gh secret list`: only `VBT_SSH_KEY` on modern-statarb and yolo |
| 3 | #17 **merged**, not closed | 002 became a second `active` sprint beside 013; modern-statarb #28 set 002 to `draft` |
| 4 | Open, Leif's | .22's `014-illustrative-day` tracks origin at `2a082e2`; 014 work uncommitted |
| 5 | Done | claude-config #25; claude-vm-standard #72 wires it on the VMs |
| 6 | Done | claude-config #24 |
| 7 | 3 of 5 | unittest reds and `ssh -G/-V/-Q` (claude-config #26); deploy host floor (#70) |
| 8 | Done | #71 |

Item 5. The adversary review took three rounds. Round 1 found an option's value read as the
target (`git init -b main`) and a `cd` hidden behind `;`, a newline or an unspaced `&&`. Round 2
found a quoted multi-line commit message split into commands. Round 3 gave GO with two minors, a
subshell `cd` and a trailing comment, both fixed. `tests/guard-standard-tests.sh` passes 55/55, and
17 of 17 mutants were killed.

Deploy of `febd652` (claude-vm-standard) carrying `abb9a69` (claude-config):

- preflight: 21/21 PASS, 9 hosts;
- deploy: rc=0, failed=0, changed=3 per VM; the floor play ran on localhost;
- second deploy: changed=0 on all 9;
- verify: rc=0, changed=0, failed=0 on all 9, including the new standard smoke;
- live on vm-225: a Write to `~/.claude/house/x.md` exits 2;
- .16 fast-forwarded 3 commits to `abb9a69`.

Found on the way: modern-statarb cannot be pushed from bb. Its `make check` fails 25 tests with
`np.longdouble is not the 80-bit extended type`, because bb is Apple silicon. The `ci` guard runs that
gate before every push, so #28 was pushed by hand. Pushes for that repo belong on .22.

Still open from item 7: Bash writes into a `[tdd] source` path, and `BashOutput`/`Monitor` results
not paired with their run. The transcript shape of the second is not yet captured.

## Outcome — item 7 closed, 2026-10-23 night

Both remaining gaps closed in claude-config #27 (`6aab0e9`) and wired on the VMs by #74 (`1c61e8a`).

- **Bash writes.** `tdd` fires on Bash too. A command that writes a guarded `.py` gets a Write's
  verdict: redirections and heredocs, `tee`, `sed`/`perl -i` (`sed -i ''` included), and the
  destination of `cp`/`mv`/`install`/`ln` (`-t DIR` included). A `.py` written under `tests/`
  resets the red.
- **Background runs.** The shape was captured from bb's transcripts: a backgrounded run reports only
  `Output is being written to: <path>`. A later Read of that path, or a Bash command naming it, is
  the run's output. A test edit clears earlier background runs.
- `tests/guard-red-run-tests.sh` 81/81; 20 mutants killed, one equivalent and its code removed.
- Adversary: NO-GO with four findings (an unbalanced quote crashed `red_state`, a stale background
  output released a red, `sed -i ''` was invisible, `grep '>'`/`perl -M`/`mv -t` were refused),
  then two deltas NO-GO on an unexpanded `$S` (in the target, then through `cd`), then GO.
- #74 failed `negative-tests.sh`'s agreement check (26/27) before the edit, 27/27 after;
  `make check` rc=0.

Deploy of `1c61e8a` carrying `6aab0e9`:

- preflight: 21/21 PASS, 9 hosts;
- deploy: rc=0, failed=0, changed=3 per VM; second deploy: changed=0 on all 9;
- verify: rc=0, changed=0, failed=0 on all 9;
- live on vm-225: `settings.json` names `guard.py tdd` twice; `echo x > src/a.py` in a scratch repo
  with an empty transcript exits 2;
- .16 fast-forwarded to `6aab0e9`, clean.

## Assumptions not verified by a command

- **A1** The other 8 VMs' `~/.claude` are mirrors (no `.git`). Phase 3's assert checks it on the
  first verify.
- **A2** Every house shell suite prints `  FAIL  <label>`. True for claude-config and this repo; phase
  0 greps the rest. A repo that does not match is refused source edits.
- **A3** The vbt skills are used only by repos on vm-222.
- **A4** Where #20's `settings.json` and allowlist came from. Not .16, by sha; most likely .22's own
  working tree.

## Known gaps left open

- Bash writes `tdd` still does not see (claude-config #27): from inside a program (`python -c`,
  `awk`, `find -exec`, `sort -o`), unspaced operators (`x>src/a.py`), and `Monitor` output.
- Omission, not deception: a forged summary from a command that runs a test path still passes.
- From the adversary review: a fixture edit under
  `tests/` resets the red; a red in repo A releases repo B; `grep … tests/x.sh` counts as a run.
  UNVERIFIED: truncated output, a subagent's `transcript_path`. (`python -m unittest` output is read
  since claude-config #26.)
- `standard` does not see a Bash write into the standard's paths, a `pushd`, or a `mv` into
  `~/.claude`. verify's "is a mirror" assert is the backstop.
- Closed: `guard.py interactive` refused `ssh -G <host>`; claude-config #26 lets `-G`, `-V` and `-Q`
  through.
