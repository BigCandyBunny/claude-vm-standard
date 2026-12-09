#!/usr/bin/env zsh
# Tests for where the aios mirror lives, and for the watchdog check that reads it.
#
# The pull wrote to `${AIOS_BACKUP_DEST:-$HOME/backups/aios-mirror}` while the
# watchdog's "aios dump mirrored" check hardcoded `$HOME/backups/aios-mirror`
# in an inline `bash -c`. Moving the mirror off bb's internal disk by setting
# the pull's variable would have left the watchdog looking at the old place,
# and reporting "no dump in the mirror" about a backup that was fine. One fact,
# one place: AIOS_MIRROR_DIR in .env, read by both. The check is extracted from
# the watchdog with sed rather than copied, so the suite cannot drift from the
# thing that runs.
#
# AIOS_BACKUP_DEST stays the pull's test override and WATCHDOG_AIOS_MIRROR the
# watchdog's: load_env sources .env with `set -a`, so a .env key named like an
# override would overwrite the override.
#
# No fleet: the source is an address that cannot answer.
#
# Run: ansible/tests/aios-mirror-dir-tests.sh
set -uo pipefail

# bb's ~/.zshenv loads .env into every shell, so the caller already exports
# AIOS_MIRROR_DIR, and the "no .env" cases measured that instead of the default.
unset AIOS_MIRROR_DIR AIOS_BACKUP_DEST WATCHDOG_AIOS_MIRROR

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
PULL="$HERE/../scripts/aios-backup-pull.sh"
EXAMPLE="$HERE/../../.env.example"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT

# --- 1. the watchdog check -------------------------------------------------
print -r -- "## check_aios_mirror"

eval "$(sed -n '/^check_aios_mirror() {/,/^}/p' "$WATCHDOG")"
if ! typeset -f check_aios_mirror >/dev/null; then
  bad "extract" "no check_aios_mirror() in $WATCHDOG — the checks below did not run"
else

AIOS_MIRROR="$TMP/m1"
mkdir -p "$AIOS_MIRROR"
print -r -- dump >"$AIOS_MIRROR/aios-2026-12-09_0317.dump"
out=$(check_aios_mirror 2>&1); rc=$?
(( rc == 0 )) && [[ "$out" == *"aios-2026-12-09_0317.dump"* ]] \
  && ok "a fresh dump passes and is named ($out)" \
  || bad "fresh dump" "rc=$rc out=$out"

# The volume holding the mirror is not mounted: the directory itself is gone.
AIOS_MIRROR="$TMP/not-mounted/aios-mirror"
out=$(check_aios_mirror 2>&1); rc=$?
(( rc != 0 )) && [[ "$out" == *"missing"* && "$out" == *"$AIOS_MIRROR"* ]] \
  && ok "a missing mirror directory fails and names it ($out)" \
  || bad "missing directory" "rc=$rc out=$out"

AIOS_MIRROR="$TMP/m2"
mkdir -p "$AIOS_MIRROR"
out=$(check_aios_mirror 2>&1); rc=$?
(( rc != 0 )) && [[ "$out" == *"no dump"* ]] \
  && ok "a directory with no dump fails ($out)" \
  || bad "no dump" "rc=$rc out=$out"

AIOS_MIRROR="$TMP/m3"
mkdir -p "$AIOS_MIRROR"
: >"$AIOS_MIRROR/aios-2026-12-09_0317.dump"
out=$(check_aios_mirror 2>&1); rc=$?
(( rc != 0 )) && [[ "$out" == *"empty"* ]] \
  && ok "an empty newest dump fails ($out)" \
  || bad "empty dump" "rc=$rc out=$out"

AIOS_MIRROR="$TMP/m4"
mkdir -p "$AIOS_MIRROR"
print -r -- dump >"$AIOS_MIRROR/aios-2026-12-07_0317.dump"
# BSD date on bb, GNU on the CI runner; both run this suite.
if date -v-1H '+%Y' >/dev/null 2>&1; then
  touch -t "$(date -v-40H '+%Y%m%d%H%M')" "$AIOS_MIRROR/aios-2026-12-07_0317.dump"
else
  touch -d "@$(( $(date +%s) - 40 * 3600 ))" "$AIOS_MIRROR/aios-2026-12-07_0317.dump"
fi
out=$(check_aios_mirror 2>&1); rc=$?
(( rc != 0 )) && [[ "$out" == *"old"* ]] \
  && ok "a dump older than 36 h fails ($out)" \
  || bad "stale dump" "rc=$rc out=$out"

