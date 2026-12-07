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

## 6. Assumptions not verified

- That nothing besides the cockpit depends on 420, and nothing external on 421.
- That AIOS, n8n and predictive-failure-agent run under Coolify unchanged (each is docker today).
- The physical media behind `local-lvm`.
- That nothing outside the 9 VMs (TrueNAS jobs, bb launchd, Hermes cron) calls 224, 230, 420, 421
  or 423 by address. Grep this repo and claude-config before each retirement.
- That 8 cores are enough for one dev host with VectorBT.PRO. The node has 80 threads, so this
  can grow freely.
