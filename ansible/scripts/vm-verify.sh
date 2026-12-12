#!/usr/bin/env bash
# Wrapper that launchd invokes for the weekly fleet verify.
#
# Why a wrapper and not the playbook directly — the same three reasons as
# monthly-update.sh: launchd hands a job PATH=/usr/bin:/bin:/usr/sbin:/sbin, so
# ansible-playbook in /opt/homebrew/bin is not found; there is no working
# directory, so ansible.cfg and its `inventory = inventory/proxmox_tag.py` are
# never read; and there is no ssh-agent, so the key has to be named on disk.
#
# Why launchd and not cron: cron skips a job outright if the Mac is asleep at
# the scheduled minute. A weekly 05:30 Monday job on a machine that sleeps is a
# coin flip, and a silently skipped week is exactly the drift verify.yml exists
# to find. launchd runs a missed StartCalendarInterval job at next wake.
#
# And why a status file rather than just an exit code: launchd remembers the
# last exit code forever, so an agent that stopped firing three weeks ago still
# reports "last exit code = 0". That is indistinguishable from a green run this
# morning. The file's mtime is what makes the difference visible, and
# estate-watchdog.sh's check_fleet_verify is what looks.
#
#   Install:   launchctl load -w ~/Library/LaunchAgents/no.justresults.vm-verify.plist
#   Run now:   launchctl start no.justresults.vm-verify
#   Uninstall: launchctl unload -w ~/Library/LaunchAgents/no.justresults.vm-verify.plist
#   Log:       ~/Library/Logs/claude-vm-verify.log
#
# Author: Leif Naess
set -uo pipefail

# The control node's .env, before any default below is taken. launchd hands
# this job no environment, so this line is the only way .env reaches it.
# shellcheck source=load-env.sh
. "$(dirname "${BASH_SOURCE[0]}")/load-env.sh"
load_env

ANSIBLE_DIR="${VM_VERIFY_ANSIBLE_DIR:-$HOME/projects/claude-vm-standard/ansible}"
LOG="${VM_VERIFY_LOG:-$HOME/Library/Logs/claude-vm-verify.log}"
STATUS="${VM_VERIFY_STATUS:-$HOME/.vm-verify-status}"

# Appended, not prepended — same reasoning as monthly-update.sh: prepending puts
# /opt/homebrew/bin's python3 ahead of the one `#!/usr/bin/env python3` resolves
# to, and the inventory script is the thing that breaks.
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
export PATH

# The floor that makes this job worth having. Ansible counts "no hosts matched"
# as success, so an expired Proxmox token yields a clean PLAY RECAP and exit 0 —
# and for a VERIFIER that is the worst failure shape in the estate: every Monday
# it would report the fleet healthy having examined no host at all. Ten Linux
# guests exist; require most of them to resolve.
MIN_HOSTS="${VM_VERIFY_MIN_HOSTS:-${FLEET_MIN_HOSTS:-5}}"

export ANSIBLE_PRIVATE_KEY_FILE="${ANSIBLE_PRIVATE_KEY_FILE:-$HOME/.ssh/id_ed25519}"

stamp() { date '+%Y-%m-%d %H:%M'; }

# record <OK|FAIL> <detail> — one line, first word is the verdict, and it is
# written on EVERY path out of this script including the refusals. A run that
# fails without recording anything looks exactly like a job that never fired,
# and the watchdog would then report the wrong diagnosis with total confidence.
record() {
    printf '%s %s · %s\n' "$1" "$(stamp)" "$2" >"$STATUS"
}

mkdir -p "$(dirname "$LOG")" 2>/dev/null

# Rotate before appending, so the log about to be written is never the one
# truncated. 1 MB is many runs of full playbook output.
if [[ -f "$LOG" && $(wc -c <"$LOG") -gt 1048576 ]]; then
    mv -f "$LOG" "$LOG.1"
fi

{
    echo
    echo "===================================================================="
    echo "weekly fleet verify starting $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "===================================================================="
} >>"$LOG"

