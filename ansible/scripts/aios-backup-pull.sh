#!/bin/zsh
# Pull the aios database backups from vm-229 (vm-428 until 2026-12-07) to bb, so losing that VM does not
# lose its backups. launchd job: no.justresults.aios-backup-pull.
#
# The pull direction is not a style choice: the aios host holds no ssh credential
# for bb (vm-428, verified 2026-08-10, "Permission denied (publickey)"), while bb holds keys
# for the whole fleet. Pushing would mean provisioning a new key in the wrong
# direction -- a backup host the backed-up host can write to is also a backup
# host that a compromise of that VM can erase.
#
# Loud on absence: rsync exits 0 when it faithfully copies nothing, so success
# is asserted on a dump that is actually here and actually recent.
#
# Author: Leif Naess

set -u

# The LAN prefix comes from load_env (~/.config/lan-prefix): no address in code.
. "${0:A:h}/load-env.sh"
load_env
SRC_HOST="${AIOS_BACKUP_SRC:-leif@${LAN_PREFIX:-}.29}"
SRC_DIR="backups/aios/"
# AIOS_BACKUP_DEST is the tests' override; AIOS_MIRROR_DIR is the .env key the
# watchdog reads too. One name each: load_env's `set -a` would let a .env key
# spelled like the override overwrite it.
DEST="${AIOS_BACKUP_DEST:-${AIOS_MIRROR_DIR:-$HOME/backups/aios-mirror}}"
MAX_AGE_HOURS="${AIOS_BACKUP_MAX_AGE_HOURS:-36}"

log() { print -r -- "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

notify() {
  [[ -n "${AIOS_NO_NOTIFY:-}" ]] && return 0
  /usr/bin/osascript -e "display notification \"$1\" with title \"$2\"" 2>/dev/null
}

fail() {
  log "FAILED: $1"
  notify "$1" "aios backup pull FAILED"
  exit 1
}

# Without a prefix the wait below would spend 300 s on "leif@.28" and say only
# that nothing answered. Through fail(), so it logs and notifies like any other.
if [[ -z "${AIOS_BACKUP_SRC:-}" ]] && ! prefix_verdict=$(check_lan_prefix); then
  fail "$prefix_verdict"
fi

# The agent also runs at load, because launchd catches up a missed 06:12 after
# sleep and not after a power-off: bb was shut down over the slot on 2026-10-11,
# the pull never ran, and the mirror reached 35 h of a 36 h limit while that
# morning's dump sat on vm-428. A pull is idempotent, so "at load" needs no
# decision about whether one was missed — it needs patience, since at login the
# network may not be up, and a pull that fails then leaves `last exit code 1` on
# the agent until the next morning. Bounded: a source that is really down still
# fails, five minutes later than it used to.
#
# An ARRAY so the tests can stub it, the same way the watchdog's SSH is.
typeset -a PROBE
PROBE=(ssh -o BatchMode=yes -o ConnectTimeout=5)
WAIT_LIMIT="${AIOS_BACKUP_WAIT:-300}"

wait_for_source() {
  local limit="${AIOS_BACKUP_WAIT:-300}" step="${AIOS_BACKUP_WAIT_STEP:-10}" waited=0
  until "${PROBE[@]}" "$SRC_HOST" true >/dev/null 2>&1; do
    (( waited >= limit )) && return 1
    sleep "$step"
    waited=$(( waited + (step > 0 ? step : 1) ))
  done
}

mkdir -p "$DEST" || fail "cannot create $DEST"

wait_for_source ||
  fail "no answer from ${SRC_HOST} within ${WAIT_LIMIT}s -- nothing was pulled"

log "pulling from ${SRC_HOST}:${SRC_DIR}"
if ! /usr/bin/rsync -az --timeout=120 -e "ssh -o BatchMode=yes -o ConnectTimeout=20" \
      "${SRC_HOST}:${SRC_DIR}" "$DEST/" 2>/tmp/aios-pull.err; then
  fail "rsync failed: $(</tmp/aios-pull.err)"
fi

# rsync exiting 0 says the transfer worked, not that there was anything to
# transfer. An empty or stale mirror is the failure this check exists for.
newest=$(/usr/bin/find "$DEST" -maxdepth 1 -name 'aios-*.dump' -type f | sort | tail -1)
[[ -n "$newest" ]] || fail "rsync succeeded but no dump is present in $DEST"
[[ -s "$newest" ]] || fail "newest dump is empty: $newest"

age_hours=$(( ( $(date +%s) - $(stat -f %m "$newest") ) / 3600 ))
if (( age_hours > MAX_AGE_HOURS )); then
  fail "newest dump is ${age_hours}h old (limit ${MAX_AGE_HOURS}h) -- backups on vm-229 have stopped"
fi

count=$(/usr/bin/find "$DEST" -maxdepth 1 -name 'aios-*.dump' | wc -l | tr -d ' ')
log "OK: $count dump(s) mirrored, newest $(basename "$newest") (${age_hours}h old)"
exit 0
