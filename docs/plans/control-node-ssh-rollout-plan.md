# Rollout — the control-node ssh account (PR #12)

Push `Match final host 192.0.2.15,bb,bb.jrc,bb.justresults.no → User leifnaess` into every Linux
VM's `~/.ssh/config`, so a VM reaching bb offers the account bb actually has.

Written 2026-08-16. Reversible: the change is one `blockinfile` block in one file per host, and
`blockinfile` removes exactly what it wrote (`state: absent`).

## Scope — `linux_vms`, confirmed against `ansible-inventory --graph`

| Host | IP | Group | In this rollout |
| --- | --- | --- | --- |
| vm-420 | 192.0.2.20 | dvlp | yes — **canary** |
| vm-421 | 192.0.2.21 | dvlp | yes |
| vm-423 | 192.0.2.23 | dvlp | yes (no Proxmox tags, so outside `claude_vms`; reachable, checked by hand) |
| vm-428 | 192.0.2.28 | dvlp | yes |
| vm-224 | 192.0.2.24 | prod | yes |
| vm-225 | 192.0.2.25 | prod | yes |
| vm-226 | 192.0.2.26 | prod | yes |
| vm-229 | 192.0.2.29 | prod | yes |
| vm-230 | 192.0.2.30 | prod | yes |
| vm-222 | 192.0.2.22 | prod | yes — last, after its `known_hosts` entry was restored (see below) |

The MacMini control node is out of scope: it *is* 192.0.2.15, and the play targets `linux_vms`.

## Was blocked: vm-222 (192.0.2.22) — resolved

Preflight FAIL, `Host key verification failed`. Diagnosed read-only, and it is **not** a changed
key: `ssh-keygen -F 192.0.2.22` finds no entry in the live `~/.ssh/known_hosts` at all, while the
Aug-14 backup still has one — and that backup's ed25519 key is byte-identical to what the host
presents today (`SHA256:7KB+nEW2ZI5hlz5oiA/5zLiExCPJLmZ0z5Cs8xKS7A8`). The entry was lost when
`known_hosts` was rewritten on 2026-08-14, nothing about the host moved.

Restoring a host key is a trust decision, so it is Leif's command in Leif's terminal:

```bash
ssh-keygen -f ~/.ssh/known_hosts.old -F 192.0.2.22 | grep -v '^#' >> ~/.ssh/known_hosts
ssh -o BatchMode=yes 192.0.2.22 true && echo ok
```

Done 2026-08-16: the entry was restored from the backup, preflight went 18/18, and the host took
the block like the rest. Kept here because the diagnosis is the reusable part — `Host key
verification failed` reads like a changed key and was not one, and the evidence that settled it was
comparing the presented key against the Aug-14 backup rather than trusting either.

## Phases

| # | What | Command | Verification | Rollback |
| --- | --- | --- | --- | --- |
| 0 | Land the change | `gh pr merge 12 --squash`, `git checkout main && git pull` | CI Gate green on #12 | `git revert` |
| 1 | Preflight | `ansible/scripts/preflight.sh` | 17/18 PASS, the one FAIL is vm-222 above | — |
| 2 | Canary, dry | `ansible-playbook provision-shell.yml --limit vm-420 --check --diff` | the diff shows only the ssh block | nothing written |
| 3 | Canary, real | `ansible-playbook provision-shell.yml --limit vm-420` | `ssh vm-420 'ssh -G 192.0.2.15 \| grep ^user'` → `leifnaess` | `blockinfile state=absent`, or restore `~/.ssh/config` — untouched hosts have no file to restore |
| 4 | Fleet | `ansible-playbook provision-shell.yml --limit '!vm-222'` | summary names every host under "ssh control-node block written" | as phase 3, per host |
| 5 | Verify | `ansible-playbook verify.yml --tags shell --limit '!vm-222'` | `ssh resolves leifnaess for all 4 names` on every host | — |
| 6 | Idempotence | re-run phase 4 | `changed=0` | — |

## Outcome — 2026-08-16

Complete: **all 10 hosts** carry the block. vm-420 first as the canary, then the other eight, then
vm-222 once its `known_hosts` entry was restored — preflight went 18/18 and the play found the host
holding a `~/.ssh/config` at mode 0644, which it also took to 0600.

- canary dry run wrote nothing and diffed exactly the four block lines at BOF, above vm-420's
  existing `macmini-tunnel` entry
- fleet run: `failed=0 unreachable=0`, every host named under "ssh control-node block written"
- `verify.yml --tags shell`: `ssh resolves leifnaess for all 4 names of the control node`,
  `changed=0 failed=0` on all 10
- idempotence: a second fleet run reported `changed=0` throughout
- end to end, per host, through each VM's own default config rather than the playbook's: `ssh -G`
  for `192.0.2.15`, `bb`, `bb.jrc` and `bb.justresults.no` returns `leifnaess` on all 10

### The same defect in the other direction — bb → vm-230, fixed by hand

Found while proving the rollout: `ssh 192.0.2.30` **from bb** was refused with
`Permission denied (publickey,password)`, which reads as a key problem and is not one. bb's own
`~/.ssh/config` carried a `User leif` block for all nine other fleet addresses and none for
192.0.2.30, so ssh fell back to bb's login name — `leifnaess` — and vm-230 has no such account.
The connection is refused before any key is considered; sharing a key with the host cannot fix it,
and `leif@192.0.2.30` always worked.

That is this same rollout's bug with the arrows reversed: the estate had two accounts and one
config that only mentioned one of them.

Fixed on bb by hand, three lines after the `.29` block, matching every entry around it:

```
Host 192.0.2.30
  HostName 192.0.2.30
  User leif
```

