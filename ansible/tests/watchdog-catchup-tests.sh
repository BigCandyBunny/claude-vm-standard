#!/usr/bin/env zsh
# Tests for the watchdog's catch-up run.
#
# launchd runs a missed StartCalendarInterval job when the Mac WAKES. It does
# not when the Mac was powered off: bb was shut down from 2026-10-10 22:59 to
# 2026-10-11 10:16, the 06:40 run never happened, and nothing ran it afterwards
# either — the report on disk was a day old and Hermes had nothing new to read.
#
# The catch-up is a second agent, no.justresults.estate-watchdog-catchup, that
# fires at load (login after boot) and runs the SAME script with --if-missed.
# The flag is the whole decision: run if the last 06:40 slot has no run after
# it, otherwise do nothing. It is a separate agent rather than RunAtLoad on the
# daily one because a manual `launchctl kickstart` of the daily one must always
# run, and one plist cannot tell launchd's two triggers apart.
#
# No fleet: the decision is a pure function, and the end-to-end cases stop
# before any check runs.
#
# Run: ansible/tests/watchdog-catchup-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$HERE/../scripts"
WATCHDOG="$SCRIPTS/estate-watchdog.sh"
DAILY="$SCRIPTS/no.justresults.estate-watchdog.plist"
CATCHUP="$SCRIPTS/no.justresults.estate-watchdog-catchup.plist"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

export CLAUDE_VM_ENV_FILE=/dev/null
# The end-to-end cases run the real script. If the flag ever stopped working it
# would run every check and PUSH the result — which is exactly what happened
# while this suite was being written, against stubs: a false PROBLEM reached
# Hermes. So every write target is a fixture, and the push has nowhere to go.
export WATCHDOG_FINDINGS="$TMP/findings" WATCHDOG_TRADEFLOW_STATE="$TMP/tradeflow"
export WATCHDOG_VM225="nobody@192.0.2.1"
unset GOLDEN_AUTHOR_HOSTS FLEET_MIN_HOSTS GOLDEN_SRC

zmodload zsh/datetime
epoch() { local e; strftime -r -s e '%Y-%m-%d %H:%M' "$1"; print -r -- "$e"; }

print -r -- "Tests for the watchdog's catch-up run"
print -r -- ""

for fn in last_scheduled_slot missed_scheduled_run wait_for_network; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$WATCHDOG")"
  typeset -f $fn >/dev/null || { print -r -- "could not extract $fn from $WATCHDOG"; exit 1; }
done
SCHEDULE=$(sed -n 's/^SCHEDULE="${WATCHDOG_SCHEDULE:-\([0-9:]*\)}".*/\1/p' "$WATCHDOG" | head -1)

# --- 1. the decision --------------------------------------------------------
# expect <name> <now> <last run> <missed|ran>
expect() {
  local name="$1" now last want="$4" got
  now=$(epoch "$2"); last=0; [[ "$3" == never ]] || last=$(epoch "$3")
  if missed_scheduled_run "$now" "$last"; then got=missed; else got=ran; fi
  if [[ "$got" == "$want" ]]; then ok "$name"; else bad "$name" "now=$2 last=$3: expected $want, got $got"; fi
}
SCHEDULE="${SCHEDULE:-06:40}"
expect "booted at 10:16 with yesterday's report: the slot was missed"   "2026-10-11 10:16" "2026-10-10 06:40" missed
expect "booted at 10:16 after today's run: nothing was missed"          "2026-10-11 10:16" "2026-10-11 06:41" ran
expect "a manual run after the slot also counts as today's run"         "2026-10-11 17:00" "2026-10-11 16:30" ran
expect "booted at 05:00, before the slot: yesterday's run still stands"  "2026-10-11 05:00" "2026-10-10 06:45" ran
expect "booted at 05:00 with a two-day-old report: yesterday was missed" "2026-10-11 05:00" "2026-10-09 06:40" missed
expect "no report at all is a missed run, never 'nothing to do'"         "2026-10-11 10:16" never              missed

