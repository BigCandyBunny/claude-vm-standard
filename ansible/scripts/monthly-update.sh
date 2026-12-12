#!/bin/bash
# Wrapper that launchd invokes for the monthly estate patch run.
#
# Why a wrapper and not the playbook directly: launchd gives a job almost no
# environment. PATH is /usr/bin:/bin:/usr/sbin:/sbin, so ansible-playbook (in
# /opt/homebrew/bin) is not found; there is no working directory, so ansible.cfg
# and its inventory = inventory/proxmox_tag.py are never read; and there is no
# ssh-agent, so the key must be found on disk. All three are fixed here.
#
# Why launchd and not cron: cron skips a job outright if the machine is asleep
# at the scheduled minute. This one runs at 05:00 on the 1st — on a laptop that
# is a coin flip, and a silently skipped month is exactly the drift the playbook
# exists to catch. launchd runs a missed StartCalendarInterval job at next wake.
#
#   Install:   launchctl load -w ~/Library/LaunchAgents/no.justresults.vm-update.plist
#   Run now:   launchctl start no.justresults.vm-update
#   Uninstall: launchctl unload -w ~/Library/LaunchAgents/no.justresults.vm-update.plist
#   Log:       ~/Library/Logs/claude-vm-update.log
set -uo pipefail

# The control node's .env, before any default below is taken. launchd hands
# this job no environment, so this line is the only way .env reaches it.
# shellcheck source=load-env.sh
. "$(dirname "${BASH_SOURCE[0]}")/load-env.sh"
load_env

ANSIBLE_DIR="$HOME/projects/claude-vm-standard/ansible"
LOG="$HOME/Library/Logs/claude-vm-update.log"
# Appended, not prepended. Prepending put /opt/homebrew/bin's python3 ahead of
# the one `#!/usr/bin/env python3` resolves to interactively, which broke the
# inventory script — see MIN_HOSTS below. The inventory is stdlib-only now, so
# either would work, but the estate should not depend on PATH order twice.
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
export PATH

# A run that reaches no hosts must FAIL, not succeed quietly. Ansible treats
# "no hosts matched" as success: on 2026-08-01 a broken inventory produced a
# clean PLAY RECAP, exit 0, and zero VMs patched. Unattended, that is a month of
# undetected drift. Seven Linux guests exist; require most of them to resolve.
MIN_HOSTS="${FLEET_MIN_HOSTS:-5}"

# Ansible defaults to ~/.ssh/id_ed25519 only when no agent contradicts it; be
# explicit so the run does not depend on a login session's agent state.
export ANSIBLE_PRIVATE_KEY_FILE="${ANSIBLE_PRIVATE_KEY_FILE:-$HOME/.ssh/id_ed25519}"

# Rotate before appending rather than after, so the log we are about to write is
# never the one truncated. 1 MB is ~40 runs of full playbook output.
if [[ -f "$LOG" && $(wc -c <"$LOG") -gt 1048576 ]]; then
    mv -f "$LOG" "$LOG.1"
fi

{
    echo
    echo "===================================================================="
    echo "monthly update starting $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "===================================================================="
} >>"$LOG"

cd "$ANSIBLE_DIR" || {
    echo "FATAL: $ANSIBLE_DIR not found — nothing was patched" >>"$LOG"
    exit 1
}

fail() {
    echo "FATAL: $1" >>"$LOG"
    /usr/bin/osascript -e "display notification \"$1\" with title \"Monthly VM update FAILED\"" 2>/dev/null
    exit 1
}

# Preflight: prove the inventory resolves before touching anything. `--graph`
# output is one line per host under its group, so counting lines under
# @linux_vms is enough and needs no JSON parser.
hosts=$(ansible-inventory --graph linux_vms 2>>"$LOG" | grep -c '^  |--' || true)
echo "inventory resolved $hosts host(s) in linux_vms" >>"$LOG"
[[ "$hosts" -ge "$MIN_HOSTS" ]] ||
    fail "inventory resolved only $hosts host(s), expected >= $MIN_HOSTS — refusing to run, the estate was NOT patched"

# "$@" is passed through so the wrapper itself can be exercised — notably
#   .../monthly-update.sh --check
# which proves the launchd environment resolves (PATH, cwd, inventory, ssh key)
# without patching or rebooting anything. launchd passes no arguments.
ansible-playbook update.yml "$@" >>"$LOG" 2>&1
rc=$?

# The playbook is written to report rather than abort, so a non-zero rc here
# means something outside the per-host block failed (bad inventory, no PVE
# token, unparsable playbook) — i.e. the whole run did nothing. Say so loudly:
# a maintenance job that fails quietly is worse than no job at all.
if [[ $rc -ne 0 ]]; then
    echo "FATAL: ansible-playbook exited $rc — the estate was NOT patched" >>"$LOG"
    /usr/bin/osascript -e 'display notification "Estate was NOT patched — see ~/Library/Logs/claude-vm-update.log" with title "Monthly VM update FAILED"' 2>/dev/null
else
    echo "run finished $(date '+%Y-%m-%d %H:%M:%S %Z')" >>"$LOG"
fi

# gh on the control node. The VMs get theirs daily through unattended-upgrades;
# nothing does that for brew. Only on the scheduled run: arguments mean someone
# is exercising the playbook. Cleanup off, because its autoremove once took the
# python@ the launchd jobs pin. A failure is logged and leaves $rc alone: the
# watchdog reads this job's exit code as "the fleet was not patched", and its
# own "gh on bb" check is what says this one.
if [[ $# -eq 0 ]]; then
    if ! HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade gh >>"$LOG" 2>&1; then
        echo "FAILED: gh was NOT upgraded on the control node" >>"$LOG"
    fi
fi

exit $rc