Verified: `ssh -G 192.0.2.30` resolves `user leif`, a bare `ssh 192.0.2.30` lands as
`leif@ubuntu-2404-server`, and all ten fleet addresses now resolve `leif` from bb.

**Not managed by this repo.** `provision-shell.yml` targets `linux_vms`, and bb is the control node
— its `~/.ssh/config` has no owner, which is why the gap survived. If a second one shows up, that is
the argument for giving it one rather than fixing it by hand again.

## Keeping it converged — the weekly verify, now scheduled

The block is one of the things `verify.yml` asserts, so a standing weekly run is what stops it
rolling back quietly: a host rebuilt from an older template, or a hand-edited `~/.ssh/config`, shows
up as `ssh on <host> would not log in to the control node as leifnaess` rather than as a connection
that fails months later.

The `0 6 * * 1` crontab line this README and `verify.yml`'s header have always suggested was **never
installed** — checked on bb 2026-08-16, `crontab -l` said `no crontab for leifnaess`, and every
full-fleet verify this estate had ever had was typed by hand, this rollout's included.

It is now a launchd agent, `no.justresults.vm-verify`, running `scripts/vm-verify.sh` at 05:30 on
Mondays — an hour before the estate watchdog reads what it leaves. launchd rather than cron because
cron skips a job outright when the Mac is asleep at the scheduled minute, which for 05:30 Monday is
most weeks; launchd runs the missed occurrence at next wake.

Wired to the watchdog as **two** checks, because they catch different things:

- `vm-verify` — the ordinary agent check: the program exists, the last run exited 0.
- `weekly fleet verify` — reads `~/.vm-verify-status`. This exists because no exit code can say "it
  stopped running": launchd keeps `last exit code = 0` for ever, so an agent that last fired in July
  reports exactly what one that fired this morning reports. Only the file's mtime separates them, so
  a status older than 8 days fails regardless of what it says.

Proved live 2026-08-16, not merely installed: `launchctl start` → the agent verified 10 hosts,
`0 failed`, wrote `OK 2026-08-16 20:13 · 10 hosts, 0 failed`, exited 0, and the watchdog's next run
printed `ok vm-verify` and `ok weekly fleet verify — … 10 hosts, 0 failed (0h ago)`.

## Assumptions, and how each was checked

- **`Match final` parses on the fleet's OpenSSH** — checked, not assumed: run against a temp config
  on vm-429 (OpenSSH 9.6p1), all four names plus an alias resolved `leifnaess` while 192.0.2.20
  still resolved `leif`.
- **No host has a `User` for the control node above where the block lands** — vm-420's
  `macmini-tunnel` alias sets `User leifnaess` explicitly and therefore keeps winning, which is the
  same answer. Any host that disagrees fails phase 5 by name rather than passing quietly.
- **The play writes `leif`'s `~/.ssh/config`, not root's.** `sudo ssh` to the control node is out of
  scope and unchanged.

## Final state — 2026-08-16, everything closed

The ssh account was the whole task; the rest is what proving it turned up. All of it is now either
fixed or deliberately recorded as a decision.

| | State |
| --- | --- |
| Control-node account | **all 10 hosts**, verified through each VM's own `ssh -G` |
| bb → the fleet | `ssh <any fleet address>` from bb resolves `leif`; the `.30` gap is closed |
| Weekly fleet verify | `no.justresults.vm-verify`, Mondays 05:30, proved by a real run |
| Watchdog | **all clear, 37 checks, 0 problems** |
| Preflight | **ALL PASS, 20/20** |
| claude-config | bb, bb-laptop and the golden checkout all at `2fa2e2d` |
| `make check` | 90 checks across eight suites, green on macOS and on Ubuntu |

Last full run, through the production wrapper rather than the playbook directly, so the scheduled
path itself was exercised: `rc=0`, `10 hosts, 0 failed`, `changed=0 unreachable=0` on every host,
status file `OK 2026-08-16 21:40 · 10 hosts, 0 failed`.

### What this rollout actually cost, and what it found

One `blockinfile` task. Everything else on this page is a defect that was already there and that
nothing was looking for:

- **`ssh 192.0.2.15` from any VM offered a user bb does not have** — the task itself.
- **`ssh 192.0.2.30` from bb did the same in reverse**, and read as a key problem for long enough
  that a key was shared over it. It was a missing three-line block.
- **The weekly verify had never been installed.** The crontab line in the README was documentation
  of an intention; `crontab -l` on bb said `no crontab for leifnaess`.
- **The authoring-host guard named a machine nobody had edited in weeks**, so preflight reported ALL
  PASS while the machine being typed on held 2098 lines in no commit at all.
- **`preflight-negative-tests.sh` ran nowhere** — no target, no workflow. Wiring it in found two of
  its own eight cases already broken.
- **bb-laptop was the only machine without `ci_block`**, so its `[ci]` pre-push gate had been a
  silent no-op.

Two of those were found by *running* the thing rather than reading it, and both were mine: a probe
that baked the control node's `$HOME` into a command sent to a host with a different home, and a
`stat -f` that does not fail cleanly on GNU — it half-succeeds, which let a filesystem description
reach an arithmetic expression. Both are now pinned by tests.

### Standing decisions, not loose ends

- **GitHub is canonical; no machine is.** bb orchestrates and is therefore deliberately *not* the
  source of truth.
- **`settings.json` stays dirty on every machine**, by design, and is exempt everywhere.
- **`skills/graphify/` and `skills/jmux-control/` are bb-local and unbacked** — ignored in
  `claude-config` rather than deployed to ten hosts that have neither binary. If either ever
  matters, it wants its own repo.
- **The watchdog is the estate's single point of observation, and it runs on bb.** Accepted for now;
  named here so it is a decision rather than an oversight.
