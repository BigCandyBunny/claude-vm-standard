# Template 8003: `ipconfig0=ip=dhcp`

**Date:** 2026-09-05 · **Host:** `pve` (192.0.2.11:8006) · **Guest:** 8003 `ubuntu-24.04-golden`

## What was wrong

Template 8003 carried a complete cloud-init identity — `ciuser=leif`, two baked
`sshkeys` (`root@pve`, `leifnaess@Leifmini.home`), `nameserver=192.0.2.1` — but **no
`ipconfig0`**. Proxmox emits no network config when that key is absent, so cloud-init
never rendered a netplan and the guest NIC stayed down. Every clone booted to a login
nobody could reach.

Found via VM 331, cloned from 8003 and running, guest agent answering:

```
$ ... /nodes/pve/qemu/331/agent/network-get-interfaces
lo     ip-addresses: 127.0.0.1/8, ::1/128
ens18  hardware-address bc:24:11:65:6a:2b   ip-addresses: (none)
```

The symptom reads as an auth failure — "the standard user doesn't work" — but the
account was never the problem. There was no route to the login prompt.

Fleet state at the time, showing 8003 as the only guest missing the key:

| VMID | `ipconfig0` |
| --- | --- |
| 222 vbtpro | `ip=dhcp` |
| 224 jesse | `ip=dhcp` |
| 225 ai | `ip=192.0.2.25/24,gw=192.0.2.1` |
| 423 fin | `ip=192.0.2.23/24,gw=192.0.2.1` |
| **8003** | **`<none>`** |

## The change

```
qm set 8003 --ipconfig0 ip=dhcp
```

Verified: `template: 1 | ipconfig0: ip=dhcp | nameserver: 192.0.2.1 | ciuser: leif`.
Template flag intact; nothing else on 8003 touched.

## Why DHCP and not a static address

A static on a *template* hands every clone the same address — one working VM and a
collision for each one after it. DHCP is the only value that is correct for an
arbitrary number of unknown future clones.

## What this does not fix

`ansible/inventory/proxmox_tag.py:73-85` derives a host's address from `ipconfig0`, and
falls back to `SUBNET.vmid%100` whenever there is no literal `ip=<addr>`:

```python
match = re.search(r"(?:^|,)ip=(\d+\.\d+\.\d+\.\d+)", ipconfig)
if match:
    return match.group(1)
...
return f"{SUBNET}.{vmid % 100}"
```

`ip=dhcp` does not match. So a clone that takes the `claude_vms` tag is addressed by the
VMID-octet convention regardless of the lease DHCP actually gave it — Ansible will talk
to `192.0.2.<vmid%100>` and quietly reach the wrong host, or nothing.

**Getting a clone online and making it addressable by the inventory are two separate
fixes.** The template solves only the first. Any clone joining the fleet still needs:

```
qm set <vmid> --ipconfig0 ip=192.0.2.<last two digits>/24,gw=192.0.2.1
```

## Scope and rollback

Applies to clones taken after 2026-09-05 only; existing guests inherit nothing
retroactively. To revert: `qm set 8003 --delete ipconfig0`.
