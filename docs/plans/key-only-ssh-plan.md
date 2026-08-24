# Key-only SSH across the Linux fleet

**Status: phases 1-3 DONE 2026-08-24. Phase 4 declined — see below.**
Written 2026-08-24. Scope: the nine `linux_vms` guests. `.27` (VM 327, Windows Server 2025) is
excluded and needs no exclusion rule — it carries no Proxmox tag, so it is in no Ansible group.

## What the question turned out to be

`.23` was built from golden template 8003 "with passwordless login". Measured, that means two
separate things, and only one of them is missing elsewhere.

**Passwordless `sudo` is already universal.** `sudo -n true` succeeds as `leif` on all nine hosts.
It arrives by three different routes, which is untidy but not a gap:

| Source file | Hosts |
| --- | --- |
| `90-cloud-init-users` | `.22 .23 .24 .25` |
| `90-ansible-nopasswd` (from `bootstrap-sudo.yml`) | `.20 .28 .29 .30` |
| `leif` (hand-written) | `.21` |

**Key-only SSH is not.** `sshd -T` on each host, 2026-08-24:

| Host | PasswordAuthentication | KbdInteractive | UsePAM | `leif` password |
| --- | --- | --- | --- | --- |
| `.20` | **yes** | no | yes | set |
| `.21` | **yes** | no | yes | set |
| `.22` | no | yes | **no** | set |
| `.23` | no | no | yes | **locked** |
| `.24` | no | no | yes | set |
| `.25` | **yes** | **yes** | yes | set |
| `.28` | **yes** | no | yes | set |
| `.29` | **yes** | no | yes | set |
| `.30` | **yes** | no | yes | set |

Target is `.23`'s row: `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `UsePAM yes`.
Both keys matter — `PasswordAuthentication no` alone still leaves PAM's keyboard-interactive path
open where `UsePAM yes`, which is `.22`'s configuration inverted.

`PermitRootLogin without-password` and root's locked password are already uniform across all nine.

## The two findings that decide the sequencing

**1. Password logins still happen — from other hosts in this estate.** `journalctl -u ssh` over 90
days, counting `Accepted password`:

| Host | password logins | key logins | most recent password login, and from where |
| --- | --- | --- | --- |
| `.20` | 0 | 845 | — |
| `.21` | 2 | 410 | 2026-06-16 from `.16` |
| `.25` | 0 | 2936 | — |
| `.28` | 6 | 1498 | **2026-08-14 from `.25`** |
| `.29` | 0 | 7894 | — |
| `.30` | 3 | 254 | **2026-08-01 from `.15`** |

Every one is `leif`. **`192.0.2.15` is bb itself** (`ipconfig getifaddr en0`), which this plan
first mis-read as a separate estate host, and `.16` is `bb-laptop` — so two of the six sources are
the control machines, and their password logins predate the key rollout. The rest are genuine
host-to-host gaps: `.25 → .28` on 2026-08-14, `.20 → .30`, `.28` to itself, and `.186`.
**Disabling passwords before those keys exist breaks paths in use as recently as ten days ago.**
That is phase 1's whole content, and the reason this is not a one-command job.

**2. `.25`'s drop-in directory is not actually included.** Its `sshd_config` line 12 reads
`Include /etc/ssh/sshd_config.d` with **no `/*.conf`**, so `60-cloudimg-settings.conf` — which says
`PasswordAuthentication no` — has never taken effect, and line 58's `yes` wins. `sshd -T` confirms
`passwordauthentication yes` on that host. Writing a drop-in there without fixing the Include would
change nothing and report success: the same silent no-op class as the `ssh_config` first-value rule
already in this repo's CLAUDE.md. Verify with `sshd -T`, never by reading the file.

## Phases

Each phase stops on its own verification. Hosts are touched one at a time (`serial: 1`); a bad
sshd_config that survives a reload locks every key holder out of the host.

### Phase 1 — close the password-dependent paths (no lockout risk)

For each pair observed above (`.15 → .21`, `.16 → .21`, `.15 → .30`, `.20 → .30`, `.25 → .28`,
`.186 → .28`), confirm the source host can reach the target **by key**:

```
ssh -o BatchMode=yes -o ConnectTimeout=8 leif@<source> \
    'ssh -o BatchMode=yes -o PasswordAuthentication=no -o ConnectTimeout=8 leif@<target> true && echo OK'
```

Where it fails, append the source's `~/.ssh/id_ed25519.pub` to the target's `~/.ssh/authorized_keys`
(via Ansible `authorized_key`, not `ssh-copy-id`, which needs a TTY). Re-run the probe until every
pair answers `OK`.

