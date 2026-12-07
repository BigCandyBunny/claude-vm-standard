# VM consolidation: separation of concerns across the estate

Drafted 2026-12-07. Status: **Leif's decisions recorded 2026-12-07 (section 4); three open points
remain (4.2)**.
Supersedes the host phases of `vm-222-upgrade-plan.md` where they overlap; its phase 4 (trade-flow
libraries through PRs) stands.

## 1. How this was measured

All read-only, 2026-12-07 10:00-11:00 CET, after `ansible/scripts/preflight.sh` (22/22 PASS):

- Proxmox API (`/nodes/pve/{qemu,lxc}`, each guest's `/config`, `/storage`, `/cluster/backup`,
  `proxmox_backup` content). Scripts: `pve_survey.py` and an inline backup query (scratch).
- On each of the 9 fleet VMs over ssh: running system and user units, timers, crontab, docker
  containers, non-loopback listening ports, mounts and fill, largest directories, git checkouts
  with remote and last commit. Script `vm_survey.sh`, raw output `vm_survey.out` (scratch).
- Nautilus: `grep -i nautilus` over every `pyproject.toml` under `~/projects` and `~/envs`, docker
  on all 9 VMs, and `gh search code nautilus_trader --owner BigCandyBunny`. **No hits anywhere.**
  Nautilus is planned, not deployed. Leif plans to run
  [nautilus_trader](https://github.com/nautechsystems/nautilus_trader) alongside IBKR (2026-12-07).

Not surveyed: inside 326 (omarchy) and 327 (win), which are outside the inventory.

## 2. Current state

### 2.1 The PVE node and its storage

One node, `pve`: 80 threads, 378G RAM (175G used, ZFS ARC included).

| Pool | Type | Size | Used | Free | Holds |
| --- | --- | --- | --- | --- | --- |
| fast10 | zfspool (ssd) | 721G | 399G | 322G | roots of 222, 224, 225, 326, 327; 428's 60G scratch disk |
| local-lvm | lvmthin | 794G | 199G | 595G | roots of 229, 230, 420, 421, 423, 428; template 8003 |
| tank10 | zfspool | 7296G | 914G | 6382G | 222 lake disk (500G), 224 data (200G), 428 data (200G) |
| proxmox_backup | nfs (TrueNAS) | 5059G | 4243G | 816G | daily vzdump, all guests |

**There is no storage shortage on the node.** The fill problems are undersized *root disks*:
.22 root 60G at 92% (4.5G free), .24 root 24G at 80% (3.3G free), .28 root 64G at 74%. Meanwhile
.28's own fast10 disk is 5% used and its tank10 disk 0%. The fix is to grow roots, not to move
pools (section 5, phase 1). Which physical media back `local-lvm` is **UNVERIFIED**.

**Backups:** one job, all guests, daily 21:00, snapshot mode, keep 4 daily / 3 weekly / 1
monthly. It includes the tank10 disks, so **the lake is backed up** (VM 222: 8 backups, 1016G).
The backup share is 84% full, and **about 1.8T of it belongs to 31 VMIDs that no longer exist**
(100-112, 200-205, 221, 226, 300, 400-403, 425, 431, 5000, 8000-8002; latest mostly 2026-05-04).
A job's prune only touches guests it still includes, so these are never pruned. The stopped
Windows VM 327 is also backed up every night (153G held).

### 2.2 Every guest, what it actually runs

| VMID | Name | Tier by number | What runs there (measured) | Dev work there | Verdict |
| --- | --- | --- | --- | --- | --- |
| 222 | vbtpro | prod | PostgreSQL 16 (`tradeflow`), the lake (126G), Redis, IB Gateway + IBC, noVNC, `tradeflow-recon`, `tradeflow-lake-refresh` timer, trade-flow backend `:8100` and **Vite dev server `:5173`**, `yolo-daily` (paper + testnet trading), RStudio `:8787`, JupyterLab (`~/envs/vbt`) | **16 repos**, 4 with **no remote** (`preAgent-research`, `rwagent-research{,-ii,-iii}`), Claude sessions, gate runs, this session's stress loops | prod and dev fully mixed |
| 224 | jesse | prod | Jesse in docker (+ its postgres 14, redis 6), *and* a host PostgreSQL 16 `jesse_db` on `/mnt/data` | none | clean purpose, but **under evaluation, not production** (Leif, 2026-12-07); Ubuntu 24.04.3 (behind), two Postgres for one app |
| 225 | ai | prod | Hermes gateway, dashboard, cockpit shim; ollama; pgvector (docker); host PostgreSQL 16 | `doc-read` (8G), `crawl4ai`, `generic-docs-crawler` clones | mostly prod; dev repos ride along |
| 229 | prod | prod | Coolify (+ its db, redis, traefik), Plausible (+ postgres, clickhouse), cloudflared | none | clean, and already a multi-app host |
| 230 | n8n | prod | n8n main + worker, postgres, redis | none | clean; one app per VM |
| 326 | omarchy | sandbox | a desktop Linux, running 91 days | not surveyed | experiment left running |
| 327 | win | sandbox (described `prod-os-win300`) | stopped | — | backed up nightly while stopped |
| 420 | web | dev | the AIS-OS cockpit (Svelte SPA) served on `:443` **on the tailnet only** (`tailscale serve`); `cockpit-tunnel` is autossh `-L 8765` to bb's status endpoint; Hermes feeds it through `hermes-cockpit-shim` on 225 | `jrc-web`, `ais-os-cockpit` | a private production service on a dev box |
| 421 | aiec | dev | predictive-failure-agent (uvicorn) + Caddy on `:80/:443` | `predictive-failure-agent` | a deployed app on a dev box |
| 423 | fin | dev | JupyterLab | `log-opt`, last commit 2026-10-13 | idle for 8 weeks |
| 428 | dvlp | dev | **AIOS in production** (app, celery worker + beat, postgres 17, redis; the Telegram funnel), **`docread-postgres` + `docread-redis`**, which belong to the compose project **knowledge-scout** (`~/projects/knowledge-scout`), not to doc-read; nightly AIOS backup | `aios`, `agent-value`, `agentic_guardrails`, `ops-pred`, `homepage-app` | prod services on a host that reboots automatically |

Guest resource use is low everywhere: 0-7G RAM used per VM against 8-32G allocated.

### 2.3 What is wrong, in four findings

1. **The number does not say what the host does.** 2xx hosts carry development (222, 225); 4xx
   hosts carry production (428 runs AIOS, 421 serves an app, 420 a tunnel). Proxmox descriptions
   are stale clones (`temp-nfs-ubuntu206` on 420 and 421, `prod-app-vbt201` on 222,
   `prod-os-win300` on a sandbox). The fleet rule "4xx reboots automatically" therefore reboots
   production AIOS, and "2xx is never touched" protects research checkouts.
2. **.22 is the estate's single biggest risk.** Live trading state (PostgreSQL, the lake, IBKR,
   recon, yolo's testnet orders) shares a 60G root disk, CPU and Python environments with 16
   research repos and every experiment. Four of those repos exist only on .22.
3. **One app per VM where a platform already exists.** 229 runs Coolify, built to host many docker
   apps, yet n8n has its own VM (230), and AIOS (428) and predictive-failure-agent (421) run as
   hand-made docker stacks on dev hosts.
4. **Things nobody decided to keep.** 423 idle 8 weeks; 326 running 91 days; 327 stopped but
   backed up nightly; 1.8T of backups for 31 deleted VMs.

Each fleet VM costs the same administration whatever it does: monthly patching, weekly verify,
the watchdog, the Claude standard deploy, a Claude login, a GitHub key.

## 3. Target: three roles, five fleet VMs

### 3.1 The rule each number carries

| Series | Role | Rules |
| --- | --- | --- |
| **2xx** | **Production**: something depends on it running unattended | Code arrives only as a deployed checkout of a pushed `main` (yolo-daily's `ExecStartPre` already enforces this). No research repos, no notebooks, no Claude editing code. Reboot by hand. Backed up. |
| **4xx** | **Development**: code is written and tested here | Rebuildable from GitHub plus a data import. Nothing else depends on it. Reboots automatically. Never the only copy of anything. |
| **3xx** | **Sandbox**: experiments | Outside the fleet standard and the inventory. No production data. Not backed up by default (`backup=0`). Stopped when idle; deleted unless promoted to 2xx or 4xx. |

VMID last two digits stay the IP's last octet. **No renumbering**: the subnet move has just been
done, and every address change ripples through ssh configs, herdr and the watchdog.

### 3.2 Target map

| VM | Role | Runs | Comes from |
| --- | --- | --- | --- |
| **222 trading, IBKR** | prod | PostgreSQL + lake (permanent home), IB Gateway + noVNC, trade-flow (recon, lake refresh, backend, *built* frontend), yolo-daily, Nautilus on the same gateway when a stable release lands | 222 minus all dev |
| **224 trading, crypto** | prod | Jesse (docker) | 224 as it is, cleaned up (4.2) |
| **225 ai** | prod | Hermes, ollama, pgvector, the AIS-OS cockpit (tailnet only, next to its Hermes shim) | 225 minus dev clones; cockpit from 420 |
| **229 services** | prod | Coolify: Plausible, n8n, AIOS, predictive-failure-agent | 229 + 230 + AIOS from 428 + 421 |
| **428 dev** | dev | every repo, VectorBT.PRO env, JupyterLab, RStudio, Claude sessions, Jesse strategy development, the lake *copy* on its tank10 disk (imported on demand, `backup=0`) | 428 minus AIOS; repos from 222, 225, 420, 421, 423 |
| 327 | sandbox | the one sandbox: stopped, `backup=0` | — |

Retired after migration: **230, 420, 421, 423**; **326 deleted**. That's 9 fleet VMs down to 5, and
11 guests down to 6.

**The one real cost:** a bigger blast radius per host. A 229 outage takes n8n, AIOS, Plausible and
the demo down together. Trading is split on purpose (decision 2): maintenance or a fault on the
IBKR host does not stop crypto, and the reverse. On one PVE node the node
is already the shared point of failure, so separate VMs bought isolation of maintenance and
software conflicts, not availability. Inside a VM, docker (Coolify) keeps the software
apart.

## 4. Decisions

### 4.1 Taken by Leif, 2026-12-07

1. **The three-role rule** in 3.1 is the fleet's definition. It goes into `~/.claude/CLAUDE.md`'s
   fleet table and this repo's README (phase 5).
2. **Two trading VMs.** IBKR, Nautilus and Jesse on one VM would let a shutdown for any one stop all
   three. 222 trades through IBKR (trade-flow now; Nautilus once a stable release lands, soon);
   224 stays as the crypto host for Jesse, which is where Jesse is strongest.
3. **doc-read retires to backup.** It predates GitHub-based development; CatalyzeAI grew from it but
   no longer links to it.
4. **The cockpit is ais-os-cockpit**, with its data repo AIS-OS, and Hermes can query AIS-OS. It is
   production (Leif uses it), served on the tailnet only, so it moves to 225 beside Hermes's cockpit
   shim rather than onto Coolify.
5. **One sandbox: keep 327, delete 326.**
6. **Delete the orphaned backups.**

### 4.2 Open points, found while recording the above

1. **knowledge-scout on 428 may be the only copy.** The `docread-*` containers belong to it. Its
   checkout (2.2G, last commit 2026-03-23, 2 modified files) points at
   `BigCandyBunny/knowledge-scout`, which `git ls-remote` answers "Repository not found" and
   `gh repo list` does not list. Push it somewhere, archive it, or delete it: Leif's call, and
   nothing on 428 is removed until then.
2. **Nautilus and trade-flow share one IB Gateway on 222**, each with its own API client id, since
   IBKR allows one login per username (error 162 otherwise). **UNVERIFIED:** that Nautilus's IB
   adapter can attach to an existing gateway rather than launch its own. Check its docs before
   Nautilus is deployed. Leif checks the adapter; the option he is weighing is one IBC-managed gateway
   serving both (2026-12-07).
3. **224 cleanup.** Two PostgreSQL instances serve one app (host 16 `jesse_db` on `/mnt/data`, and
   docker `postgres:14`): find which Jesse uses, retire the other. Also: whether `jesse run` trades
   live, paper or not at all, and how Jesse handles look-ahead bias, before real money goes on it.

## 5. Phases

Each phase leaves the estate working. A retired VM is **stopped, not destroyed, for 14 days**, so
its rollback is `qm start <vmid>` plus restoring the moved service's DNS or port.

### Phase 1: space and backups (no service change)

| Step | Where | Command | Verify | Rollback |
| --- | --- | --- | --- | --- |
| Grow .22 root 60G -> 120G | pve, then .22 | `qm resize 222 scsi0 +60G`; on .22 `sudo growpart /dev/sda 1 && sudo resize2fs /dev/sda1` | `df -h /` ~ 64G free | none needed (growing only); vzdump |
| Grow .24 root 24G -> 48G | pve, .24 | same with `224 scsi0 +24G` | `df -h /` | as above |
| .28: uv cache to its fast10 disk | .28 | `UV_CACHE_DIR=/mnt/fast10/uv-cache` in `~/.zshenv`, `uv cache clean` on the old one | `du -sh ~/.cache/uv` ~ 0 | unset the variable |
| Stop backing up 327 | pve | per-disk `backup=0` on 327, or exclude 327 from the job | next 21:00 run skips it | revert the flag |
| Delete 326 (omarchy) | pve | `qm shutdown 326 && qm destroy 326 --purge`; its backups go with the orphans below | `qm list` has no 326 | its latest vzdump, until the orphan deletion |
| Retire doc-read | .25, bb | tarball of `~/projects/doc-read` without `.venv` (keeps the untracked `documents/`) to the archive share; `gh repo archive BigCandyBunny/doc-read`; then remove the checkout | tarball lists; `gh repo view` shows archived; ~8G freed on .25 | `gh repo unarchive`; untar |
| Delete orphaned backups | pve | `pvesm free proxmox_backup:backup/<file>` per file, list printed and approved first | `pvesm status` free ~ 2.6T | **none: irreversible** |

**UNVERIFIED:** the partition layout on .22 and .24 (`lsblk` before `growpart`; the root may not be
the last partition), and which TrueNAS share takes archive tarballs.

### Phase 2: make 428 the one development host

1. Resize 428: 2 -> 8 cores (`qm set 428 --cores 8`), keep 32G; reboot.
2. Move AIOS **off** 428 first (phase 4, step 2), so the dev host reboots freely.
3. Clone every repo from GitHub onto 428. **rsync** the four remote-less dirs from .22
   (`preAgent-research`, `rwagent-research{,-ii,-iii}`), then give each a GitHub remote so .22
   stops being their only copy.
4. Rebuild `~/envs/vbt` (VectorBT.PRO, over the CI key route in `house/ci.md`), JupyterLab,
   RStudio.
5. Lake import, run on 428 by hand when data is needed:
   `rsync -a --delete leif@<lan>.22:/mnt/sdb/data/lake/ /mnt/tank10/lake/` and
   `pg_dump -Fc` on .22 restored into a local PostgreSQL. A script in trade-flow, with a test.
   Set `backup=0` on 428's tank10 disk: it holds a copy.
6. **Verify:** each repo's gate passes on 428; a backtest reads `/mnt/tank10/lake`.
7. **Rollback:** nothing on .22 has been removed yet.

### Phase 3: strip 222 to trading production

Only after phase 2 has run for a week of real work:

1. Archive and remove research repos, `~/envs/vbt`, JupyterLab and RStudio units from .22
   (a tarball to `/mnt/sdb/archive` first).
2. trade-flow on .22 becomes a deploy checkout: `main` only, the built frontend served instead of
   `vite :5173`.
3. Run the `vm-222-upgrade-plan.md` phases 1-3 here: on a production-only host they are smaller.
4. **Verify:** recon, lake refresh, yolo-daily and IB Gateway green for 5 trading days; the
   watchdog's trade-flow checks pass.
5. **Rollback:** restore the tarball.

### Phase 4: services onto Coolify (229), the cockpit onto 225

One at a time, each verified before the next, the old VM stopped 14 days and then destroyed:

1. n8n (230): export workflows and credentials, deploy n8n in Coolify, re-point webhooks.
2. AIOS (428): its compose stack into Coolify, the postgres 17 restored from its nightly dump,
   the Telegram webhook re-pointed, and the `aios-backup-pull` launchd job on bb re-targeted.
3. predictive-failure-agent (421).
4. The AIS-OS cockpit to 225: its built `dist/`, the `cockpit-tunnel` unit (autossh to bb), and
   `tailscale serve` on 225. Then 420 stops; `jrc-web` and `ais-os-cockpit` development moves to 428.

**Verify per service:** its health endpoint through Coolify's proxy, and one real use (a workflow
run, a Telegram message, a page view in Plausible, the cockpit showing bb's status over the tailnet).

### Phase 5: make the estate say what it is

1. Proxmox descriptions rewritten to the role (`prod-trading-ibkr`, `prod-trading-crypto`,
   `prod-ai`, `prod-services`, `dev`, `sandbox-win`).
2. `claude_vms` tag only on 222, 224, 225, 229, 428; inventory then resolves 5 hosts.
3. **The host floor:** `FLEET_MIN_HOSTS` defaults to 5 (`deploy-claude-standard.yml:22`), and the
   deploy and `monthly-update.sh` refuse fewer. Five hosts sits exactly on it, which still works,
   but the floor then no longer has headroom: decide in the same change whether 5 stays right.
4. Update the fleet table in `~/.claude/CLAUDE.md` (claude-config), this README, the
   estate watchdog's host list, herdr machines and `~/.ssh/config`.
5. **Verify:** `make check`, `ansible-playbook verify.yml` `failed=0`, preflight shows 5 hosts.

### Phase 6: size each VM to its role (after the migration)

Asked by Leif, 2026-12-07. The host is an HPE ML350 Gen10 (80 threads, 378G RAM; pools in 2.1),
and today's allocations are habit, not need: 2-10 vCPUs and 8-32G per VM, with 0-7G RAM actually
used. Once the five fleet VMs carry their final roles:

1. Measure a representative week per VM: CPU (`pvesh get /nodes/pve/qemu/<id>/rrddata
   --timeframe week`), RAM in use and ARC pressure on the node, disk fill and growth, IO wait.
2. Size from the measurement and the role: the dev host (428) and the IBKR trading host (222) get
   the cores (VectorBT.PRO, backtests, the nightly lake build); services and Hermes get what they
   use plus headroom. Sockets: one socket with N cores unless NUMA says otherwise; the current
   2-socket layouts (e.g. 428) are accidental.
3. Storage: roots on fast10, bulk data on tank10, nothing on `local-lvm` without a reason (its
   media are still UNVERIFIED).
4. Write the result into this plan as a table: VM, vCPU, sockets, RAM, disks, and the measurement
   behind each.

## 7. Progress log

**Phase 1, done 2026-12-07.** .22 root 60 -> 120G (63G free), .24 root 24 -> 48G (33G free); .28's
stale `~/.cache/uv` cleared (10.6GiB, root 14G -> 21G free; `UV_CACHE_DIR` was already
`/mnt/fast10/uv-cache`); 327 excluded from the backup job; 326 destroyed (`--purge`); doc-read
archived (`proxmox_backup/archive/doc-read-vm225-2026-12-07.tar.gz`, 154M; GitHub repo archived;
checkout removed from .25); 175 backup files deleted (168 orphans across 33 VMIDs + 7 older 327
backups, ~2.0T): backup share 84% -> 45%, 2.8T free. To confirm: tonight's 21:00 run skips 327.

**Phase 2, in progress 2026-12-07.**

- 428 resized to 8 vCPU (`cores 4 x sockets 2`) and root 64 -> 160G (106G free after copies);
  rebooted; AIOS containers came back (`unless-stopped`), `/health` 200.
- Copied by tar stream through bb (no host-to-host ssh keys exist), `.venv`/`node_modules`/caches
  excluded, sources untouched: from .22 19 dirs (claude-config, claude-vm-standard,
  equity-bond-flow, equity-bond-flow-effects, hermes-scripts, jev-case, modern-statarb,
  preAgent-research, quant-rsrch, robot-wealth, rw-modern-statarb, rwagent, rwagent-research{,-ii,
  -iii}, trade-flow, various, working-groups, yolo) and `~/envs/vbt`; from .20 ais-os-cockpit;
  from .21 predictive-failure-agent; from .23 log-opt and quickstart. Git state on 428 matches each
  source exactly (modified files, stashes, unpushed branches). Skipped: .22's homepage-app and
  .20's jrc-web (same repo, already on 428), noVNC, .25's third-party crawl4ai and
  generic-docs-crawler.
- `~/envs/vbt` rebuilt from its lock (vbt 2026.10.5, pandas 3.0.6, Python 3.13.12); JupyterLab
  user unit installed, active on 127.0.0.1:8888; linger enabled on 428.
- Gates on 428: trade-flow `make check-fast` rc=0; `make check` rc=0 for equity-bond-flow (122),
  equity-bond-flow-effects (93), jev-case (395), log-opt (49), modern-statarb (511), yolo (713).
  yolo first failed 4 tests by one ULP against R (1.7e-18): 428 ran `cpu: x86-64-v2-AES` (no AVX2,
  FMA, AVX-512) while 222/224/225 run `cpu: host`. 428 set to `cpu: host`, rebooted, yolo green.
  The other x86-64-v2-AES VMs (229, 230, 420, 421, 423) are for phase 6.
- Leif's answers (2026-12-07): the remote-less research repos go to **RWLab**; **RStudio** is needed
  on the dev host (research in R, then ported to Python/Rust); **no PostgreSQL on 428**: research
  reads the lake, and the nightly PostgreSQL update stays on the trading host.
- RWLab: `RWLab/preAgent-research`, `rwagent-research`, `-ii`, `-iii` created private (history scanned
  for secrets first: none); remotes set on 428. Push pending: the guard refuses a push into a
  remote-host repo, so Leif runs `ssh leif@<lan>.28 bash push-rwlab.sh`.
- R 4.6.2 (CRAN `noble-cran40`), the same 132 r2u packages as .22 (from r2u **noble**; .22's
  `cranapt.list` points at **jammy** on a noble host), RStudio Server 2024.12.1+563 (as .22), and
  .22's user library (155 packages load; `ragg` replaced by the r2u build). `:8787` answers.
- Lake copy: a new 300G tank10 disk `scsi3` with `backup=0`, ext4 at `/mnt/lake` (fstab by UUID).
  Not on `scsi2`: that disk holds AIOS's PostgreSQL, and `backup=0` there would drop AIOS from the
  nightly backup. Read-only access pending: adding 428's key to .22's `authorized_keys`
  (`restrict,command="rrsync -ro /mnt/sdb/data/lake/"`) was refused to Claude by the permission
  classifier; Leif runs the prepared script. Done by Leif 2026-12-07: read lists the lake, write and shell are
  refused by rrsync.
- Lake copy done: only the **current generation** (the lake is 126G, but 124G of it is 74 `min5`
  and 2.2G of it 62 `daily` generations, none pruned; current `daily` 39M, `min5` 2.2G,
  `adjustments` 265M). 149/149/149 parquet files match .22; AAPL reads with a UTC index and
  `price_basis=adjusted`, last bar 2026-12-04. Refresh on 428 (rrsync refuses `-L`; the trailing
  slash follows the link on .22's side):

  ```bash
  E="ssh -i ~/.ssh/lake_ro -o BatchMode=yes"
  rsync -a --delete -e "$E" leif@<lan>.22:adjustments /mnt/lake/
  rsync -a --delete -e "$E" leif@<lan>.22:daily/ /mnt/lake/daily/
  rsync -a --delete -e "$E" leif@<lan>.22:min5/  /mnt/lake/min5/
  ```

  **Retention finding:** about 122G of .22's lake disk is superseded generations. Pruning them is a
  trade-flow decision, and part of the deferred disk-retention work.
- The 6 non-git dirs (quant-rsrch, robot-wealth with nested repos, rw-modern-statarb, rwagent,
  various, quickstart) live on 428 under `~/projects/RWLab/` (889M), local only, as Leif decided
  2026-12-07. Also moved there, same day: the RWLab GitHub repos (preAgent-research,
  rwagent-research{,-ii,-iii}, working-groups) and `rw`. All 12 RWLab items now sit in
  `~/projects/RWLab/` on 428.
- **RWLab is development work and lives on 428 only** (Leif, 2026-12-07). The originals on .22 and
  .23 are left in place until phase 3 strips .22 and .23 is retired; neither keeps a copy.

**Open, needs Leif:**

1. Work only on .22 that isn't on GitHub: trade-flow local branches `docs/shipgh-opens-prs` and
   `archive/2026-10-23-external-seam`; uncommitted edits in yolo, modern-statarb (+1 stash),
   equity-bond-flow-effects. They are now on 428 as well; phase 3's tarball keeps .22's copy.
2. **n8n (230) retired, not migrated** (Leif, 2026-12-07). Done the same day: workflows and
   credentials exported (`n8n export:*`, 3 + 3), `pg_dump -Fc`, and `n8n-launchpad` plus the n8n
   volume tarred to `proxmox_backup/archive/n8n-vm230-2026-12-07.tar.gz` (4.7M, 29 entries,
   sha256 `eca0dd6a89ddfd41` on both ends). Compose stack stopped, `qm shutdown 230`, tag
   `claude_vms` removed (inventory: 8 claude_vms). **Destroy on or after 2026-12-21:**
   `qm destroy 230 --purge`, then remove the `n8n` entry from proxmox-estate `vms.tf`. Until then
   tofu sees tag drift on 230 (it derives `claude_vms` from `claude_vm = true`). Rollback:
   `qm set 230 --tags claude_vms;tofu && qm start 230`, then `docker compose up -d`.
   Survey that led to it:
   n8n 2.12.3 in queue mode (main, worker, postgres 16, redis) from `~/projects/n8n-launchpad`,
   not a git repo. 3 workflows (`My workflow` and two copies of `Hacker News Daily to Google
   Sheets`), **0 active**, 3 credentials, 0 executions kept, DB 11 MB. Nothing created or changed
   since 2026-03-22. `WEBHOOK_URL=http://localhost:5678/`, no tunnel unit, so nothing outside can
   call it. Recommended: retire to backup like doc-read (tarball of `n8n-launchpad` with its `.env`,
   which holds `N8N_ENCRYPTION_KEY`, plus a `pg_dump` and the n8n volume), stop 230 for 14 days,
   then destroy. If n8n is wanted later, it is a Coolify one-click service on 229.
3. **AIOS (428 -> 229): done 2026-12-07, plain compose, approved by Leif.** Downtime 14:24-14:28 UTC.
   - Data: backup `aios-2026-12-07_1424.dump` verified by restore on 428; restored on 229 with
     row counts identical in all 11 tables; volumes and bind dirs matched by file count and bytes.
   - 229: `~/projects/aios` at `2fd2ac9`, untracked override `127.0.0.1:8010`; Tailscale
     `prod.tail426763.ts.net` (key expiry off); Funnel `:443` `/telegram` only, `:8443` tailnet-only,
     the design in AIS-OS `decisions/log.md` 2026-05-26. Webhook re-registered; Leif's message
     answered from 229 at 14:34. Cron `aios-backup.sh` 03:17 moved; status `OK`.
   - Consumers: bb pull (`~/backups/aios-mirror`, renamed from `aios-vm428`) OK; watchdog's AIOS
     section all ok, routing canary included; AIS-OS `.env` and Hermes `.env` repointed (backups
     `.env.bak.20261207-aios229`), Hermes gateway restarted by `systemctl --user`, HERMES_HOME intact;
     `aios.py ask` from bb and Hermes's `ask.py` both answered over `prod:8443`.
   - 428: `docker compose down`, the 10 `aios_*` volumes kept; **delete on or after 2026-12-21**
     (`docker volume rm $(docker volume ls -q | grep ^aios_)`). Rollback until then: `docker compose
     up -d` on 428, Funnel back on 428, webhook to `https://dvlp.tail426763.ts.net`.
   - **Found on the way:** my instruction `tailscale funnel --bg 8000` on 428 had made the whole app
     public for about 2 h (the agent API included); removed. The admin-console clean-up logged 428 out
     of Tailscale (its node had been renamed `prod`); Leif re-logged it in as `dvlp`, key expiry off.
     The login restored the old public Funnel; cleared with `tailscale funnel reset` (No serve config).
   - Watchdog problems not caused by this: `.22` nightly market data failed since 12-05; Hermes news
     digest state 68 h old. `.30` dropped from `CLAUDE_HOSTS` (n8n retired).

   The survey and plan as approved:

   **Live outage, found by the survey and not caused by the migration:** Tailscale on 428 has been
   logged out since **2026-12-01 04:09** (`journalctl -u tailscaled`: "node key has expired"), so
   the Funnel is gone (`tailscale serve status --json` = `{}`). Telegram's webhook still points at
   `https://dvlp.tail426763.ts.net/telegram/webhook` (`getWebhookInfo`), so the bot has been unable
   to receive messages for 6 days. The watchdog missed it: it checks `/health` on 127.0.0.1 only.
   Fix, in Leif's terminal: `ssh leif@<lan>.28`, then `sudo tailscale up` (opens a login URL) and
   `sudo tailscale funnel --bg 8000`; disable key expiry for `dvlp` in the Tailscale admin console.
   **Fixed 2026-12-07** (Leif ran `tailscale up --hostname=dvlp --operator=leif --ssh` and the
   Funnel): `BackendState` Running, Funnel on with `/` and `/telegram` -> :8000, public `/health`
   200 from bb, `getWebhookInfo` no error, `KeyExpiry` None.

   Facts (`docker inspect`, `du`, `psql` on 428):
   - Compose project `~/projects/aios` (GitHub `BigCandyBunny/aios`, main = origin, 6 untracked
     files): app, celery-worker, celery-beat (built locally from `build: .`), postgres:17,
     redis:7; `aios-caddy` sits behind `profiles: [caddy]` and does not run.
   - Data: DB 342 MB (`articles` 10,296 rows, `messages` 700, `briefings` 231); volumes
     `aios_documents` 359M, `aios_etl_context_hub` 75M, `aios_beat_schedule` 176K; bind mounts
     `data/` 373M, `credentials/`, `identity/`, `deploy/container.gitconfig`, and the
     `aios-context-deploy` key (pushes to `BigCandyBunny/aios-context`).
   - Telegram is webhook-only (`set_webhook` in `src/aios/services/telegram.py`, no polling path).
   - Host dependencies: cron `aios-backup.sh` 03:17 (dump + restore test); bb's
     `aios-backup-pull.sh` (`SRC_HOST` .28); `estate-watchdog.sh` (8 references to .28: container
     names, `127.0.0.1:8000/health`, the backup status file); AIS-OS `morning-briefing.sh` on bb
     reaches AIOS over the tailnet.
   - 229: 4 vCPU, 31G (24G cache), Coolify 4.7.10 + Plausible; **no Tailscale**; Coolify holds
     `0.0.0.0:8000`, which collides with `aios-app`'s `127.0.0.1:8000`.

   **Recommendation: plain `docker compose` on 229, not a Coolify resource.** Coolify would rename
   containers, relocate the untracked bind mounts under `/data/coolify/applications/<uuid>/`, and
   move secrets into its UI, and each of those breaks the backup script, the bb pull and the
   watchdog. Plain compose keeps all three as they are, except the host. Cost: Coolify does not
   manage or redeploy AIOS; a deploy stays `git pull && docker compose up -d --build`, as today.

   Steps (each verified before the next):

   | # | Where | Command | Verify | Rollback |
   | --- | --- | --- | --- | --- |
   | 1 | 229 | install Tailscale (apt repo); Leif runs `sudo tailscale up`, key expiry off | `tailscale status` online | `tailscale down` |
   | 2 | 428 | `docker compose stop app celery-worker celery-beat`; `scripts/aios-backup.sh` | status file `OK`, restore test passed | `docker compose start` |
   | 3 | 428 -> 229 via bb | tar-stream `~/projects/aios` (with `.env`, `credentials`, `identity`, `data`; no `.venv`, `node_modules`) and the three volumes into same-named volumes | file counts and `du` match | delete on 229 |
   | 4 | 229 | untracked `docker-compose.override.yml`: app on `127.0.0.1:8010`; `docker compose up -d postgres redis`; restore globals + dump; `docker compose up -d --build` | `/health` ok on :8010; row counts match step 2 | `docker compose down` on 229 |
   | 5 | 229 | `sudo tailscale funnel --bg 8010`; re-register the webhook to the 229 URL (`register_telegram_webhook.sh`) | `getWebhookInfo` url = 229, no error; a Telegram message answered | re-register the 428 URL |
   | 6 | 229 | cron `aios-backup.sh` 03:17 | next morning's status `OK` | remove the line |
   | 7 | bb, PR in this repo | `aios-backup-pull.sh` and `estate-watchdog.sh` point at .29 and port 8010; AIS-OS `morning-briefing.sh` at the 229 tailnet name | watchdog green next 06:40; pull mirrors a fresh dump | revert the PR |
   | 8 | 428 | `docker compose down` (volumes kept 14 days); remove the 03:17 cron line | `docker ps` has no `aios-*` | `docker compose up -d`, webhook back to 428 |

   **UNVERIFIED:** that `register_telegram_webhook.sh` takes the URL as an argument; that the AIOS
   image builds on 229 unchanged; whether anything other than `morning-briefing.sh` reaches AIOS
   through `dvlp.tail426763.ts.net`.
4. **predictive-failure-agent (421): moved to Coolify on 229, 2026-12-07.** Coolify application
   `sqpi1wy4fi3hy9brihrqrury` from the public GitHub repo, build pack Dockerfile,
   `/deploy/Dockerfile`, no domain, port mapping `8020:8000`; the 9 `PFA_*` vars in Coolify.
   `http://<lan>.29:8020/health` returns 200 from bb. The first deploy used Railpack, Coolify's
   default build pack, and restarted in a loop until the build pack was set. On 421:
   `docker compose down` (the Caddy volumes kept), tag `claude_vms` removed, VM shut down. .21
   is out of the watchdog's `CLAUDE_HOSTS` and bb's `.env` (`.env.bak.20261207-421`).
   **Destroy on or after 2026-12-21** (`qm destroy 421 --purge`, then its `vms.tf` entry).
   Rollback: `qm set 421 --tags 'claude_vms;tofu' && qm start 421`, then `docker compose up -d`
   in `~/projects/predictive-failure-agent/deploy`. `PFA_MODEL_PATH` points to a file that exists
   on neither host. The survey:
   Compose project
   `~/projects/predictive-failure-agent/deploy`: `app` (built from the repo) behind Caddy on `:80`,
   LAN only (no public DNS, no Tailscale serve). Repo `BigCandyBunny/predictive-failure-agent`,
   main = origin, last commit 2026-12-05. **Stateless:** no volumes on the app, no database; config
   is 9 `PFA_*` env vars (CMMS URL and key, model path, dry-run flag). No requests in the app or
   Caddy logs over 7 days. 421 runs nothing else (fail2ban, the claude-update cron).
5. **The AIS-OS cockpit (420): moved to 225, 2026-12-07.** 225's tailnet `:443` is the Hermes
   dashboard, so the cockpit is `https://ai.tail426763.ts.net:8443` (tailnet only): `/` serves
   `~/cockpit/dist` (copied from 420, built 12-01), `/api/` and `/briefings/` proxy
   `127.0.0.1:8765`, which `cockpit-tunnel` (the same unit, autossh now installed) forwards to
   bb's status endpoint. 225 has its own tunnel key, `~/.ssh/id_ed25519_macmini`, added to bb's
   `authorized_keys`. `/`, `/api/status` and a briefing return 200 from bb; `/briefings/` itself
   is a 404 on both hosts. AIS-OS `scripts/briefing.py` `COCKPIT_STATUS_URL` points to the new
   address. On 420: tag `claude_vms` removed, VM shut down. .20 is out of the watchdog's
   `CLAUDE_HOSTS` and bb's `.env` (`.env.bak.20261207-420`). **Destroy on or after 2026-12-21**
   (`qm destroy 420 --purge`, its `vms.tf` entry, the `jrc-web` Tailscale node, and the
   `leif@jrc-web` line in bb's `authorized_keys`). Rollback: `qm set 420 --tags 'claude_vms;tofu'
   && qm start 420` (its serve config and tunnel start on boot), then revert `briefing.py`.
   Rebuilding `dist/` now happens on 428; nothing on 225 builds it.
6. **423 (fin): retired 2026-12-07.** Survey: JupyterLab on `:8888` the only service, nothing
   edited since 10-13, no docker, no Tailscale, nothing calls it. `log-opt` was clean, pushed and
   already on 428. Copied to 428: `~/notebooks/fin-ai-copilot` (not git, last edited 08-23, no
   caches or `.venv`), `~/projects/quickstart` (not git), and `log-opt/.env` (EODHD key and MCP
   URL). **428 already had a `log-opt/.env` and it was overwritten without a backup;** whether it
   differed is unknown. 428's `log-opt` does not gitignore `.env`. Archive on pve:
   `archive/fin-vm423-2026-12-07.tar.gz` (`~/notebooks` and `~/projects`, no `.venv`, 51 MB).
   JupyterLab stopped, tag `claude_vms` removed, VM shut down. .23 is out of the watchdog's
   `CLAUDE_HOSTS` and bb's `.env` (`.env.bak.20261207-423`). The inventory resolves five
   `claude_vms` (222, 224, 225, 229, 428): exactly `FLEET_MIN_HOSTS`, phase 5's decision.
   **Destroy on or after 2026-12-21** (`qm destroy 423 --purge`, its `vms.tf` entry). Rollback:
   `qm set 423 --tags 'claude_vms;tofu' && qm start 423`.
7. **Storage and disk, 2026-12-07.** `fast10` (2 mirrored pairs of SAS SSDs) is thin-provisioned
   (`sparse 1`, `refreservation=none` on every zvol; `storage.cfg.bak.20261207` in `/root` on pve).
   229's disk moved live from `local-lvm` (one consumer NVMe, no redundancy) to `fast10`;
   proxmox-estate #1 declares it. 229 went from 86% to 50%: Docker build cache cleared, the
   Railpack buildkit leftovers removed, and Plausible's ClickHouse system logs (14.6 GB of
   `text_log`, `metric_log`, `trace_log`, `asynchronous_metric_log`) truncated and switched off
   for good by a `config.d/logs.xml` in the Coolify compose (`ch_logs`). 225 went from 56% to 40%:
   four stopped containers (11-17 months old) and their images removed, and the build cache
   cleared; `/sdb1/postgres_data` and the `celery-app_redis_data` volume were kept. The pve VG
   reads 98% because it is fully carved into LVs; the thin pool is 19.7% data, 0.8% metadata.
   `tofu plan` still shows drift on 7 VMs that predates this (the retired VMs' tags, 224's disks).
8. **AIS-OS main had branch protection** (required `Gate`, `enforce_admins`), contrary to its
   `ci.yml`, and it had rejected the morning briefing's push since 12-02. It was removed on
   2026-12-07 (saved in `~/backups/ais-os-main-protection.20261207.json`), and the six unpushed
   briefings went to main with the cockpit change. The AIS-OS checkout's `gh` default resolves to
   the upstream `nateherkai/AIS-OS`: pass `--repo BigCandyBunny/AIS-OS`.
9. **Sizing input (phase 6):** `ansible/scripts/vm_usage.py`, by hand on bb, weekly. Baseline
   2026-12-07 in `~/reports/vm-usage/`: steal 0.00-0.01% everywhere; 222 peaked at 10.82 cores on
   10 vCPUs; the host's load average is about 3.4 on 80 threads. A VM's `sockets` value is guest
   topology only; one-socket placement takes `numa: 1` plus `affinity`.
10. **Disk and backup retention, watched and purged** (`feat/disk-retention`). The watchdog judges
    each fleet VM's root and each pve storage (80% a note, 90% a failure) and reports backups of
    deleted or excluded guests with the `pvesm free` command; first live read: 12 checks, all ok.
    `update.yml` now prunes uv (bounded at 300 s), cleans apt and vacuums the journal to 500M.
    The purge ran once on vm-224 on 2026-12-07: uv 187M to 68K, apt and journal had nothing to
    free. trade-flow's lake generations on .22 (124G of `min5`) are left to trade-flow, Leif's call.

## 8. Assumptions not verified

- That nothing besides the cockpit depends on 420, and nothing external on 421.
- That AIOS, n8n and predictive-failure-agent run under Coolify unchanged (each is docker today).
- The physical media behind `local-lvm`.
- That nothing outside the 9 VMs (TrueNAS jobs, bb launchd, Hermes cron) calls 224, 230, 420, 421
  or 423 by address. Grep this repo and claude-config before each retirement.
- That 8 cores are enough for one dev host with VectorBT.PRO. The node has 80 threads, so this
  can grow freely.
