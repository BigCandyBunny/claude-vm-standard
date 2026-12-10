# Fleet SSH host keys: pinned by name, in the user's own file

Drafted 2026-12-10; rewritten the same day to put the keys in a user-level file instead of
`/etc/ssh/ssh_known_hosts`, so that bb and .16 are covered without `sudo`. Status: **awaiting approval**.

## 1. The failure this closes

After the LAN renumber, yolo's daily report on vm-222 failed to reach vm-225 with
`Host key verification failed`. `yolo/daily_report.py` pushes to a literal `HOST = "<lan>.25"`, and
vm-222's `~/.ssh/known_hosts` had no key for the new address. It was fixed by hand on 2026-12-10
(the line `<lan>.25,ai.justresults.no,ai.jrc` in vm-222's user file, backup
`known_hosts.bak-20261210`). Nothing manages host keys between machines, so the next renumber or
new host breaks the same way.

## 2. Facts, each measured on 2026-12-10

| Fact | Command | Result |
| --- | --- | --- |
| Every machine has a PTR name in `justresults.no` and a `<name>.jrc` alias | `dig +short -x <lan>.N`; `dig +short <name>.jrc` | .15 bb, .16 bb-laptop, .22 vbtpro, .24 jesse, .25 ai, .28 dvlp, .29 prod |
| Ansible reads each host key cheaply, on Linux and macOS | `setup` with `gather_subset=!all,!min,ssh_pub_keys` | ed25519 key on all 5 VMs and on bb (localhost). vm-225's key matches bb's hand-verified `known_hosts` |
| A wrong entry in one known_hosts file does not override a right one in another | `ssh -o UserKnownHostsFile=<wrong> -o GlobalKnownHostsFile=<right>` | exit 0. A stale line in an existing file does no harm, so no cleanup is needed |
| No machine sets `UserKnownHostsFile` today | `grep -i UserKnownHostsFile ~/.ssh/config` | 0 on all 5 VMs and on bb. .16 has no `~/.ssh/config` |
| VM configs already start with a managed block | `head -1 ~/.ssh/config` | `# BEGIN ANSIBLE MANAGED BLOCK: control node account`, written by `provision-shell.yml` at BOF |
| .16 does not know the VMs by name | `ssh-keygen -F vbtpro.justresults.no` and the same for `ai` and `dvlp` on .16 | none found. Connecting by name from .16 fails today |
| `sudo` needs a password on .16 | `sudo -n true` | refused. This is why the root-owned global file was dropped |
| .16 has two addresses | `ip -4 -br addr` | `eno2` <lan>.16 (wired, static) and `wlo1` <lan>.120 (Wi-Fi, DHCP); tailnet 100.103.247.66 |
| vm-428 and vm-229 present the same ed25519 key | the facts above | the template key (memory `fleet_shared_ssh_host_key`); pinning cannot tell them apart |
| The insights push and the watchdog already survive a renumber | `scripts/insights-report.sh:170`, `scripts/estate-watchdog.sh:48-56` | they build addresses from `LAN_PREFIX` + the fixed octet. **Left as they are**; only yolo's literal broke |

## 3. The change

Seven machines, one file in the user's own account on each:

- `~/.ssh/known_hosts.fleet`, one line per machine: `<address>,<ptr name>,<short>.jrc ssh-ed25519 AAAA…`.
- At BOF of `~/.ssh/config`, a managed block containing
  `UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts.fleet`.
  - It goes at BOF because ssh takes the first value it obtains.
  - The user's own file stays first, so a key ssh learns on first use is still written there and
    never into the managed file.
  - The block is validated with `ssh -G -F %s` before it lands, as the control-node block already is.
- No `sudo`, no `/etc` changes.

### Phase 1: claude-vm-standard PR (test-first, adversary review)

**The builder:** `ansible/files/fleet_known_hosts.py`, stdlib only. It takes
`{address: "ssh-ed25519 AAAA…"}` and returns the file's lines. It **refuses** rather than drops a
line, because a missing line fails only later, at the next push between machines. It refuses:

- a machine with no key;
- an address with no PTR record, or a PTR outside `justresults.no`;
- a key that differs from the one bb's own `~/.ssh/known_hosts` already holds for that address or
  name. bb's hand-verified keys anchor the file, because Ansible connects to the VMs with
  `host_key_checking = False`; without the anchor, the file would be only as trustworthy as that
  connection.

**Tests:** `ansible/tests/test_fleet_known_hosts.py`. It feeds the builder an injected resolver and
a fixture `known_hosts`, and checks each refusal. A wiring test finds the tasks by name. Both go
into `make check`, with `192.0.2` addresses as the repo's no-prefix rule requires.

**The playbook:** `ansible/known-hosts.yml`, run on its own. (Drafted as the deploy's last import;
changed in Phase 1 because `test_author_hosts.py` requires the author-hosts play to stay last, and a
play whose every host fails ends the playbook, so either order couples a bad laptop to the keys.
The weekly verify reports drift instead.)

