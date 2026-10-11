#!/usr/bin/env zsh
# Tests for the aios backup pull running at login.
#
# launchd runs a missed StartCalendarInterval job at the next wake, and not at
# all after a power-off. bb was shut down over 06:12 on 2026-10-11, the pull
# never ran, and by the afternoon the mirror's newest dump was 35 h old against
# a 36 h limit — one hour from a watchdog failure about a backup that existed
# on vm-428 the whole time.
#
# Unlike the watchdog's catch-up this needs no "was it missed" decision and no
# second agent: a pull is idempotent, takes two seconds and tells nobody
# anything, so the same agent simply ALSO runs at load. What that does need is
# patience — at login the network may not be up, and a pull that fails then
# leaves `last exit code 1` on the agent until the next morning.
#
# No fleet: the source is a stub, or an address that cannot answer.
#
# Run: ansible/tests/aios-backup-pull-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../scripts/aios-backup-pull.sh"
PLIST="$HERE/../scripts/no.justresults.aios-backup-pull.plist"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

print -r -- "Tests for the aios backup pull at login"
print -r -- ""

# --- 1. the agent runs at load AND keeps its slot ---------------------------
verdict=$(python3 - "$PLIST" <<'PY'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
problems = []
if p.get("RunAtLoad") is not True:
    problems.append("RunAtLoad is not true")
slot = p.get("StartCalendarInterval") or {}
if (slot.get("Hour"), slot.get("Minute")) != (6, 12):
    problems.append("the 06:12 slot is gone: %r" % slot)
if len(p.get("ProgramArguments", [])) != 1:
    problems.append("arguments changed: %r" % p.get("ProgramArguments"))
print("; ".join(problems))
PY
)
if [[ -z "$verdict" ]]; then
  ok "the agent runs at load and still at 06:12"
else
  bad "plist" "$verdict"
fi

# --- 2. waiting for the source ----------------------------------------------
eval "$(sed -n '/^wait_for_source() {/,/^}/p' "$SCRIPT")"
typeset -f wait_for_source >/dev/null || { print -r -- "could not extract wait_for_source from $SCRIPT"; exit 1; }
typeset -a PROBE
SRC_HOST=stub-host
probe_stub() { return 0 }
PROBE=(probe_stub)
if AIOS_BACKUP_WAIT=0 wait_for_source; then
  ok "a source that answers is not waited for"
else
  bad "source up" "wait_for_source failed with a source that answers"
fi

# Answers on the third try: the wait must actually retry, not give up at once.
: >"$TMP/tries"
probe_stub() { print x >>"$TMP/tries"; (( $(wc -l <"$TMP/tries") >= 3 )) }
if AIOS_BACKUP_WAIT=60 AIOS_BACKUP_WAIT_STEP=0 wait_for_source && (( $(wc -l <"$TMP/tries") == 3 )); then
  ok "a source that comes up during the wait is used"
else
  bad "source late" "tries=$(wc -l <"$TMP/tries" | tr -d ' ')"
fi

probe_stub() { return 255 }
if AIOS_BACKUP_WAIT=0 wait_for_source; then
  bad "source down" "wait_for_source succeeded with nothing answering"
else
  ok "a source that never answers ends the wait with a failure, not a hang"
fi

# --- 3. through the real script: silence is not success ---------------------
# 192.0.2.1 is TEST-NET-1 and cannot answer. The run must fail, say what it
# waited for, and leave the mirror directory without a dump it did not pull.
out=$(AIOS_BACKUP_SRC="nobody@192.0.2.1" AIOS_BACKUP_DEST="$TMP/mirror" AIOS_BACKUP_WAIT=0 \
      AIOS_NO_NOTIFY=1 "$SCRIPT" 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"FAILED"* && "$out" == *"no answer from nobody@192.0.2.1"* ]]; then
  ok "an unreachable source fails the run and names what did not answer"
else
  bad "unreachable source" "rc=$rc out=${out:0:200}"
fi

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
