#!/usr/bin/env zsh
# Tests for estate-watchdog.sh's check of the control node's own gh.
#
# The function is extracted from the watchdog with sed rather than copied, so
# the tests cannot drift from the thing that runs. No network: the check reads
# the release date gh prints about itself, and a stub stands in for gh.
#
# Run: ansible/tests/gh-current-tests.sh
set -uo pipefail

WATCHDOG="$(dirname "$0")/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0
GH_MAX_AGE_DAYS=75
PY="${PY:-python3}"

eval "$(sed -n '/^check_gh_current() {/,/^}/p' "$WATCHDOG")"
typeset -f check_gh_current >/dev/null || check_gh_current() { : }

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

STUB_OUT=""
STUB_RC=0
gh_stub() { print -r -- "$STUB_OUT"; return $STUB_RC }
GH=gh_stub
days_ago() { python3 -c 'import datetime as d, sys; print(d.date.today() - d.timedelta(int(sys.argv[1])))' "$1"; }

# expect <name> <rc: 0 or 1> <substring>
expect() {
  local out rc
  out=$(check_gh_current); rc=$?
  if (( rc == $2 )) && [[ "$out" == *"$3"* ]]; then ok "$1 ($out)"; else bad "$1" "rc=$rc out=$out"; fi
}

print -r -- "Tests for check_gh_current"
STUB_OUT="gh version 2.107.0 ($(days_ago 5))"
expect "a recent gh passes and reports itself" 0 "gh 2.107.0"
STUB_OUT="gh version 2.107.0 ($(days_ago 90))"
expect "a gh that stopped moving fails and names its fix" 1 "brew upgrade gh"
STUB_OUT="gh version DEV"
expect "a version without a date is not read as healthy" 1 "no release date"
STUB_OUT="no such file"; STUB_RC=127
expect "no gh at all fails" 1 "gh does not run"

grep -qE '^  check "gh on bb" check_gh_current$' "$WATCHDOG" \
  && ok "the watchdog runs the check" || bad "wiring" "run_checks never calls check_gh_current"

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
