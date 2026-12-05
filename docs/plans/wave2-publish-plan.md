# Plan — publish wave 2 without the real LAN prefix

Makes four private repos public: hermes-scripts, proxmox-estate, aios, claude-vm-standard. The real LAN
prefix and the bb-laptop tailnet address appear nowhere in what goes public, neither in the files nor in
the history. What stays visible is the estate's convention that a VMID's last two digits are the host
octet. Written 2026-12-05. Source audit: `~/projects/gh-overview/private-repo-publication-audit-2026-12-04.md`.

## Why the repos are recreated, not flipped

GitHub keeps every PR's commits under read-only `refs/pull/*`. A force-push does not move those refs,
and only GitHub Support can remove them. The four repos have 113 PRs between them (92, 4, 16 and 1). If
the existing repos were flipped public, every PR page would still show the real addresses, and so would
the old Actions logs. So: rewrite the history into a **new** repo under the original name, and keep the
old repo private as `<name>-archive`. The cost is that the public repos have no PR pages.

## Measured 2026-12-05

- **Preflight:** ALL PASS (21/21), after the golden checkout was pulled and `~/.claude/skills/.trash`
  removed.
- **What leaks:** a single /24 prefix, with 24 distinct host addresses in claude-vm-standard, 11 in
  proxmox-estate, 10 in aios and 1 in hermes-scripts. Plus one tailnet address, in claude-vm-standard docs
  only. Commit messages carry addresses too: 15, 4, 3 and 0. No filename contains one. No other private
  range occurs, apart from the `10.0.0.1-5` addresses in claude-vm-standard's tests: test hosts, kept. No
  real tailnet name occurs. The public DNS for the `*.justresults.no` host names returns nothing.
- **Code that needs the prefix to work:**
  - proxmox-estate: `vms.tf` (2 static addresses, 2 DNS servers), `variables.tf` (endpoint and gateway
    defaults), `outputs.tf` (`ansible_host`), `scripts/new_vm.py` (node, gateway), `scripts/backup_state.py`
    (node).
  - claude-vm-standard: `inventory/proxmox_tag.py` (`SUBNET`, the `ENDPOINT` default), `provision-shell.yml`
    and `verify.yml` (`control_node_host`), and the fallback defaults in `aios-backup-pull.sh`,
    `estate-watchdog.sh` and `insights-report.sh`. `.env.example` holds real values too.
  - hermes-scripts: `hermes_cockpit_shim.py`. The `--host` default is vm-225's address, and the live
    unit (`~/.config/systemd/user/hermes-cockpit-shim.service`) passes neither `--host` nor
    `COCKPIT_SHIM_HOST`, so it relies on that default.
  - aios: none. Every hit is a comment, a doc, a test fixture or a printed hint.
