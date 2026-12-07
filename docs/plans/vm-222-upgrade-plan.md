# vm-222 (.22, `vbtpro.home`) upgrade plan: OS, Python, Node, trade-flow libraries

Drafted 2026-12-07. Status: **awaiting approval**. One host, prod (2xx): reboots are Leif's, never
unattended.

## Facts, measured 2026-12-07 ~10:00 CET

| Item | Value | Command |
| --- | --- | --- |
| OS | Ubuntu 24.04.5 LTS, kernel 6.8.0-138, up 13 weeks, **restart required** | `lsb_release -ds; uname -r; cat /var/run/reboot-required` |
| Release upgrade | none offered (`Prompt=lts`) | `do-release-upgrade -c` |
| apt pending | 11: kernel meta + headers, nftables, 3 r-cran | `apt list --upgradable` |
| Root disk | `/dev/sda1` 58G, **93% used, 4.5G free** | `findmnt`, `df -h /` |
| Biggest on root | uv cache 13G, `/var/lib/postgresql` 7.9G, `~/.cache` (other) 5G, `~/projects` 6.1G, `/var/log` 1.5G | `du -xsh` |
| Data disk | `/mnt/sdb` 491G, 335G free; `/mnt/data/lake -> /mnt/sdb/data/lake` | `findmnt`, `ls -la /mnt/data` |
| uv | 0.8.22, standalone in `~/.local/bin` | `uv --version` |
| Python | system 3.12.3 (apt); uv-managed 3.13.2 and 3.12.9 | `uv python list --only-installed` |
| trade-flow | `.python-version` 3.13; CI pins `python-version: "3.13"` and floats to the latest patch | `.github/workflows/ci.yml:65` |
| trade-flow lock | last changed 2026-10-14 (#206); 33 direct deps outdated, 9 across a major | `uv tree --outdated --depth 1 --frozen` |
| Node | 18.19.1 from Ubuntu's `nodejs`; CI uses 24 (`ci.yml:78`) | `node --version`, `apt-cache policy nodejs` |
| Running | postgresql@16-main, redis-server, IB Gateway 1050 (IBC, started by `trade-flow/ibgateway_simple_launcher.sh`), user units `tradeflow-recon`, `jupyter-lab`; linger on | `systemctl`, `pgrep` |
| Timers | `tradeflow-lake-refresh` Mon..Fri 23:00; `yolo-daily` 09:05 UTC (10:05 CET); cron `claude update` every 6 h | `systemctl --user list-timers`, `crontab -l` |
| Other venvs | equity-bond-flow(-effects), jev-case, modern-statarb, yolo | `ls -d ~/projects/*/.venv` |

**Window:** a weekday between 10:30 and 22:00 CET, or the weekend. Not across 23:00 Mon-Fri (lake
refresh) or 10:05 CET (yolo-daily).

## Decision for Leif: no Ubuntu release upgrade now

24.04 is supported to 2029 and `do-release-upgrade -c` offers no new LTS today. "Old Ubuntu" on
.22 is therefore 13 weeks of un-rebooted kernel and 11 packages, not the release. A 24.04 -> 26.04
upgrade on this host is rebuild-class work (system Python 3.12 -> 3.14, PostgreSQL 16 -> a new
major, R and CRAN apt repo) and belongs in its own plan. This plan does not do it.

## Phase 0: preconditions and space (no service impact)

On bb:

```bash
cd ~/projects/claude-vm-standard && ansible/scripts/preflight.sh      # PASS/FAIL table; stop on FAIL
cd ansible && ansible-inventory --graph | grep -n vm-222               # confirm vm-222 = <lan>.22
```

On .22:

```bash
rm -rf ~/scratch/fm* ~/scratch/pa-*                       # fake-model scratch, 27M
~/.local/bin/uv cache prune                               # unreferenced entries only
sudo apt-get clean
sudo journalctl --vacuum-size=300M
df -h /                                                   # target: >= 15G free
```

Snapshot, on the PVE node (.11), as the rollback for phases 1-3:

```bash
qm snapshot 222 pre-upgrade-20261207 --description "before OS/Python/Node upgrade"
qm listsnapshot 222
```

- **Verify:** `df -h /` shows >= 15G free; `qm listsnapshot 222` lists the snapshot.
- **Rollback:** none needed; cache and logs regenerate.
- **UNVERIFIED:** that VM 222's disks sit on snapshot-capable storage (both `sda` and `sdb`). If
  not, the rollback is the latest vzdump on TrueNAS (.108): check its date first, and take a fresh
  `pg_dump` of the trade-flow database to `/mnt/sdb` before phase 1.

## Phase 1: OS patches and reboot

On bb:

```bash
cd ~/projects/claude-vm-standard/ansible
ansible-playbook update.yml --limit vm-222                # patches; prod is reported, not rebooted
```

On .22, by Leif, inside the window:

```bash
systemctl --user stop tradeflow-recon                     # stop writers before the reboot
sudo reboot
```

After it is back:

```bash
uname -r                                                  # new kernel
systemctl is-active postgresql@16-main redis-server
XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user list-timers --no-pager
XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user is-active tradeflow-recon jupyter-lab
pgrep -af ibgateway
```

On bb: `ansible-playbook verify.yml --limit vm-222` and expect `failed=0`.

- **Verify:** all of the above active, both timers scheduled, IB Gateway logged in.
- **Rollback:** boot the previous kernel from GRUB; or `qm rollback 222 pre-upgrade-20261207`.
- **UNVERIFIED:** whether anything starts IB Gateway at boot. It runs from a launcher script, not a
  unit seen in this survey. Assume a manual
  `~/projects/trade-flow/ibgateway_simple_launcher.sh start`, and IBKR 2FA, before 23:00.

## Phase 2: uv and Python 3.13 patch level

On .22:

```bash
~/.local/bin/uv self update
~/.local/bin/uv python install 3.13                       # latest 3.13; CI already runs it
~/.local/bin/uv python list --only-installed
cd ~/projects/trade-flow && rm -rf .venv && ~/.local/bin/uv sync --frozen
~/.local/bin/uv run --frozen python -V
make check-fast
```

For each other venv: rebuild it the same way only if its interpreter is the old 3.13.2
(`readlink -f .venv/bin/python`), then run that repo's gate.

- **Verify:** `python -V` in the trade-flow venv equals CI's patch level; `make check-fast` exits 0.
- **Rollback:** `uv python install 3.13.2` and `rm -rf .venv && uv sync --frozen --python 3.13.2`.
  The lock is unchanged in this phase, so the libraries are identical.
- **Then:** `uv python uninstall 3.13.2` once no venv points at it.
- **UNVERIFIED:** which interpreter `jupyter-lab` ("shared vbt environment") uses. Check
  `systemctl --user cat jupyter-lab` before removing 3.13.2.

## Phase 3: Node 24

On .22:

```bash
sudo apt-get remove -y npm                                # Ubuntu's npm conflicts with NodeSource's nodejs
curl -fsSL https://deb.nodesource.com/setup_24.x -o /tmp/nodesource_setup.sh
less /tmp/nodesource_setup.sh                             # read before running it
sudo bash /tmp/nodesource_setup.sh && sudo apt-get install -y nodejs
node --version; npm --version
cd ~/projects/trade-flow/frontend && rm -rf node_modules && npm ci && npm run check
```

- **Verify:** `node --version` is v24; the frontend check passes. `npm ci` now installs the
  `@rolldown/binding-linux-x64-gnu` binding itself (it skipped it on Node 18).
- **Rollback:** `sudo rm /etc/apt/sources.list.d/nodesource.*`,
  `sudo apt-get install --allow-downgrades nodejs=18.19.1+dfsg-6ubuntu5 npm`.
- **UNVERIFIED:** how `claude` is installed on .22 (the 6-hourly `claude update`). If it is an npm
  global under the system Node, reinstall it after this phase. Check `readlink -f $(which claude)`
  first.

## Phase 4: trade-flow libraries (through PRs, not on the host)

The libraries are set by `uv.lock`. They change by PR and CI, then reach .22 with
`git pull && uv sync --frozen`. One PR per step, each one green in CI and merged before the next:

1. **Minors and patches.** Cap the majors temporarily in `pyproject.toml` under
   `[tool.uv] constraint-dependencies` (`pandas<3`, `polars<2`, `plotly<7`, `ib-async<3`,
   `python-dateutil<3`, `redis<8`, `websockets<17`, `mysql-connector-python<10`, `ipykernel<7`),
   then `uv lock --upgrade` and run `make check`. This also takes pyarrow 24 -> 26 and numpy
   2.3 -> 2.5.
2. **ib-async 2 -> 3.** The IBKR path (downloads, recon, orders). Alone, with a paper-account
   check of downloads and reconciliation before merge.
3. **pandas 2 -> 3.** Copy-on-write and the string dtype become the default. Alone; this one will
   need code changes.
4. **The rest of the majors**, together or one at a time as the gate decides: polars, plotly,
   dateutil, redis, websockets, mysql-connector, ipykernel. Remove each cap as it lands.

Every PR also runs the fake-model test in CI. Its abort/hang rate before the upgrade is the
baseline from this session (about 1 in 1000 `run` subprocesses on .22). That is a measurement to
note, not a gate.

- **Verify per PR:** CI `make check` green; on .22 after merge, `git pull --ff-only &&
  uv sync --frozen && make check-fast`; the next 23:00 lake refresh exits 0.
- **Rollback per PR:** `git revert` the squash commit, then `uv sync --frozen` on .22.
- **Out of scope:** the locks of yolo, modern-statarb, equity-bond-flow and jev-case. Each gets
  its own pass if wanted; yolo-daily runs on this host at 10:05 CET.

## Order and time

Phase 0 and phases 1-3 fit one session in the window, about 1 h including the reboot. Phase 4 is
one PR at a time over days: step 1 is mechanical; steps 2 and 3 are real work.
