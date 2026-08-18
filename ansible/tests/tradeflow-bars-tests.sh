#!/usr/bin/env zsh
# Tests for the trade-flow bar-count check.
#
# The nightly on .22 (tradeflow-lake-refresh.timer, 23:01) is the estate's only
# data ingestion, and its failure mode is the one this repo keeps meeting: it
# exits 0 having written nothing. A total row count alone cannot tell a healthy
# estate from one whose ingestion died a month ago -- 1,215,648 bars reads the
# same either way -- so the check reports the DELTA against the previous run and
# refuses to treat an absent or unreadable count as zero.
#
# check_tradeflow_bars is extracted from the watchdog with sed rather than
# copied, so the tests cannot drift from the thing that runs -- same technique as
# openrouter-credit-tests.sh. The ssh hop is stubbed, so this suite needs no
# fleet and no network, which is why it belongs in `make check`.
#
# Run: ansible/tests/tradeflow-bars-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

eval "$(sed -n '/^check_tradeflow_bars() {/,/^}/p' "$WATCHDOG")"
typeset -f check_tradeflow_bars >/dev/null || {
  print -r -- "could not extract check_tradeflow_bars from $WATCHDOG"; exit 1; }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# The stub stands in for the ssh hop: STUB_OUT is what .22 would have printed,
# STUB_RC its exit status.
STUB_OUT=""
STUB_RC=0
tf_stub() { print -r -- "$STUB_OUT"; return $STUB_RC }
typeset -a SSH
SSH=(tf_stub)
VM222="leif@stub"
TRADEFLOW_STATE="$TMP/.tradeflow-bars-state"

print -r -- "Tests for check_tradeflow_bars"
print -r -- ""

# --- 1. first run: no baseline, must pass and say so -----------------------
rm -f "$TRADEFLOW_STATE"
STUB_OUT='1215648|15660|2026-08-17 21:55:00+02|success'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc == 0 )) && [[ "$out" == *"1215648"* && "$out" == *"15660"* && "$out" == *baseline* ]]; then
  ok "first run reports both counts and names itself a baseline ($out)"
else
  bad "first run" "rc=$rc out=$out"
fi

# --- 2. the state file is written, or every run is a first run -------------
if [[ -s "$TRADEFLOW_STATE" ]] && grep -q "1215648" "$TRADEFLOW_STATE"; then
  ok "the run records its counts for next time"
else
  bad "state persisted" "state=$(cat "$TRADEFLOW_STATE" 2>/dev/null)"
fi

# --- 3. a normal session: exactly one day of bars added --------------------
# 78 five-minute bars x 27 symbols = 2106, and one daily bar each = 27. This is
# the shape of a healthy Tuesday morning report.
STUB_OUT='1217754|15687|2026-08-18 21:55:00+02|success'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc == 0 )) && [[ "$out" == *"+2106"* && "$out" == *"+27"* ]]; then
  ok "a normal session reports the delta added ($out)"
else
  bad "delta reported" "rc=$rc out=$out"
fi

# --- 4. a weekend: nothing added is NOT a failure --------------------------
# The watchdog runs daily including Sunday. A check that fires every weekend is
# a permanent false alarm, which is how real alerts get ignored.
STUB_OUT='1217754|15687|2026-08-18 21:55:00+02|success'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc == 0 )) && [[ "$out" == *"+0"* ]]; then
  ok "an unchanged count passes and shows +0 rather than staying silent ($out)"
else
  bad "weekend" "rc=$rc out=$out"
fi

# --- 5. a count going BACKWARDS is data loss -------------------------------
STUB_OUT='1000000|15687|2026-08-18 21:55:00+02|success'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )) && [[ "$out" == *"LOST"* ]]; then
  ok "bars_5min going backwards fails ($out)"
else
  bad "min5 regression" "rc=$rc out=$out"
fi

# --- 6. the same, for bars_daily ------------------------------------------
printf '1217754 15687\n' > "$TRADEFLOW_STATE"
STUB_OUT='1217754|100|2026-08-18 21:55:00+02|success'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )); then
  ok "bars_daily going backwards fails ($out)"
else
  bad "daily regression" "rc=$rc out=$out"
fi

# --- 7. the nightly service itself failed ----------------------------------
# Counts can sit still and look fine while the job that fills them is dead. .22
# already runs its own coverage gate, so the watchdog asks it rather than
# re-deriving a market calendar here.
printf '1217754 15687\n' > "$TRADEFLOW_STATE"
STUB_OUT='1217754|15687|2026-08-18 21:55:00+02|exit-code'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )) && [[ "$out" == *"nightly FAILED"* ]]; then
  ok "a failed nightly fails the check even when counts are intact ($out)"
else
  bad "service failed" "rc=$rc out=$out"
fi

# --- 8. unreachable host must not read as zero -----------------------------
printf '1217754 15687\n' > "$TRADEFLOW_STATE"
STUB_OUT=''; STUB_RC=255
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )) && [[ "$out" != *"+0"* ]]; then
  ok "an unreachable .22 fails rather than reporting a delta ($out)"
else
  bad "unreachable" "rc=$rc out=$out"
fi

# --- 9. empty output is a failed query, never a count of zero --------------
# This is the .26 exporter's exact bug: it queried a dead server, wrote empty
# files for ten months, and every one of them read as a legitimate "no data".
STUB_OUT=''; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )); then
  ok "an empty query result fails instead of counting as zero ($out)"
else
  bad "empty result" "rc=$rc out=$out"
fi

# --- 10. non-numeric output fails -----------------------------------------
STUB_OUT='ERROR:  relation "bars_5min" does not exist|||'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )); then
  ok "a psql error in place of a number fails ($out)"
else
  bad "non-numeric" "rc=$rc out=$out"
fi

# --- 11. a bad run must not overwrite a good baseline ----------------------
# Otherwise one unreachable morning silently rebases the delta and the next
# report is measured against nothing.
printf '1217754 15687\n' > "$TRADEFLOW_STATE"
STUB_OUT=''; STUB_RC=255
check_tradeflow_bars >/dev/null 2>&1
if grep -q "1217754 15687" "$TRADEFLOW_STATE"; then
  ok "a failed run leaves the previous baseline intact"
else
  bad "baseline clobbered" "state=$(cat "$TRADEFLOW_STATE" 2>/dev/null)"
fi

# --- 12. an ABSENT service Result must fail, not skip ----------------------
# The field is empty when the ssh hop cannot reach .22's user manager. Skipping
# the verdict there would leave a check that passes without having looked.
printf '1217754 15687\n' > "$TRADEFLOW_STATE"
STUB_OUT='1217754|15687|2026-08-18 21:55:00+02|'; STUB_RC=0
out=$(check_tradeflow_bars); rc=$?
if (( rc != 0 )) && [[ "$out" == *"unreadable"* ]]; then
  ok "an unreadable service Result fails rather than passing silently ($out)"
else
  bad "absent Result" "rc=$rc out=$out"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
