# LAN renumbering: move the estate from `<old>` to `<new>`

Status: **draft, measured 2026-12-05; decisions taken 2026-12-05 (§2); OPNsense config read 2026-12-05 (§3.1).** Multi-host work, so it
follows the fleet rule: plan first, preflight before each phase, one host at a time.

`<old>` and `<new>` are the first three octets of the current and future LAN. Neither appears in
this repo. The real values live only in `~/.config/lan-prefix` (and, during the move,
`~/.config/lan-prefix.new`) on the machines that need them. The VMID → last-octet convention is
unchanged: every host keeps its last octet.

## 1. Why

- **Wave 2 left the old prefix in public history.** Five repos made public on 2026-12-04 still
  carry it in their history. After the move, all that history reveals is a prefix nobody uses.
- **Fewer collisions.** `<old>` is a consumer-router default. Off-site, on the laptop, it collides
  with hotel and home networks. A random `10.X.Y.0/24` collides with almost nothing.
- **A chance to clean up drift that the scan found** (§3.4).

## 2. Decisions (Leif, 2026-12-05)

1. **The new prefix: a random `10.X.Y.0/24`**, with X and Y drawn between 16 and 250. It is
   written straight to `~/.config/lan-prefix.new` on bb (mode 600) and was never shown in a
   session. Checked: it differs from `<old>`. It also avoids:
   - `10.0.x`, because vm-229's Docker networks already use `10.0.0–3.0/24`;
   - `172.16/12`, because Docker on six VMs uses `172.17–21`;
   - `100.64/10`, because that range is the tailnet.
2. **Single flat network first.** There are no VLANs today. Segmentation is a later, separate plan.
3. **OPNsense: read a config export, not SSH.** SSH is off by default and stays off. Leif saves
   *System → Configuration → Backups → Download configuration* as `~/.config/opnsense-config.xml` on bb
   (mode 600, never committed). It is a snapshot: export again after phase 1. All changes on the
   router are made by Leif in the UI.
4. **Window: whenever Leif picks.** No users depend on uptime. The prod hosts (2xx) still move
   one at a time, and nothing reboots.

## 3. What the old prefix touches (measured 2026-12-05, read-only)

The method was a scan of `/etc`, the home directory (bounded), crontabs, listening sockets and ufw
on all nine VMs and the PVE node, plus bb. `scan_prefix.sh` prints paths and counts only. The
cloud-init `ntp.conf.*.tmpl` examples are excluded.

### 3.1 Router: OPNsense (`.1`), read from the config export 2026-12-05

- **Interfaces:**
  - WAN `igc0` gets its address by DHCP;
  - LAN `igc1` is `<old>.1/24`;
  - `igc2` and `igc3` are enabled but have no address.

  There are no VLANs, no virtual IPs, no static routes and no extra gateways.
- **DHCP (dnsmasq):** the range is `.120–.199`, with **no static leases**. Every fixed address is set
  on the host itself. Unbound registers DHCP leases in DNS.
- **No NAT port forwards.** Nothing on the LAN is exposed to the WAN, so there are no forwards to
  renumber.
- **Outbound NAT is automatic**, with 0 manual rules.
- **Three LAN firewall rules, all with source `LAN net`:**
  - DNS to the LAN address;
  - ICMP to anywhere;
  - a pass whose description says "block other internal networks, allow the Internet". Its
    destination is stored as `any` with `not` set, and the alias `PrivateNetworks` exists but
    the rule doesn't use it. **In practice it passes everything.** LAN hosts reach the Internet,
    and this is the only rule that could allow that, so OPNsense's firewall (pf underneath) is
    ignoring the inversion. Today there is no internal network for it to block: `igc2` and
    `igc3` have no address, and there are no VLANs. So it doesn't affect this move. The rule
    should say what it means (destination `!PrivateNetworks`) once the later segmentation plan
    adds networks worth blocking.
- **The rules contain no hard-coded addresses.** Only their "created/updated by `root@.185`"
  metadata names the prefix, and that has no effect.
- **16 Unbound host overrides** under `justresults.no`, by last octet:

  | Octet | Names |
  | --- | --- |
  | .1 | router |
  | .15 | bb |
  | .16 | bb-laptop |
  | .20 | web |
  | .21 | aiec |
  | .22 | vbtpro |
  | .23 | fin |
  | .24 | jesse |
  | .25 | ai |
  | .26 | nfs, omarchy |
  | .27 | win ("Windows Server", not in the fleet) |
  | .28 | dvlp |
  | .29 | prod |
  | .30 | n8n |
  | .119 | ilo, the HPE ML350 Gen10 iLO |

  The iLO is the PVE server's out-of-band console. It must be renumbered too, and kept reachable
  throughout, because it is the way back in if PVE's network breaks.