slot=$(last_scheduled_slot "$(epoch "2026-10-11 05:00")")
if [[ "$slot" == "$(epoch "2026-10-10 $SCHEDULE")" ]]; then
  ok "before today's slot, the last slot is yesterday's"
else
  bad "last slot" "got $(strftime '%Y-%m-%d %H:%M' ${slot:-0})"
fi

# --- 2. one schedule, two files ---------------------------------------------
plist_time=$(python3 - "$DAILY" <<'PY'
import plistlib, sys
s = plistlib.load(open(sys.argv[1], "rb"))["StartCalendarInterval"]
print("%02d:%02d" % (s["Hour"], s["Minute"]))
PY
)
if [[ -n "$SCHEDULE" && "$SCHEDULE" == "$plist_time" ]]; then
  ok "the script and the daily plist agree on the slot ($SCHEDULE)"
else
  bad "schedule" "script=${SCHEDULE:-?} plist=${plist_time:-?} — the catch-up would judge the wrong slot"
fi

# --- 3. the catch-up agent --------------------------------------------------
if [[ ! -r "$CATCHUP" ]]; then
  bad "catch-up plist" "missing: $CATCHUP"
else
  verdict=$(python3 - "$DAILY" "$CATCHUP" <<'PY'
import plistlib, sys
daily, catchup = (plistlib.load(open(p, "rb")) for p in sys.argv[1:3])
problems = []
if catchup.get("Label") != "no.justresults.estate-watchdog-catchup":
    problems.append("label is %r" % catchup.get("Label"))
if catchup.get("RunAtLoad") is not True:
    problems.append("RunAtLoad is not true")
if "StartCalendarInterval" in catchup or "StartInterval" in catchup:
    problems.append("it has a schedule of its own")
args = catchup.get("ProgramArguments", [])
if args[:1] != daily["ProgramArguments"][:1]:
    problems.append("it does not run the daily agent's script")
if args[1:] != ["--if-missed"]:
    problems.append("arguments are %r, not ['--if-missed']" % args[1:])
print("; ".join(problems))
PY
)
  if [[ -z "$verdict" ]]; then
    ok "the catch-up agent runs the daily script at load, with --if-missed and no schedule"
  else
    bad "catch-up plist" "$verdict"
  fi
fi

# --- 4. the flag, through the real script -----------------------------------
# A fresh report: --if-missed must do nothing, say so, exit 0, and leave the
# report alone. If it ran the checks instead this would ssh the estate.
print -r -- "yesterday's findings" >"$TMP/report.md"
before=$(cksum <"$TMP/report.md")
out=$(WATCHDOG_REPORT="$TMP/report.md" "$WATCHDOG" --if-missed 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" == *"nothing to do"* && "$(cksum <"$TMP/report.md")" == "$before" ]]; then
  ok "--if-missed with a run since the slot does nothing and says so"
else
  bad "--if-missed no-op" "rc=$rc out=${out:0:160}"
fi

out=$(WATCHDOG_REPORT="$TMP/report.md" "$WATCHDOG" --no-such-flag 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"unknown argument"* ]]; then
  ok "an unknown argument is refused rather than run as a full watchdog"
else
  bad "unknown argument" "rc=$rc out=${out:0:160}"
fi

# --- 5. waiting for the network ---------------------------------------------
# At login the network may not be up; a watchdog that runs then reports the
# whole estate unreachable. The wait is bounded, and when it runs out the
# caller is told, so it can run anyway and let the failures be real ones.
typeset -a SSH
VM225=stub-host
ssh_stub() { return 0 }
SSH=(ssh_stub)
if WATCHDOG_BOOT_WAIT=0 wait_for_network; then
  ok "a network that answers is not waited for"
else
  bad "network up" "wait_for_network failed with a host that answers"
fi
ssh_stub() { return 255 }
if WATCHDOG_BOOT_WAIT=0 wait_for_network; then
  bad "network down" "wait_for_network succeeded with nothing answering"
else
  ok "a network that never answers ends the wait with a failure, not a hang"
fi

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