- **Clones** (`ansible all` + localhost, read-only; unpushed = 0 everywhere):

  | Host | Path | Branch | Dirty |
  | --- | --- | --- | --- |
  | bb | `~/projects/claude-vm-standard` | main | 0 |
  | bb | `~/projects/proxmox-estate` | main | 1 untracked (`docs/estate-principles.md`) |
  | bb | `~/projects/aios` | main | `docs/plans/` and `dump.rdb` untracked; 1 stash |
  | vm-222 | `~/projects/claude-vm-standard` | `fix/memory-sync-never-overwrites` (PR #91) | 0 |
  | vm-222 | `~/projects/hermes-scripts` | main | 0 |
  | vm-225 | `~/projects/hermes/scripts` (live `$HERMES_HOME/scripts`) | main | `hermes-watchdog-digest.sh` modified (+22/−4), plus a `.bak` |
  | vm-428 | `~/projects/aios` | main | 6 untracked |

- **GitHub settings to copy:** squash-only merges and delete-branch-on-merge on all four. Branch
  protection on `main` for three of them (required check `Gate`, strict, enforce admins, no force
  pushes); hermes-scripts has none. Actions secrets, variables, webhooks, deploy keys and rulesets: 0 on
  all four. claude-vm-standard has one open PR (#91). There are no issues.

## Decision: one per-machine file holds the prefix

`~/.config/lan-prefix` holds the first three octets on one line. This follows `~/.config/pve-token`,
which both Proxmox-facing repos already read. Every consumer reads that file, and a `LAN_PREFIX`
environment variable overrides it (that is how the tests steer). **If the file is missing or empty, the
code fails with a clear error. It never falls back to a placeholder,** because the old fallback was the
real prefix in code. This reverses one stated design choice in `load-env.sh` ("every consumer keeps a
tracked default"), for this one key only: a fallback to a documentation address would turn a missing
file into SSH timeouts, which is the slower failure.

On vm-225 the shim's unit gets `Environment=COCKPIT_SHIM_HOST=<address>`, because the shim runs nowhere
else. Renumbering the LAN later (see *Afterwards*) then means editing that file on bb and that one unit
line on vm-225, with nothing to commit.

Docs, tests and `.env.example` use `192.0.2.0/24` (RFC 5737, reserved for documentation) and keep the
last octet. The tailnet address becomes `100.64.0.16`.

## Phase 0 — preconditions (Leif)

1. **PR #91:** merge it or close it. An open PR does not carry over, and vm-222's clone sits on its
   branch.
2. **vm-225 `hermes-watchdog-digest.sh`:** it has been modified and uncommitted since about 2026-10-11.
   Commit it in phase 1, or leave it. The reset in phase 3 keeps it either way.
3. **Approve this plan.**

## Phase 1 — make the code independent of the prefix (one PR per repo, house flow)

Test-first. The gate runs and an adversary review runs where `guard.toml` demands one. Leif merges.

**1a. hermes-scripts.**
- On vm-225: add `Environment=COCKPIT_SHIM_HOST=<vm-225 address>` to the unit, run
  `systemctl --user daemon-reload`, then restart the unit. The old code ignores the variable, so this
  step changes nothing yet.
- Then the code: `--host` defaults to `COCKPIT_SHIM_HOST` and exits with a clear error if it is unset.
  The README says `vm-225`.
- Verify: `ss -ltnp` shows the shim listening on the same address and port as before, and the PromptBox
  round-trip answers.
- Rollback: `git checkout` the previous commit, then remove the line from the unit.

**1b. proxmox-estate.** `variable "lan_prefix"` (no default) is set by the Makefile from
`~/.config/lan-prefix`, and the Makefile refuses to run if the file is empty. The addresses in `vms.tf`,
the gateway and DNS server, the endpoint and `outputs.tf` all become interpolations. `new_vm.py` and
`backup_state.py` read the same file.
- Verify: the planned actions in `tofu plan` on bb are byte-identical before and after. This is the
  acceptance test: the interpolated addresses must equal the literals byte for byte. (Measured: the
  baseline is not "No changes". It carries 2 pre-existing in-place updates, jesse's disk order and
  vbtpro's disk 60→39 GB, which this work leaves alone.) `make check` is green.
- Rollback: revert the PR. No apply ever runs.

**1c. claude-vm-standard.** `proxmox_tag.py` takes `SUBNET` and the endpoint default from the file.
The playbooks get `lan_prefix` from `lookup('file', '~/.config/lan-prefix')`, with an assert that it is
non-empty. `load_env` exports `LAN_PREFIX`, and the script fallbacks are built from it. `preflight.sh`
and the watchdog's `check_env_file` report a missing prefix file as FAIL.
- Verify:
  - `ansible-inventory --list` is byte-identical before and after.
  - preflight is ALL PASS.
  - `ansible-playbook verify.yml` is green on all nine VMs.
  - One estate-watchdog run produces a digest identical to the day before's, apart from timestamps.
  - Deleting the file makes preflight FAIL and the inventory exit non-zero.
- Rollback: revert the PR.

**1d. aios.** No PR. It has no code to change, and the rewrite covers it.

On bb, create `~/.config/lan-prefix` (mode 600) before 1b and 1c merge.

## Phase 2 — rewrite the history (local only, reversible)

Per repo, in the session scratchpad:

```
git clone --mirror git@github.com:BigCandyBunny/<repo>.git <repo>.git
git -C <repo>.git for-each-ref --format='delete %(refname)' refs/pull | git -C <repo>.git update-ref --stdin
git filter-repo --force --replace-text expr.txt --replace-message expr.txt   # run inside <repo>.git
```

`expr.txt` lives only in the scratchpad, because it names the real values. It holds two rules: a
regex that maps the real prefix, when no further digit follows it, to `192.0.2` (so `.0/24`, the bare
prefix and every host address are all covered), and a literal rule that maps the tailnet address to
`100.64.0.16`.

Gate checks. All must hold before phase 3:
1. `git log --all -p` plus every commit message: **zero** matches for the real prefix and the tailnet
   address.
2. The commit count and the branch and tag names equal the original's.
3. The rewritten HEAD tree equals the original HEAD tree with the same substitution applied, compared by
   a script that diffs file by file.
4. `gitleaks git --redact`: no findings.
5. A clone of the rewritten repo passes its own gate (`make check`).

Rollback: delete the scratch mirror. Nothing has left bb.

## Phase 3 — swap, one repo at a time (pilot: hermes-scripts, then proxmox-estate, aios, claude-vm-standard)

1. `gh repo rename <repo>-archive -R BigCandyBunny/<repo>`. The archive stays private.
2. `gh repo create BigCandyBunny/<repo> --private --description "<same>"`, then push the rewritten
   branches and tags (`git push --mirror` from the scratch mirror, which no longer has `refs/pull`).
3. `git ls-remote` on the new repo must equal the scratch mirror's refs.
4. Copy the settings: squash only, delete-branch-on-merge, and the `main` protection (three repos).
   Enable secret scanning and push protection. Read every setting back from the API.
5. **Clones.** `origin` already names `BigCandyBunny/<repo>`, which is now the new repo. On each clone in
   the table, run `git fetch --prune origin && git reset --mixed origin/main`. The trees are the same, so
   the working tree, untracked files and local edits stay as they are. Delete any local branch that
   points into the old history. vm-222's claude-vm-standard clone checks out `main` first.
   - The bb aios stash refers to old commits but stays restorable, because the objects are local.
6. **Flip:** `gh repo edit BigCandyBunny/<repo> --visibility public --accept-visibility-change-consequences`.
   This is the point of no return: forks and caches outlive it. Before it, everything above can be
   undone by deleting the new repo and renaming the archive back.
7. Optionally, `gh repo archive BigCandyBunny/<repo>-archive` makes the archive read-only.

## Phase 4 — verification after the flip

- Anonymous `git clone https://github.com/BigCandyBunny/<repo>`, then the scan from phase 2, check 1:
  zero matches.
- Secret scanning and push protection read back as `enabled`.
- Preflight ALL PASS. The next scheduled watchdog and insights runs are green.
- Update the audit doc's *Status* section. The gh-overview portfolio list and the profile README gain
  the four repos.

## Unverified assumptions

1. **The new repo answers at the old name.** When a repo is renamed, GitHub redirects the old name to
   it. Creating a new repo under the old name should replace that redirect. Checked in phase 3, step 3,
   from a clone, before any clone is reset.
2. **Nothing outside the table clones these repos.** The survey searched `~`, `/opt` and `/srv` to
   depth 5 on every inventory host, bb and bb-laptop. A clone deeper than that, or on a machine outside
   the inventory, would be missed.
3. **The cockpit is the shim's only client**, and it reaches the shim by the same address. Verified only
   by the PromptBox round-trip in 1a.
4. **Commit SHAs referenced in docs and plans** (e.g. "golden at `225136f`") point into the old history
   and will not resolve in the public repo. They are left as they are. The `(#N)` PR numbers in commit
   messages will not resolve either.

## Afterwards (not part of this plan)

Renumbering the LAN to an uncommon prefix, and a cleaner OPNsense layout, belong in a separate plan.
After phase 1 the change touches OPNsense, cloud-init and the two per-host settings, and nothing that
is committed.

## Progress

- **2026-12-05, phase 0:** PR #91 merged (`c8a98e1`); vm-222's clone moved to `main` and its branch
  deleted. Preflight ALL PASS.
- **2026-12-05, 1a hermes-scripts:**
  - The shim unit on vm-225 sets `COCKPIT_SHIM_HOST` from the inventory's `ansible_host`. After a
    restart it listens on the same address and port (`.25:8790`).
  - PR hermes-scripts#2: the bind address comes from the unit, plus the live watchdog-digest fix; 59
    tests pass. Awaiting merge, then `git pull` in vm-225's live clone.
- **2026-12-05, 1b proxmox-estate:** PR proxmox-estate#5.
  - Gate green (88 tests). The plan body is identical to the baseline.
  - Adversary: NO-GO (nameservers were rendered as literals), fixed, then GO.
- **2026-12-05, 1c claude-vm-standard:** branch `chore/lan-prefix-out-of-code`.
  - On bb: the inventory is identical apart from the unrendered `lan_prefix` group var; preflight ALL
    PASS; `verify.yml --tags shell` is green on all nine VMs; every script default resolves to the
    same addresses.
  - Full `verify.yml` is red on all nine for an unrelated reason: `house/ci.md` changed in
    claude-config today and has not been deployed.
  - Adversary: NO-GO (env-file-tests read bb's real prefix file, so CI would go red), fixed.
- **2026-12-05, 1d aios:** PR aios#17 (README note on the placeholders; docs only).
- **2026-12-05, Telegram/phone check (asked by Leif):** the full history of the four repos and all 15
  public repos contains no phone number, Telegram bot token, chat ID or `t.me` link. Leif's own number,
  checked by a script he ran without it entering the session: 0 matches in all 19.
- **2026-12-05, phase 1 merged:** hermes-scripts#2, proxmox-estate#5, aios#17 and
  claude-vm-standard#92. All clones pulled. vm-225's live digest matched `main` before the pull;
  after a restart the shim refuses an unauthenticated POST with 401 on the same address.
- **2026-12-05, phase 2:** for every repo:
  - commit counts unchanged (7/20/94/140);
  - 0 addresses left in any file or commit message;
  - no tree differs beyond the address swap;
  - authors and dates unchanged;
  - gitleaks 0;
  - each repo's gate green on a fresh clone.

  proxmox-estate also dropped two committed `__pycache__` files, which held the prefix in
  compiled bytes. A fresh aios clone needs `uv sync --all-extras` before `make check`; otherwise
  the global ruff 0.16 formats Markdown (pre-existing).
- **2026-12-05, phase 3:** the swap order was hermes-scripts, proxmox-estate, aios,
  claude-vm-standard. For each:
  - the remote refs matched the rewritten mirror before the flip;
  - settings were copied (squash-only, delete-branch-on-merge; main protection with Gate, strict
    and enforce-admins on the three repos with CI; secret scanning and push protection);
  - every clone was reset, with files unchanged.

  The archives hold no Actions secrets or variables. The guard refuses a push from a bare
  mirror, so each push went from a normal clone of the rewritten history.
- **2026-12-05, phase 4:** anonymous clones of all four show 0 address lines and no PR refs.
  Preflight passes from the reset clone.
- **2026-12-05, found afterwards:** five repos already public since 2026-12-04 showed the real
  prefix. Their current files were fixed in wiki-engine#1, knowledge-system#4, ais-os-cockpit#3
  and predictive-failure-agent#2, all merged. Their history keeps the old prefix until the LAN
  is renumbered. Anonymous shallow clones of all 19 public repos: 0 address lines in current
  files.
- **Note:** every PR before the swap, including those named above (claude-vm-standard#92 etc.),
  now lives in the private `<name>-archive` repo. The new repos number PRs from #1.
