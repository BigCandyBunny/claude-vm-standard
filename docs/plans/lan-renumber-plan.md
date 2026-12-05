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

### Phase 1: router and storage get `<new>` beside `<old>` (Leif, in the UIs)

- **OPNsense:**
  - Add the virtual IP (IP alias) `<new>.1/24` on LAN. Unbound listens on all interfaces, so it
    answers there with no change.
  - Add an alias `LAN_BOTH` = `<old>/24`, `<new>/24`, and point the source of the three LAN rules
    at it instead of `LAN net`. `LAN net` is only the primary subnet, so without this a host that
    has moved would lose DNS and Internet.
  - Point the DNS rule's destination at *This Firewall* rather than the LAN address, so that
    `<new>.1` serves DNS too.
  - Outbound NAT: switch to hybrid and add one rule for `<new>/24` on WAN. Whether automatic mode
    covers a virtual-IP subnet is UNVERIFIED, and the rule is harmless if it already does.
  - DHCP and the Unbound overrides stay as they are for now.
- **TrueNAS:**
  - add `<new>.108` as an alias;
  - add `<new>.11` and `<new>.15` to the NFS share's allowed clients, beside the old two.
- **The iLO** gets nothing new yet. It moves in phase 3, using its own UI.
- **Verify:** give bb a temporary second address. From there, `<new>.1` must answer ping and DNS,
  an Internet fetch must work with `<new>` as the source, and `<new>.108` must answer.

### Phase 2: every host gets a second address

One Ansible play, run first on dvlp (4xx), then prod one host at a time.
- **On each VM:** netplan lists both addresses. The gateway stays `<old>.1`.
- **On PVE:** add `<new>.11` to `vmbr0`; edit cloud-init `ipconfig0` on 423 and 225 only in
  phase 3.
- **On bb:** add `<new>.15` to the Ethernet service.
- **Verify:** each host answers on `<new>.N` from bb, and nothing else changed (preflight).

### Phase 3: switch, one host at a time

1. On bb, `mv ~/.config/lan-prefix.new ~/.config/lan-prefix`. From then on the inventory, tofu
   and the scripts resolve `<new>`.
2. Per host:
   - the gateway becomes `<new>.1`, and DNS becomes `<new>.1` (§3.4);
   - per-host edits, using the §3.3 table;
   - on PVE: `ipconfig0` and `nameserver` for VMs with cloud-init, and `storage.cfg` → `<new>.108`.
3. On OPNsense, the 16 Unbound overrides move to `<new>` (there are no fixed DHCP leases). The iLO
   moves to `<new>.119` in its own UI; check it answers before going on. The laptop's fixed `.16`
   is changed by hand on the laptop.
4. Update the private repos (§3.5), one replace commit each, plus claude-config's SSH config.
   bb's `known_hosts` gets new entries as hosts are reached; prune the old ones afterwards.
5. **Verify after each host:**
   - preflight;
   - `verify.yml` for that host;
   - the host's own service check (n8n, Hermes digest, jesse, the trade-flow DB, the NFS backup
     job).

### Phase 4: remove `<old>`

- **Netplan and PVE:** drop the old address on every host.
- **OPNsense:**
  - the LAN primary becomes `<new>.1/24`, and the virtual IP is removed;
  - the three rules go back to `LAN net`, and the `LAN_BOTH` alias and the hybrid NAT rule go;
  - the DHCP range becomes `<new>.120–.199`.
- **TrueNAS:** drop the old address and the two old NFS client entries.
- **bb:** drop `.15` on `<old>`.

### Phase 5: proof

- `scan_prefix.sh <old>` reports 0 files and 0 listeners on all hosts. The only remaining hits are
  the cloud-init templates.
- `tofu plan` (proxmox-estate) shows only its 2 known pre-existing differences.
- `verify.yml` passes on all nine. The watchdog and insights digests arrive.
- A laptop renews DHCP and gets `<new>`.

## 5. Unverified

- Whether automatic outbound NAT covers a virtual-IP subnet. The phase 1 hybrid rule makes this
  moot.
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