**Verification:** every pair returns `OK` with `PasswordAuthentication=no` forced client-side.
**Rollback:** none needed — adding a key removes nothing.
**Unverified:** `.186` is not in the Proxmox inventory. Identify it before granting anything; if it
is a machine that should not have access, the finding is the access, not the missing key.

### Phase 1 — RESULT, 2026-08-24

Probed first, with `PasswordAuthentication=no -o KbdInteractiveAuthentication=no` forced on the
client so a pass cannot be a password in disguise. Three pairs failed on `Permission denied
(publickey,password)` and one on `Host key verification failed` — the paths were real:

| Pair | Before | Action | After |
| --- | --- | --- | --- |
| bb (`.15`) → `.21` `.28` `.30` | OK | none — the May-August password logins predate the key rollout | OK |
| `.16` bb-laptop → `.21` | host key unknown | `.21`'s host key copied from bb's record; key appended | `OK aiec` |
| `.25` → `.28` | Permission denied | key appended | `OK dvlp` |
| `.20` → `.30` | Permission denied | key appended | `OK ubuntu-2404-server` |
| `.28` → `.28` | Permission denied | key appended | `OK dvlp` |

Each target's `authorized_keys` was backed up to `~/.ssh/authorized_keys.bak-2026-08-24` before the
append, and the append is idempotent (`grep -qF` first). **Rollback:** drop the appended line, or
restore the `.bak-2026-08-24` copy. Nothing else was touched — no sshd config, no removals.

**`.186` remains unidentified and is now the one open item before phase 3.** It has no ARP entry, no
reverse DNS and no SSH on the LAN today, and its last password login to `.28` was 2026-05-26. It was
granted nothing. If it is a machine that still needs in, phase 3 locks it out; if it is not, phase 3
is the point.

### Phase 2 — fix `.25`'s Include

```
ssh leif@192.0.2.25 'sudo cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak-2026-08-24 && \
  sudo sed -i "s|^Include /etc/ssh/sshd_config.d$|Include /etc/ssh/sshd_config.d/*.conf|" /etc/ssh/sshd_config && \
  sudo sshd -t && echo CONFIG-OK'
```

**Verification:** `sudo sshd -T | grep -i passwordauthentication` on `.25` flips to `no` *by itself*,
because `60-cloudimg-settings.conf` starts being read. That flip is also phase 3 arriving early on
that host — do phase 1 first.
**Rollback:** `sudo cp /etc/ssh/sshd_config.bak-2026-08-24 /etc/ssh/sshd_config && sudo systemctl reload ssh`.

### Phase 2 — RESULT, 2026-08-24

The only drop-in on `.25` was read first, before enabling the include: 26 bytes,
`PasswordAuthentication no`, nothing else. Then `Include /etc/ssh/sshd_config.d` became
`Include /etc/ssh/sshd_config.d/*.conf`, `sshd -t` passed, `systemctl reload ssh`, service active,
and a fresh key login from bb answered `OK ai`. `.25`'s effective `passwordauthentication` went
**yes → no** without any drop-in being written — the file had been sitting there unread since
Oct 2024.

Backup: `/etc/ssh/sshd_config.bak-2026-08-24` (2933 bytes).
**Rollback:** `sudo cp /etc/ssh/sshd_config.bak-2026-08-24 /etc/ssh/sshd_config && sudo systemctl reload ssh`.

**`.25` is not key-only yet, and that is the point of phase 3.** Asking each host what it *offers*
(`ssh -o PreferredAuthentications=none`, which attempts nothing) is the measurement that matters,
because it is the server's own answer rather than a reading of its config:

| Offers | Hosts |
| --- | --- |
| `publickey` | **`.23` `.24`** |
| `publickey,password` | `.20` `.21` `.28` `.29` `.30` |
| `publickey,keyboard-interactive` | `.22` `.25` |

`.25` moved from the second row to the third: `PasswordAuthentication no` closed the password method
and left PAM's keyboard-interactive one open, which is the trap this plan named at the top and the
reason phase 3 sets both keys. `.22` has been in that state all along — and note its `UsePAM no`
does not stop the method being *offered*; whether a password can actually complete there is
untested.

Target for phase 3 is the first row: `publickey`, and nothing else, on all nine.

### Phase 3 — key-only, one host at a time

New playbook `ansible/harden-ssh.yml`, `hosts: linux_vms`, `serial: 1`, writing:

```
# /etc/ssh/sshd_config.d/60-key-only.conf
PasswordAuthentication no
KbdInteractiveAuthentication no
```

