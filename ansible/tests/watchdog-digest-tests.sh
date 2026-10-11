#!/usr/bin/env bash
# Tests for scripts/hermes-watchdog-digest.sh — the vm-225 side of the watchdog.
#
# The digest runs at 07:00 UTC and bb's watchdog at 06:40 Oslo, so a report
# that arrived this morning is one to two and a half hours old when it is read.
# The staleness bound was 30 h. On 2026-10-11 bb was powered off over 06:40,
# no report arrived, and the one on disk was yesterday's at 26 h: inside the
# bound. So the digest treated a day-old file as today's news — a clean one
# would have been silence, and one with findings is re-delivered as if current.
# Either way the phone never learns the watchdog did not run.
#
# A bound has two ways to be wrong, and both are pinned: yesterday's report
# must be stale, and this morning's must not be.
#
# Needs only bash, python3 and a temp directory: HOME is a fixture.
#
# Usage: ansible/tests/watchdog-digest-tests.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
DIGEST="scripts/hermes-watchdog-digest.sh"
WORK="$(mktemp -d)"
PASS=0
FAIL=0

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

[ -f "$DIGEST" ] || { echo "FAIL  $DIGEST not found"; exit 1; }

TODAY=$(date +%u)
OTHER_DAY=$(( TODAY % 7 + 1 ))

PROBLEM_REPORT='*Estate watchdog — 2 PROBLEM(S)*
2026-10-10 06:40 · 38 checks

the findings of that morning'
CLEAN_REPORT='*Estate watchdog — all clear*
2026-10-11 06:40 · 40 checks, 0 problems'

# run_digest <name> <content|MISSING|EMPTY> <age in minutes> <heartbeat dow>
run_digest() {
  local home="$WORK/$1"
  mkdir -p "$home/.hermes"
  case "$2" in
    MISSING) ;;
    EMPTY)   : >"$home/.hermes/estate-watchdog.md" ;;
    *)       printf '%s\n' "$2" >"$home/.hermes/estate-watchdog.md" ;;
  esac
  [ "$2" = MISSING ] || python3 -c 'import os, sys, time
t = time.time() - int(sys.argv[2]) * 60
os.utime(sys.argv[1], (t, t))' "$home/.hermes/estate-watchdog.md" "$3"
  HOME="$home" WATCHDOG_HEARTBEAT_DOW="$4" bash "$DIGEST" 2>&1
}

pass() { printf 'PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL  %s\n      %s\n' "$1" "$2"; FAIL=$((FAIL + 1)); }

echo "Tests for scripts/hermes-watchdog-digest.sh"
echo

# --- a missed morning ------------------------------------------------------
# 26 h 20 min: yesterday's 06:40 report, read at today's 09:00.
out=$(run_digest missed-clean "$CLEAN_REPORT" 1580 "$OTHER_DAY")
if grep -qF "REPORT IS STALE" <<<"$out"; then
  pass "yesterday's clean report is stale, not a quiet morning"
else
  fail "missed morning, clean report" "expected REPORT IS STALE, got: ${out:-(silence)}"
fi

out=$(run_digest missed-problem "$PROBLEM_REPORT" 1580 "$OTHER_DAY")
if grep -qF "REPORT IS STALE" <<<"$out" && ! grep -qF "the findings of that morning" <<<"$out"; then
  pass "yesterday's findings are not re-delivered as today's"
else
  fail "missed morning, report with findings" "got: $(head -1 <<<"${out:-(silence)}")"
fi

# --- this morning's report is NOT stale -------------------------------------
# 2 h 20 min is the normal age in summer. 5 h covers a watchdog that ran late.
out=$(run_digest fresh-problem "$PROBLEM_REPORT" 140 "$OTHER_DAY")
if grep -qF "the findings of that morning" <<<"$out" && ! grep -qF "STALE" <<<"$out"; then
  pass "this morning's findings are delivered"
else
  fail "fresh report with findings" "got: $(head -1 <<<"${out:-(silence)}")"
fi

out=$(run_digest late-problem "$PROBLEM_REPORT" 300 "$OTHER_DAY")
if grep -qF "the findings of that morning" <<<"$out" && ! grep -qF "STALE" <<<"$out"; then
  pass "a report five hours old is still this morning's"
else
  fail "late report" "got: $(head -1 <<<"${out:-(silence)}")"
fi

# The one legitimate silence.
out=$(run_digest fresh-clean "$CLEAN_REPORT" 140 "$OTHER_DAY")
if [ -z "$out" ]; then
  pass "a fresh clean report on a non-heartbeat day is silence"
else
  fail "fresh clean report" "expected silence, got: $(head -1 <<<"$out")"
fi

out=$(run_digest heartbeat "$CLEAN_REPORT" 140 "$TODAY")
if grep -qF "all clear" <<<"$out"; then
  pass "a fresh clean report on heartbeat day is delivered"
else
  fail "heartbeat" "got: ${out:-(silence)}"
fi

# --- the other ways bb can go quiet -----------------------------------------
out=$(run_digest missing MISSING 0 "$OTHER_DAY")
if grep -qF "NO REPORT ARRIVED" <<<"$out"; then
  pass "a missing report speaks"
else
  fail "missing report" "got: ${out:-(silence)}"
fi

out=$(run_digest empty EMPTY 140 "$OTHER_DAY")
if grep -qF "REPORT IS EMPTY" <<<"$out"; then
  pass "an empty report speaks"
else
  fail "empty report" "got: ${out:-(silence)}"
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
