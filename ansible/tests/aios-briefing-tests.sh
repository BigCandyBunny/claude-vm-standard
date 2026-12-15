#!/usr/bin/env zsh
# Tests for the watchdog's "aios briefing" check.
#
# The AIS-OS morning briefing (no.justresults.aios-briefing, 06:00) did not run
# from 2026-12-12 to 2026-12-15: bb was powered off over 06:00 each morning, and
# launchd does not catch up a calendar job after a power-off. The watchdog said
# `ok aios-briefing` all four mornings, because check_agent reads the exit code,
# and `last exit code` keeps the last success for ever.
#
# So the check judges the record the job leaves, briefings/<date>.md, against
# the most recent 06:00 slot. Login runs the briefing's catch-up and the
# watchdog's catch-up together, so a briefing still being written is waited for,
# boundedly, rather than reported as missed.
#
# check_aios_briefing and last_scheduled_slot are extracted from the watchdog
# with sed, so the tests cannot drift from the code that runs. No fleet needed.
#
# Run: ansible/tests/aios-briefing-tests.sh
set -uo pipefail

export CLAUDE_VM_ENV_FILE=/dev/null

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

zmodload zsh/datetime
epoch() { local e; strftime -r -s e '%Y-%m-%d %H:%M' "$1"; print -r -- "$e"; }

print -r -- "Tests for the watchdog's aios briefing check"
print -r -- ""

# A function that cannot be extracted is a FAIL on every case below, not an
# early exit: the suite must say what is missing, case by case.
for fn in last_scheduled_slot check_aios_briefing; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$WATCHDOG")"
  typeset -f $fn >/dev/null || {
    bad "extract $fn" "not found in $WATCHDOG"
    eval "$fn() { return 99; }"
  }
done
BRIEFING_SCHEDULE=$(sed -n 's/^BRIEFING_SCHEDULE="${WATCHDOG_BRIEFING_SCHEDULE:-\([0-9:]*\)}".*/\1/p' "$WATCHDOG" | head -1)
[[ "$BRIEFING_SCHEDULE" == "06:00" ]] \
  && ok "the briefing slot defaults to 06:00" \
  || bad "briefing slot" "declared as '${BRIEFING_SCHEDULE}'"
BRIEFING_SCHEDULE=06:00
# The watchdog's own slot, as in production: the briefing check must not judge
# against it (see the 06:20 case).
SCHEDULE=06:40

BRIEFINGS="$TMP/briefings"
BRIEFING_WAIT=2
BRIEFING_POLL=1
# Nothing running, unless a case says otherwise.
briefing_running() { return 1; }

reset() { rm -rf "$BRIEFINGS"; mkdir -p "$BRIEFINGS"; }
brief() { print -r -- "# Briefing — $1" >"$BRIEFINGS/$1.md"; }

# expect <name> <now> <0|1> <substring>
expect() {
  local name="$1" now="$2" want="$3" sub="$4" out rc
  out=$(check_aios_briefing "$(epoch "$now")"); rc=$?
  if (( (rc == 0) == (want == 0) )) && [[ "$out" == *"$sub"* ]]; then
    ok "$name ($out)"
  else
    bad "$name" "rc=$rc out=$out"
  fi
}

# --- 1. after the slot, today's briefing decides -----------------------------
reset; brief 2026-12-14; brief 2026-12-15
expect "after 06:00, today's briefing present" "2026-12-15 10:12" 0 "2026-12-15.md"

reset; brief 2026-12-11
expect "after 06:00, today's missing: the slot was missed, and the newest is named" \
  "2026-12-15 10:12" 1 "no briefing for 2026-12-15"
out=$(check_aios_briefing "$(epoch '2026-12-15 10:12')")
[[ "$out" == *"2026-12-11.md"* ]] && ok "the newest briefing is named ($out)" \
  || bad "newest named" "$out"

# A day-old briefing is not today's: a 26 h age bound would have passed this.
reset; brief 2026-12-14
expect "yesterday's 06:01 briefing does not cover today's slot" "2026-12-15 06:40" 1 \
  "no briefing for 2026-12-15"

# Between the briefing's slot and the watchdog's: today's slot is the one.
reset; brief 2026-12-14
expect "at 06:20 the briefing's slot, not the watchdog's 06:40, is judged" \
  "2026-12-15 06:20" 1 "no briefing for 2026-12-15"

# The newest NON-EMPTY dated file is named, and the log is pointed at, because
# a run whose briefing.py failed leaves the same evidence as a run that never was.
reset; brief 2026-12-10; brief 2026-12-12; : >"$BRIEFINGS/2026-12-13.md"
expect "the newest non-empty briefing is named" "2026-12-15 10:12" 1 "newest: 2026-12-12.md"
expect "the failure points at the job's log" "2026-12-15 10:12" 1 "aios-briefing.log"

# --- 2. before the slot, yesterday's slot is the one ------------------------
reset; brief 2026-12-14
expect "before 06:00, yesterday's briefing covers the last slot" "2026-12-15 05:30" 0 \
  "2026-12-14.md"
reset; brief 2026-12-13
expect "before 06:00, yesterday's missing is a miss" "2026-12-15 05:30" 1 \
  "no briefing for 2026-12-14"

# --- 3. a run in progress is waited for -------------------------------------
# The login race: the briefing's catch-up writes the file while this check runs.
reset; brief 2026-12-14
briefing_running() { brief 2026-12-15; return 0; }
expect "a run in progress that finishes is waited for" "2026-12-15 10:12" 0 "2026-12-15.md"

reset; brief 2026-12-14
briefing_running() { return 0; }
expect "a run still going after the wait is a miss, and says so" "2026-12-15 10:12" 1 \
  "still running"
briefing_running() { return 1; }

# --- 4. degenerate records ---------------------------------------------------
reset; : >"$BRIEFINGS/2026-12-15.md"
expect "an empty briefing is not a briefing" "2026-12-15 10:12" 1 "no briefing for 2026-12-15"

rm -rf "$BRIEFINGS"
expect "no briefings directory is a failure, named" "2026-12-15 10:12" 1 \
  "no briefings directory"

reset
expect "no briefing ever written says none" "2026-12-15 10:12" 1 "newest: none"

# --- 5. wiring ---
grep -q 'pgrep -f "${BRIEFINGS:h}/scripts/morning-briefing.sh"' "$WATCHDOG" \
  && ok "a run in progress is matched by the script's full path" \
  || bad "pgrep pattern" "not the full script path"------------------------------------------------------------
grep -q '^  check "aios briefing" check_aios_briefing$' "$WATCHDOG" \
  && ok "run_checks calls the check" || bad "wiring" "run_checks does not call check_aios_briefing"
grep -q '"aios briefing" aios-briefing' "$WATCHDOG" \
  && ok "REMEDY names aios-briefing as the owning job" || bad "remedy" "no REMEDY entry"
sed -n '/^run_checks() {/,/^}/p' "$WATCHDOG" | grep -q 'aios-briefing-catchup' \
  && ok "the catch-up agent is in the agent list" || bad "agent list" "aios-briefing-catchup missing"

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