- **SSH on the router is enabled, contrary to what was assumed.** Root login is allowed, there is
  no password-auth flag (so keys only), and port 22 answers. Turn it off or keep it; this plan
  needs neither.

### 3.2 Hypervisor and storage

| Where | What |
| --- | --- |
| PVE `/etc/network/interfaces` | `vmbr0` static `.11/24`, gateway `.1` |
| PVE `/etc/hosts`, `/etc/resolv.conf` (`nameserver .1`) | node name and DNS |
| PVE `/etc/pve/storage.cfg` | NFS backup storage `server .108` (TrueNAS) |
| PVE VM configs | cloud-init `ipconfig0` with a static IP on 423 and 225; `nameserver .1` on 222, 224, 225 and template 8003 |
| TrueNAS `.108` | its own address, plus the NFS share's two allowed clients, PVE (`.11`) and bb (`.15`) (Leif, 2026-12-05). SSH is closed, so the UI is needed |

### 3.3 VMs (all nine)

- **Addresses are static everywhere**, in netplan: `50-cloud-init.yaml`, or
  `00-installer-config.yaml` on vm-224. The gateway is `.1`. On 423 and 225, cloud-init also holds
  the IP (§3.2), so change PVE first or cloud-init will reapply the old one.
- **vm-224 also has a DHCP address, `.167`**, next to its static `.24`.
- **Files that name the prefix:**

  | Host | Files |
  | --- | --- |
  | vm-222 | `/etc/redis/redis.conf` (bind), `/etc/ufw/user.rules` (6 rules). The `/etc/fstab` hit is a commented-out line for `.26` ("DECOMMISSIONED 2026-08-17"), so it needs no change |
  | vm-224 | `/etc/redis/redis.conf` (bind) |
  | vm-225 | `/etc/ufw/user.rules` (1 rule); the cockpit shim listens on `.25:8790` |
  | vm-423 | `~/.config/systemd/user/jupyter-lab.service`, which binds `.23:8888` |
  | every VM | `~/.ssh/config` |
- **The shim's address needs no edit.** It comes from the inventory's `ansible_host`, so it
  follows the inventory.

### 3.4 Drift found on the way (fix during the move)

- **DNS differs from VM to VM:**
  - `.1` on vm-423, vm-224 and vm-225;
  - `8.8.8.8 8.8.4.4` on vm-229, vm-230, vm-421, vm-420 and vm-428;
  - `1.1.1.1 1.1.2.2` plus `.1` on vm-224;
  - **`8.8.8.8 8.8.8.5` on vm-222.** `8.8.8.5` is not a Google resolver.

  Proposal: every VM uses `<new>.1`, the router, which has the overrides; public resolvers stay as
  OPNsense's upstreams.
- **Five LAN addresses outside the fleet table:**
  - `.26` is down. Its reverse name is `nfs`. The SSH config calls it VM 326's wayvnc tunnel
    target. trade-flow and knowledge-system name it as their Postgres host.
  - `.115` and `.118` are down.
  - `.183` is up, with no reverse name and no SSH. It is unidentified.
  - `.167` is vm-224's DHCP lease.

### 3.5 Control node and code

- **bb:**
  - Ethernet set manually to `.15`, router `.1`;
  - `~/.ssh/config` with many `Host <old>.N` blocks, and 47 `known_hosts` lines;
  - `~/.config/lan-prefix`;
  - `.env` in claude-vm-standard and AIS-OS;
  - Zed settings.
- **bb-laptop:** `.16`, set by hand on the laptop's command line, outside the DHCP range (Leif). It moves
  in phase 3 with the other fixed hosts. Its tailnet fallback is unaffected.
- **Tailscale:** no subnet routes. bb is an exit node, and tailnet addresses do not depend on the
  LAN, so the tailnet is the out-of-band path during the move. It covers bb, vm-420, vm-421 and
  vm-225. The PVE console covers the other VMs.
- **Public repos:** none name the prefix; they read `~/.config/lan-prefix`.
- **Private code with the prefix hard-coded:**

  | Repo | Files | Where |
  | --- | --- | --- |
  | trade-flow | 41 | vm-222 |
  | hermes | 41 | vm-225 |
  | knowledge-scout | 19 | vm-428 |
  | claude-config | 8 | includes the `~/.ssh/config` it deploys |
  | modern-statarb | 6 | |
  | yolo | 2 | |
  | crawl4ai | 2 | |
  | doc-read | 2 | |
  | Claude memory files | about 8 per host | synced |

