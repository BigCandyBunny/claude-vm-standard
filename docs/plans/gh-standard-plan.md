# gh: the current GitHub CLI on every machine

Drafted 2026-12-12. Status: **approved 2026-12-12**; outcome in section 6.

## 1. The failure this closes

Hermes on vm-225 needed `gh` and it was not installed. Nothing in this repo, `proxmox-estate` or
template 8003 installs or checks it, so each machine has whatever was put there by hand. Ubuntu
24.04's archive offers 2.45.0 and stays there; upstream is at 2.107.0 (released 2026-12-10).

## 2. Facts, each measured on 2026-12-12

| Machine | `gh --version` | Source | `gh auth status` |
| --- | --- | --- | --- |
| .15 bb | 2.106.0 | brew (2.107.0 available) | logged in |
| .16 bb-laptop | 2.106.0 | pacman; the newest the Omarchy mirror carries | not logged in |
| .22 vm-222 | 2.45.0 | Ubuntu archive | logged in |
| .24 vm-224 | absent | | |
| .25 vm-225 | 2.107.0 | cli.github.com, added by hand at 13:03 today | not logged in |
| .28 vm-428 | 2.45.0 | Ubuntu archive | logged in |
| .29 vm-229 | absent | | |

| Fact | Command | Result |
| --- | --- | --- |
| Preflight | `ansible/scripts/preflight.sh` | 19/19 PASS |
| The devtools play is otherwise converged | `ansible-playbook provision-devtools.yml --check --diff` | no tool or apt-set change on any of the 5 VMs |
| The signing keyring on vm-225 is upstream's | `sha256sum` against a fresh download | both `6084d5d7…811b` |
| All five VMs reach the apt repo | `curl -sI https://cli.github.com/packages/dists/stable/InRelease` | 200 on each |
| `unattended-upgrades` runs daily on all five | its log, and the apt timers | a clean run on 2026-12-12 on each |
| It skips `gh` today | `apt-config dump` | only Ubuntu origins are allowed |
| It accepts the gh repo as an extra origin | `unattended-upgrade --dry-run --debug` on vm-225 with a temporary config | `site=cli.github.com` joins the Ubuntu origins |
| The monthly `update.yml` cannot be what keeps `gh` current | `~/Library/Logs/claude-vm-update.log` | vm-224 errored in all 5 runs from 2026-08-10 to 2026-12-01 (section 5) |

## 3. The change

`gh` is **not pinned**, unlike yazi and lazygit: the requirement is the current version. It comes from
GitHub's apt repo, and the daily `unattended-upgrades` run keeps it current. No new scheduled job.

**`provision-devtools.yml`**, on `linux_vms`:

1. The keyring at `/etc/apt/keyrings/githubcli-archive-keyring.gpg`, pinned by sha256.
2. The repo at `/etc/apt/sources.list.d/github-cli.list`. Same paths and content as vm-225 has now,
   so that host is adopted rather than given a second entry.
3. An index refresh **forced while apt does not offer `gh` from cli.github.com**. The play's existing
   refresh has `cache_valid_time: 3600`; on a fresh cache it would do nothing, and apt would install
   2.45.0 and report success. Keyed on that state and not on the repo file having changed, so a run
   that dies in between recovers.
4. `gh` with `state: latest`, then an assert that the installed version is at least 2.107.0.
5. `/etc/apt/apt.conf.d/52github-cli`, which adds `site=cli.github.com` to the unattended origins.

**`verify.yml --tags devtools`** (weekly, through `vm-verify`): `gh` is at least 2.107.0, apt's
candidate comes from cli.github.com, the unattended origin is in `apt-config dump`, and the installed
release is at most 75 days old. It does not compare with the newest release, because a Monday run
could fall between a release and that day's upgrade. The longest gap in the 60 releases to
2026-12-10 was 35 days (`gh api repos/cli/cli/releases`), so an older one means upgrades stopped.

**`scripts/monthly-update.sh`**: `HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade gh` for bb, with a
failure written to the log, and a watchdog check ("gh on bb") with the same 75-day bound. Cleanup is off because its autoremove once took the python the launchd
jobs pin.

**.16**: no change. pacman already supplies `gh`, and `omarchy-update` brings 2.107.0 when the mirror
has it. Installing one package ahead of the mirror is a partial upgrade, which Arch does not support.

Tests first: `devtools-negative-tests.sh` gains the forced refresh, the keyring pin, and the version
floor agreeing in both playbooks. Then `make check`, the adversary review that `[review]` requires,
and the README's devtools section.

## 4. Phases

| # | Hosts | Command | Check | Rollback |
| --- | --- | --- | --- | --- |
| 1 | none | branch `feat/gh-standard`, then the PR | `make check` green, review GO | close the PR |
| 2 | vm-428 (<lan>.28) | `ansible-playbook provision-devtools.yml --limit vm-428` | `gh --version` is 2.107.0 or later; `gh auth status` still logged in; a second run reports `changed=0` | below |
| 3 | vm-222 (.22), vm-224 (.24), vm-225 (.25), vm-229 (.29) | the same without `--limit` | `ansible-playbook verify.yml --tags devtools` green on all 5 | below |
| 4 | bb (.15) | `HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade gh` | `gh --version` | `gh` 2.106.0 from its release page |
| 5 | the day after the next `gh` release | none | `gh --version` moved on all 5 VMs with nobody touching them | |

Rollback on a VM: remove the `.list` and `52github-cli`, `apt-get update`, then
`apt-get install --allow-downgrades gh=2.45.0-1ubuntu0.3` on .22 and .28, or `apt-get remove gh` on
.24 and .29. vm-225 keeps its hand-made install; remove only `52github-cli`.

No task restarts a service or reboots a host. A package install does trigger `needrestart`, as the
daily unattended upgrades already do.

**UNVERIFIED:** that the existing logins on .22 and .28 survive 2.45 to 2.107. Phase 2 tests it on
vm-428 before vm-222 is touched.

## 5. Not in this change

- **Logging in.** Installing `gh` does not authenticate it, and `gh auth login` is interactive.
- **vm-224's monthly patching.** `update.yml` stops there on a firefox downgrade: the mozillateam pin
  (priority 1001) wants the PPA's 162.0 in place of the installed snap stub `1:1snap1`, and apt
  refuses a downgrade under `-y`. Daily security updates still run. `gh` does not depend on the fix.

## 6. Outcome, 2026-12-12

| Phase | Result |
| --- | --- |
| 1 | `make check` rc=0, 613 checks. Adversary review GO with seven minors, all addressed before any production host. Push and PR wait for Leif |
| 2 | vm-428 2.45.0 -> 2.107.0. The login survived: `gh api user` answers. Reruns report `changed=0` |
| 3 | vm-222 2.45.0 -> 2.107.0, login kept; vm-224 and vm-229 absent -> 2.107.0; vm-225 stayed at 2.107.0 and gained the unattended origin. Second run `changed=0` on all four. `verify.yml --tags devtools`: failed=0 on all 5 VMs |
| 4 | bb 2.106.0 -> 2.107.0 |
| 5 | **open**: the first release after 2.107.0 has to arrive on the VMs by itself. Until then only the dry run says it will: `unattended-upgrade --dry-run --debug` lists `site=cli.github.com` on all 5 |

Start times of the running system services and containers on the four production VMs were the same
before and after. Not logged in to `gh`: .16, vm-224, vm-225, vm-229.