fail() {
    echo "FATAL: $1" >>"$LOG"
    record FAIL "$1"
    /usr/bin/osascript -e "display notification \"$1\" with title \"Weekly fleet verify FAILED\"" 2>/dev/null
    exit 1
}

cd "$ANSIBLE_DIR" || fail "$ANSIBLE_DIR not found — nothing was verified"

# The agent also runs at load, because launchd catches up a missed Monday 05:30
# after sleep and not after a power-off. At login the network may not be up, and
# the floor below would then record "0 host(s)" as the week's verdict — a FAIL
# that cannot change until the job fires again. So an inventory under the floor
# is asked again, for a bounded time, before it is believed. A dead Proxmox
# token still fails; it fails five minutes later than it used to.
WAIT="${VM_VERIFY_WAIT:-300}"
WAIT_STEP="${VM_VERIFY_WAIT_STEP:-10}"

count_hosts() {
    ansible-inventory --graph linux_vms 2>>"$LOG" | grep -c '^  |--' || true
}

hosts=$(count_hosts)
waited=0
while [[ "$hosts" -lt "$MIN_HOSTS" && "$waited" -lt "$WAIT" ]]; do
    sleep "$WAIT_STEP"
    waited=$(( waited + (WAIT_STEP > 0 ? WAIT_STEP : 1) ))
    hosts=$(count_hosts)
done
echo "inventory resolved $hosts host(s) in linux_vms (waited ${waited}s)" >>"$LOG"
[[ "$hosts" -ge "$MIN_HOSTS" ]] ||
    fail "inventory resolved only $hosts host(s), expected >= $MIN_HOSTS — refusing to run, the fleet was NOT verified"

# "$@" passes through so the wrapper itself can be exercised from a terminal
# (e.g. --limit vm-420) to prove the launchd environment resolves. launchd
# passes no arguments.
out=$(ansible-playbook verify.yml "$@" 2>&1)
rc=$?
printf '%s\n' "$out" >>"$LOG"

# The hosts that did not come back clean, read from the PLAY RECAP rather than
# from the exit code, which is a single number for the whole run. Both buckets
# count: `failed` is a broken standard, and `unreachable` means the standard on
# that host is UNKNOWN — which is the same as unverified, and the reason this
# job exists. A recap line is `vm-225 : ok=12 changed=0 unreachable=0 failed=1 ...`.
# `localhost` is the one play that runs on bb, the check that no VM reaches another.
bad=$(printf '%s\n' "$out" \
        | awk '/failed=[1-9]|unreachable=[1-9]/ {print $1}' \
        | sed 's/^localhost$/VM isolation/' \
        | paste -sd, - | sed 's/,/, /g')

if [[ $rc -ne 0 || -n "$bad" ]]; then
    # A non-zero rc with an empty recap is its own case: the playbook never got
    # as far as a host (unparsable YAML, no PVE token, bad ansible.cfg). Saying
    # "0 hosts failed" there would be true and useless.
    detail="verify exited $rc"
    [[ -n "$bad" ]] && detail="$detail; failed: $bad"
    [[ -z "$bad" && $rc -ne 0 ]] && detail="$detail; the play did not reach any host"
    echo "FAILED: $detail" >>"$LOG"
    record FAIL "$detail"
    /usr/bin/osascript -e "display notification \"$detail\" with title \"Weekly fleet verify FAILED\"" 2>/dev/null
    # Never `exit "$rc"` bare. Ansible does not always signal a bad host through
    # its exit status, so rc can be 0 with `failed=1` sitting in the recap — and
    # exiting 0 having just written FAIL to the status file makes the record and
    # the exit code disagree. launchd believes the exit code, so the week would
    # read green while the file said otherwise. Found in claude-update.sh first,
    # 2026-08-18, which was copied from this script.
    [[ $rc -eq 0 ]] && rc=1
    exit "$rc"
fi

record OK "$hosts hosts, 0 failed"
echo "run finished $(date '+%Y-%m-%d %H:%M:%S %Z') — $hosts hosts, 0 failed" >>"$LOG"
exit 0