## 4. Approach: add, move, remove (no flag day)

Linux, PVE and OPNsense can all hold two addresses on one interface. So `<new>` is added beside
`<old>`, each host moves over while the old path still works, and `<old>` goes only once nothing
uses it. A failed step rolls back by removing what was added.

### Phase 0: preconditions

- The §2 decisions, and OPNsense access.
- Backups:
  - `vzdump` of all VMs, which already runs nightly; check last night's;
  - an OPNsense config export;
  - a TrueNAS config export.
- Preflight ALL PASS.

### Phase 1: router and storage accept `<new>` (Leif, in the UIs). DONE 2026-12-05

As carried out, simpler than first planned:
- **OPNsense:**
  - virtual IP (IP Alias) `<new>.1/24` on LAN;
  - **one added LAN rule**: pass, source `<new>.0/24`, destination any, described
    "renumber: new subnet (remove in phase 4)". The three existing rules are untouched. Because the
    "block internal" rule passes everything in practice (§3.1), this gives `<new>` the same access
    as `<old>`, so the planned `LAN_BOTH` alias and the rule edits were not needed.
  - **no Source NAT rule.** Automatic outbound NAT already covers the VIP subnet (measured below).
    OPNsense calls Outbound NAT "Source NAT" in this version.
- **TrueNAS:** one network `<new>.0/24` added to the `proxmox_backup` NFS share, beside the existing
  entries. **No alias**: this TrueNAS version's interface form has no alias field. TrueNAS moves in
  one step in phase 3 instead (below).
- **Verified from bb** (temporary `<new>.15/24` on `en0`; macOS needs the word `netmask`):
  - ping `<new>.1`: 3/3, about 0.5 ms;
  - DNS via `<new>.1`: overrides and external names resolve;
  - Internet from `<new>.15`: HTTP 200;
  - PVE's `proxmox_backup` storage still active after the NFS edit.

### Phase 2: every host gets a second address. VMs and PVE DONE 2026-12-05

- **VMs:** `ansible/renumber-add.yml`, run on vm-428, then the rest of dvlp, then prod one host at a time.
  It writes the drop-in `/etc/netplan/60-renumber.yaml` (only `<new>.N/24`), which netplan merges
  into cloud-init's config. cloud-init's file is untouched, so phase 4 deletes the drop-in. A 180 s
  systemd timer would have removed the drop-in unless bb reached `<new>.N:22`; it never fired.
  - Every VM: both addresses, gateway still `<old>.1`, rerun is a no-op (vm-428: `changed=0`).
  - Before/after on prod matched: containers (vm-229 8/10, vm-224 3/3, vm-225 1/5,
    vm-230 4/5), timers, redis, ufw active, Tailscale, user units, n8n `/healthz` 200.
  - Failed units that predate the change: vm-224 `postgresql@16-main`, vm-222 one unit.
- **PVE:** a second `address <new>.11/24` line in the `vmbr0` stanza, `ifreload -a`, under a 180 s
  timer that would have restored `/root/interfaces.pre-renumber`. Verified on `<new>.11`: SSH, 8006,
  `proxmox_backup` active, VMs behind the bridge reachable. Cloud-init `ipconfig0` on 423 and 225
  changes only in phase 3.
- **bb:** a second network service on the Ethernet port with `<new>.15/24` and no router, so the
  default route stays on `<old>` (Leif, `sudo networksetup`). Until then the `ifconfig` alias from
  phase 1 serves, and a reboot loses it.

### Phase 3: switch. DONE 2026-12-05 except the laptop, the repos and one DNS entry

- **bb's prefix:** `~/.config/lan-prefix` now holds `<new>`; `<old>` is kept in
  `~/.config/lan-prefix.old` (both mode 600). `LAN_PREFIX` was also set in launchd (`launchctl
  setenv`, origin unknown) and beat the file, so it was switched too.
- **VMs:** `ansible/renumber-switch.yml`, dvlp first, then prod one at a time. It writes one
  complete `/etc/netplan/10-lan.yaml` (rendered from the merged config), moves the old files to
  `/root/netplan-pre-renumber/` and turns off cloud-init's network rendering. A drop-in could not do
  it: netplan concatenates `routes` and `nameservers` across files. Each host passed route, DNS,
  HTTPS and SSH-on-`<new>` checks before its 180 s rollback was disarmed; before/after service
  states matched. A dry render caught vm-224's merged `match` holding `name: eth0` beside the MAC,
  which would not match before `set-name`; the play now matches by MAC alone. vm-224's DHCP keeps
  its address but no longer adds a route or DNS.