`60-` so it sorts after `50-cloud-init.conf`, which is where the `yes` lives on `.20 .21 .28 .29 .30`.
The task uses `validate: sshd -t -f %s`, then `systemctl reload ssh` (reload, not restart — an
established session survives either way, but reload cannot drop the port).

**Verification, per host, before the play moves on** — and it must be a *fresh* connection, not the
one Ansible is already holding open:

```
- delegate_to: localhost, command: ssh -o BatchMode=yes -o ConnectTimeout=8 leif@<ip> true
- delegate_to: localhost, command: sshd -T | grep -E "^(password|kbdinteractive)authentication no"
```

A host that fails either check fails the play, and `serial: 1` means the remaining hosts are never
touched. Keep an existing session open on the host being changed for the length of the phase.

**Rollback, per host:** `sudo rm /etc/ssh/sshd_config.d/60-key-only.conf && sudo systemctl reload ssh`
from the still-open session. If no session is open: Proxmox VNC console (`qm terminal <vmid>` or the
web console on 192.0.2.11), logging in as `leif` **with a password** — which is exactly why phase 4
is not recommended.

### Phase 4 — locking `leif`'s password: recommended AGAINST

`.23` has it locked (`passwd -S leif` → `L`); the other eight have a password set. Locking matches
the template, and it also removes the last console route back in: root is `L` on every host checked,
so a locked `leif` plus a broken key means a rescue boot, not a login. The password is unreachable
over the network once phase 3 lands. Leave it set on the eight, and treat `.23` as the host with no
console fallback rather than as the model.

### Phase 3 — RESULT, 2026-08-24

Ran as `ansible/harden-ssh.yml`, `serial: 1`, canary on `vm-420` first. **All nine hosts now answer
`publickey` and nothing else**, and the play is idempotent (`changed=0` on a second run). Preflight
19/19 after.

**The canary failed, and it failed for a reason this plan had backwards.** The drop-in was named
`60-key-only.conf` on the reasoning that it sorts *after* `50-cloud-init.conf` and therefore wins.
sshd_config takes the **first** value it obtains, not the last — the same rule this repo's CLAUDE.md
already records for `ssh_config`. Measured on `vm-420`: the file sat in place reading
`PasswordAuthentication no` while `sshd -T` reported `passwordauthentication yes`, because
`50-cloud-init.conf` was read first.

What made it convincing was that **half of it worked**: `KbdInteractiveAuthentication no` applied,
since nothing earlier in the config set that key. A file that is partly obeyed looks installed. The
final assertion — asking the server what it *offers* rather than reading its config — is the only
reason this was caught rather than shipped:

```
vm-420 (192.0.2.20) offers 'publickey,password'. Anything but 'publickey' means a
password path survives ...
```

Renamed to `10-key-only.conf`, read before `50-cloud-init.conf`, and the canary passed. The stale
`60-` file was removed from `vm-420` by hand; no other host ever had one.

`.22` was the host I could not predict — `UsePAM no` with keyboard-interactive offered. It closed
like the rest.

The phase-1 host-to-host pairs were re-checked afterwards and all four still authenticate:
`.16 → .21`, `.25 → .28`, `.20 → .30`, `.28 → itself`.

**Rollback, per host:** `sudo rm /etc/ssh/sshd_config.d/10-key-only.conf && sudo systemctl reload ssh`.

### Phase 4 — declined

Locking `leif`'s password, as `.23` has it, stays undone deliberately. Root is locked on every host,
so the account password is the only console login left, and the network path to it is closed now
anyway. `.23` is the host with no way back in, not the model to copy.

## Assumptions I could not verify with a command

- **Nothing outside the estate logs in with a password.** The 90-day journal covers what the hosts
  recorded; a shorter retention or a rotated journal would hide older paths. `.22`, `.23`, `.24` were
  not counted at all — they already refuse passwords, so a fallback there would have failed, not
  been logged.
- **`.186` was a DHCP lease, not a machine** — confirmed by Leif on 2026-08-24: nothing is active at
  that address and it is handed out dynamically. So no static host depended on password auth. A
  device that turns up needing in gets a key the way phase 1 gave the others one.
- **Whether Hermes, the aios jobs or any cron on `.15`/`.25` shell out to `ssh` with a password.**
  The journal shows the logins but not what invoked them; `.25 → .28` on 2026-08-14 is recent enough
  to be a scheduled job rather than a person.
- **Proxmox VNC console access works for `leif`** — assumed from the account having a password, not
  tested. Test it on one host during phase 3 before relying on it as the rollback.