1. Gather `ssh_pub_keys` from `claude_vms`, `bb-laptop` and localhost (bb). A sleeping .16 is
   allowed: `ignore_unreachable`, as in the author-hosts play. (Review of 17a30a9: in a run-once
   task that alone does not suffice, since an unreachable item marks every host failed unless
   `ignore_errors` is set. The laptops are read in a task of their own with `ignore_errors`; the
   VMs' task stays strict. Probed with the laptop at 192.0.2.1: warning, 6 lines, rc=0.)
2. Build the file once, on bb.
3. Write the file and the config block on all seven. .16 has no `~/.ssh/config`, so it is created
   with mode 0600. bb's config is edited by hand; the block goes above that content and leaves it
   untouched.

**The weekly check:** `verify.yml` asserts that each VM's file has a line for every machine whose
key is known, and that the block is first in `~/.ssh/config`. It already runs weekly through
`vm-verify`.

**Docs:** a README section.

### Phase 2: apply (bb, from `ansible/`)

1. Run `scripts/preflight.sh` and show the PASS/FAIL table. Stop on any FAIL.
2. Canary on the dev host:
   `ansible-playbook known-hosts.yml --check --diff --limit vm-428`, then the same command without
   `--check`.
3. Every machine: `ansible-playbook known-hosts.yml`, then `ansible-playbook verify.yml`.
4. Run it a second time: it must report `changed=0`.

**Verification: a 7×6 matrix.** Each machine connects to every other by `<name>.justresults.no`,
using only the managed file:

```
ssh -o BatchMode=yes -o UserKnownHostsFile=~/.ssh/known_hosts.fleet leif@<name>.justresults.no true
```

- That is 42 connections.
- A pass is any outcome without `Host key verification failed` or `REMOTE HOST IDENTIFICATION`.
  `Permission denied` also passes, because host keys are checked before authentication, and not
  every machine authorises every other.

**Rollback**, per machine:

```
ansible <hosts> -m file -a 'path=~/.ssh/known_hosts.fleet state=absent'
ansible <hosts> -m blockinfile -a 'path=~/.ssh/config marker="# {mark} ANSIBLE MANAGED BLOCK: fleet known hosts" state=absent'
```

The users' own `known_hosts` files are never written.

### Phase 3: yolo uses the name

- `daily_report.py`: `HOST = "ai.justresults.no"`, with a test that pins it to a name, not an
  address.
- **Verification:** the next scheduled `yolo-daily` run delivers its report to vm-225, quoted from
  `journalctl --user -u yolo-daily`.

## 4. Not in scope, and why

- **Other accounts (root, service users).** The file is per user. Every push between machines
  today runs as the user account: yolo, Hermes cron, the watchdog, interactive shells.
- **pve and nas.** Only bb connects to them, and bb's keys for them are verified by hand.
- **.16's Wi-Fi address.** It is DHCP, so it is not pinned. Off the LAN the names do not resolve;
  on it, connect by name.
- **The shared template key on vm-428 and vm-229.** That is a separate fix: regenerate the host keys.

## 5. Assumptions not verified by a command

- `setup` gathers .16's key over the `StrictHostKeyChecking=yes` connection the inventory sets for
  it. Probed only with `shell`; Phase 2's `--check` shows it.
- `delegate_facts` with `run_once` fills `hostvars` for hosts outside `--limit`. The canary's diff
  must show seven lines.
- ansible-lint's `production` profile accepts the delegated `setup` loop. The gate settles it in
  Phase 1.
- `~` in `UserKnownHostsFile` expands for macOS `/usr/bin/ssh` as for OpenSSH on Linux. The matrix
  run from bb proves it.

## 6. Outcome

2026-12-10.

**Phase 1:** PR #21, merged as 5e100d7. Adversary review NO-GO on 17a30a9: a sleeping laptop ended
the play (run_once marks every host failed unless `ignore_errors`), and `@revoked` lines were
misread. Both were fixed in 97fcb17, and the delta review was GO.

**Phase 2:**
- `preflight.sh` 19/19 (after a `pull --ff-only` of the golden checkout).
- Canary on vm-428: rc=0, 7 lines, and `ssh -G` lists `known_hosts` then `known_hosts.fleet`.
- Fleet run: rc=0, every machine changed. Rerun: rc=0, changed=0 on all 7.
- `verify.yml --tags known_hosts`: rc=0 on the 5 VMs.
- Host-key matrix, `ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile=~/.ssh/known_hosts.fleet`
  from each machine to the other six:
  - By name: all 36 connections from bb and the five VMs pass (`ok` or `Permission denied`).
  - The laptop's six fail before any host key is checked, with `Could not resolve hostname`.
  - The same six from the laptop by address: all `Permission denied`, so every key verifies.
  - 42/42 host keys verify.
- Found, not caused, by this: the laptop's `/etc/systemd/resolved.conf` has
  `DNS=<lan>.1 1.1.1.1` in one global scope. resolved had switched to 1.1.1.1, which has no LAN
  names, so the laptop resolves no `justresults.no` or `.jrc` name. The cause is Omarchy's
  `/etc/NetworkManager/conf.d/20-omarchy-dns.conf`: its NetworkManager global DNS overrides every
  connection's own, so a per-connection setting does nothing. Fixed by hand the same day (sudo)
  with `21-lan-dns.conf`, which adds `[global-dns-domain-justresults.no]` and
  `[global-dns-domain-jrc]`, both `servers=<lan>.1`. Every other name still goes to
  `<lan>.1,1.1.1.1`. After it, the laptop's six pass by name too: 42/42 by name.

**Phase 3:** yolo PR #51, merged as 6528d19 and deployed on vm-222. `HOST = "ai.justresults.no"`.
From vm-222 that name resolves to .25, and BatchMode ssh to it returns rc=0. The first scheduled
report is on 2026-12-11.
