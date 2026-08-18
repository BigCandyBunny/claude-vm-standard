#!/usr/bin/env bash
# Wrapper that launchd invokes for the weekly Claude Code update.
#
# Why a wrapper and not the playbook directly — the same three reasons as
# vm-verify.sh and monthly-update.sh: launchd hands a job
# PATH=/usr/bin:/bin:/usr/sbin:/sbin, so ansible-playbook in /opt/homebrew/bin
# is not found; there is no working directory, so ansible.cfg and its
# `inventory = inventory/proxmox_tag.py` are never read; and there is no
# ssh-agent, so the key has to be named on disk.
#
# Why weekly and separate from update.yml: Claude Code ships several releases a
# week, so binding it to the monthly apt run let hosts sit a month behind — a
# 14-release spread across the fleet on 2026-08-18 is what prompted this. This
# touches only the tool, so it needs no serial:1 and no reboot window.
#
# Why no status file, unlike vm-verify.sh: this job's liveness is already
# asserted by its outcome. estate-watchdog.sh fails when the oldest host is more
# than CLAUDE_MAX_DRIFT releases behind the newest, so an updater that stops
# firing shows up as drift within a week or two. A second mechanism watching the
# first would be a check with nothing of its own to say.
#
#   Install:   launchctl load -w ~/Library/LaunchAgents/no.justresults.claude-update.plist
#   Run now:   launchctl start no.justresults.claude-update
#   Log:       ~/Library/Logs/claude-update.log
#
# Author: Leif Naess
set -uo pipefail

ANSIBLE_DIR="${CLAUDE_UPDATE_ANSIBLE_DIR:-$HOME/projects/claude-vm-standard/ansible}"
LOG="${CLAUDE_UPDATE_LOG:-$HOME/Library/Logs/claude-update.log}"

# Ansible counts "no hosts matched" as SUCCESS, so an expired Proxmox token
# yields a clean PLAY RECAP and exit 0 having updated nothing. Eight guests carry
# the claude_vms tag; require most of them to resolve before touching anything.
MIN_HOSTS="${CLAUDE_UPDATE_MIN_HOSTS:-5}"

export ANSIBLE_PRIVATE_KEY_FILE="${ANSIBLE_PRIVATE_KEY_FILE:-$HOME/.ssh/id_ed25519}"

mkdir -p "$(dirname "$LOG")" 2>/dev/null

# Rotate before appending, so the log about to be written is never the one
# truncated.
if [[ -f "$LOG" && $(wc -c <"$LOG") -gt 1048576 ]]; then
    mv -f "$LOG" "$LOG.1"
fi

{
    echo
    echo "===================================================================="
    echo "weekly claude update starting $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "===================================================================="
} >>"$LOG"

fail() {
    echo "FATAL: $1" >>"$LOG"
    /usr/bin/osascript -e "display notification \"$1\" with title \"Weekly Claude update FAILED\"" 2>/dev/null
    exit 1
}

cd "$ANSIBLE_DIR" || fail "$ANSIBLE_DIR not found — nothing was updated"

hosts=$(ansible-inventory --graph claude_vms 2>>"$LOG" | grep -c '^  |--' || true)
echo "inventory resolved $hosts host(s) in claude_vms" >>"$LOG"
[[ "$hosts" -ge "$MIN_HOSTS" ]] ||
    fail "inventory resolved only $hosts host(s), expected >= $MIN_HOSTS — refusing to run, nothing was updated"

# "$@" passes through so the wrapper can be exercised from a terminal
# (e.g. --limit vm-420). launchd passes no arguments.
out=$(ansible-playbook claude-update.yml "$@" 2>&1)
rc=$?
printf '%s\n' "$out" >>"$LOG"

# Read the damage from the PLAY RECAP, not from the exit code, which is one
# number for the whole run. Both buckets count: `failed` is a host whose claude
# did not end parseable, `unreachable` means its version is UNKNOWN — which is
# the same as unupdated for the purpose this job serves.
bad=$(printf '%s\n' "$out" \
        | awk '/failed=[1-9]|unreachable=[1-9]/ {print $1}' \
        | paste -sd, - | sed 's/,/, /g')

if [[ $rc -ne 0 || -n "$bad" ]]; then
    detail="claude-update exited $rc"
    [[ -n "$bad" ]] && detail="$detail; failed: $bad"
    [[ -z "$bad" && $rc -ne 0 ]] && detail="$detail; the play did not reach any host"
    echo "FAILED: $detail" >>"$LOG"
    /usr/bin/osascript -e "display notification \"$detail\" with title \"Weekly Claude update FAILED\"" 2>/dev/null
    # Never `exit "$rc"` here. Ansible can return 0 while the recap carries an
    # unreachable host, and exiting 0 after writing FAILED to the log is the
    # estate's own bug class: the record and the exit code disagree, and launchd
    # believes the exit code. Same shape as vm-verify.sh, which still has it.
    [[ $rc -eq 0 ]] && rc=1
    exit "$rc"
fi

echo "run finished $(date '+%Y-%m-%d %H:%M:%S %Z') — $hosts hosts, 0 failed" >>"$LOG"
exit 0