- **Per-host edits:**
  - vm-222: six ufw rules copied for `<new>.0/24` (the `<old>` ones stay until phase 4).
  - vm-225: ufw 8790 from `<new>.15` added; the Hermes shim's `COCKPIT_SHIM_HOST` moved to
    `<new>.25` (it binds one address). Unit backup `*.pre-renumber`.
  - vm-423: JupyterLab `--ip` moved to `<new>.23`.
  - **redis needed nothing.** The §3.3 hits on vm-222 and vm-224 are line 69 of redis's stock
    example comment, which happens to use the same prefix.
- **PVE:** gateway and `/etc/resolv.conf` on `<new>.1` (180 s rollback, backups
  `/root/*.pre-phase3`); cloud-init `ipconfig0`/`nameserver` for 225 and 423, `nameserver` for
  template 8003. `/etc/hosts` still maps `pve` to `<old>.11`: change it in phase 4.
- **TrueNAS:** on `<new>.108`, gateway and DNS `<new>.1`. Lessons:
  - **Never during the 21:00 vzdump.** It ran to 22:21, not 22:09 as the night before. The first
    move hung VM 421's final write on the old mount; moving back let the job finish (OK, 12 VMs).
  - A static route `<new>.0/24 via <new>.1` on TrueNAS made the change fail; deleted. NFS
    *Bind IP Addresses* held the old address; cleared.
  - PVE `storage.cfg` → `<new>.108` by direct edit (`pvesm set` refuses to change `server`), stale
    mount lazily unmounted; `proxmox_backup` active, 778 dump files listed, write test OK.
- **OPNsense:** 15 of 16 overrides on `<new>`. `router` returned `<new>.1`, `<old>.1` and a public
  address: delete the old entry (Leif).
- **iLO:** on `<new>.119`, reachable.
- **bb:** Ethernet manual `<new>.15`, router and DNS `<new>.1`; `<old>.15` as an `ifconfig` alias
  until phase 4. Preflight 22/22 PASS.
- **Open:**
  - the laptop's fixed `.16` (Leif, later); Wi-Fi DHCP works meanwhile;
  - private repos and SSH configs (§3.5);
  - the cockpit's `COCKPIT_AGENT_URL` points at vm-428:8443 over the tailnet, where nothing
    listens and there is no serve config. Not caused by the move; UNVERIFIED whether it ever worked.

### Phase 4: remove `<old>`

- **VMs:** drop `<old>.N/24` from `/etc/netplan/10-lan.yaml`; delete the `<old>` ufw rules on
  vm-222 (6) and vm-225 (1).
- **PVE:** drop the second `address` line from `vmbr0`; `/etc/hosts` → `<new>.11`.
- **OPNsense:**
  - the LAN primary becomes `<new>.1/24`, and the virtual IP is removed;
  - delete the "renumber: new subnet" rule (the three original rules then cover `<new>` as `LAN net`);
  - the DHCP range becomes `<new>.120–.199`.
- **TrueNAS:** drop the old NFS client entries.
- **bb:** drop the `<old>.15` alias (or reboot).

### Phase 5: proof

- `scan_prefix.sh <old>` reports 0 files and 0 listeners on all hosts. The only remaining hits are
  the cloud-init templates.
- `tofu plan` (proxmox-estate) shows only its 2 known pre-existing differences.
- `verify.yml` passes on all nine. The watchdog and insights digests arrive.
- A laptop renews DHCP and gets `<new>`.

## 5. Unverified

- Whether jesse needs its `.167` DHCP lease.

## 6. Answered (Leif, 2026-12-05)

- **TrueNAS NFS clients:** PVE and bb (`.15`), no others.
- **`.183`** is the Wi-Fi access point and **`.185`** the Apple TV. Both are DHCP clients and
  follow the range, so they need no action beyond renewing their lease after phase 4.
- **`.26` (nfs/omarchy) and `.27` (win)** still exist but are unused. Their DNS overrides move
  with the rest. Their own address config is fixed only if they are ever started again; until
  then they stay off and are left out of phases 2–4.
- **bb-laptop `.16`** is set by hand on the laptop's command line (§3.5).
- **`.115` and `.118`** are down and not in DNS. They are not part of the move.