# A directory that exists but cannot be listed (a TCC denial on an external
# volume, a wrong mode) is not "no dump": that verdict points at vm-229.
AIOS_MIRROR="$TMP/m5"
mkdir -p "$AIOS_MIRROR" && print -r -- dump >"$AIOS_MIRROR/aios-2026-12-09_0317.dump"
chmod 000 "$AIOS_MIRROR"
out=$(check_aios_mirror 2>&1); rc=$?
chmod 755 "$AIOS_MIRROR"
(( rc != 0 )) && [[ "$out" == *"cannot read"* && "$out" != *"no dump"* ]] \
  && ok "an unreadable mirror fails as unreadable ($out)" \
  || bad "unreadable mirror" "rc=$rc out=$out"

# GNU stat, as on the CI runner: -c works, and -f means --file-system, which
# answers with text rather than failing. The check must take the number.
AIOS_MIRROR="$TMP/m1"
# The dump was written moments ago, so "now" is its mtime to the hour; no real
# stat is called, because the runner's would be the GNU one being imitated.
stat() {
  if [[ "$1" == -c ]]; then date +%s
  else print -r -- "  File: \"$3\"  ID: 1 Namelen: 255 Type: ext2/ext3"; fi
}
out=$(check_aios_mirror 2>&1); rc=$?
unfunction stat
(( rc == 0 )) && [[ "$out" == *"aios-2026-12-09_0317.dump 0h"* ]] \
  && ok "under GNU stat the age is still read ($out)" \
  || bad "GNU stat" "rc=$rc out=$out"

fi

# The function is extracted, so it alone proves nothing about the report: the
# hardcoded path lived at the call site, and only this catches it coming back.
grep -qE '^ *check "aios dump mirrored < 36h" check_aios_mirror$' "$WATCHDOG" \
  && ok "the watchdog's report calls check_aios_mirror" \
  || bad "call site" "no 'check \"aios dump mirrored < 36h\" check_aios_mirror' line in $WATCHDOG"

# --- 2. one location, read by both ------------------------------------------
print -r -- ""
print -r -- "## AIOS_MIRROR_DIR"

grep -q '^AIOS_MIRROR_DIR=' "$EXAMPLE" \
  && ok ".env.example declares AIOS_MIRROR_DIR, so check_env_file holds bb's .env to it" \
  || bad ".env.example" "no AIOS_MIRROR_DIR= line"

print -r -- "AIOS_MIRROR_DIR=\"$TMP/from-env\"" >"$TMP/env"

# The watchdog's resolution, taken from the script and run after load_env.
resolve_watchdog() {
  ( . "$HERE/../scripts/load-env.sh" && load_env
    eval "$(grep -E '^AIOS_MIRROR=' "$WATCHDOG")"
    print -r -- "${AIOS_MIRROR:-}" )
}
got=$(CLAUDE_VM_ENV_FILE="$TMP/env" resolve_watchdog)
[[ "$got" == "$TMP/from-env" ]] \
  && ok "the watchdog reads the mirror from .env" \
  || bad "watchdog from .env" "got '$got'"
got=$(CLAUDE_VM_ENV_FILE="$TMP/env" WATCHDOG_AIOS_MIRROR="$TMP/override" resolve_watchdog)
[[ "$got" == "$TMP/override" ]] \
  && ok "WATCHDOG_AIOS_MIRROR beats .env" \
  || bad "watchdog override" "got '$got'"
got=$(CLAUDE_VM_ENV_FILE="$TMP/no-such-env" resolve_watchdog)
[[ "$got" == "$HOME/backups/aios-mirror" ]] \
  && ok "no .env: the watchdog keeps the tracked default" \
  || bad "watchdog default" "got '$got'"

# The pull, through the real script. 192.0.2.1 (TEST-NET-1) cannot answer, and
# the script creates its destination before it waits — so the directory that
# appears is the one it resolved.
pull() {
  AIOS_BACKUP_SRC="nobody@192.0.2.1" AIOS_BACKUP_WAIT=0 AIOS_NO_NOTIFY=1 \
    CLAUDE_VM_ENV_FILE="$TMP/env" "$PULL" 2>&1
}
pull >/dev/null
[[ -d "$TMP/from-env" ]] \
  && ok "the pull writes to the mirror named in .env" \
  || bad "pull from .env" "$TMP/from-env was not created"
AIOS_BACKUP_DEST="$TMP/pull-override" pull >/dev/null
[[ -d "$TMP/pull-override" ]] \
  && ok "AIOS_BACKUP_DEST still beats .env" \
  || bad "pull override" "$TMP/pull-override was not created"

# An unmounted volume: its mount point is gone and /Volumes is root's, so the
# pull must refuse rather than recreate the mirror somewhere else.
mkdir -p "$TMP/volumes" && chmod 555 "$TMP/volumes"
out=$(AIOS_BACKUP_DEST="$TMP/volumes/Backups/aios-mirror" pull); rc=$?
(( rc != 0 )) && [[ "$out" == *"cannot create"* ]] && [[ ! -e "$TMP/volumes/Backups" ]] \
  && ok "an unwritable mount point fails the pull loudly" \
  || bad "unmounted volume" "rc=$rc out=${out:0:200}"

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
