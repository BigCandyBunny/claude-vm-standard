#!/bin/zsh
# Tests for the watchdog's Claude Code version check.
#
# The check reports the spread and fails only on ABSENCE, which is a deliberate
# asymmetry: version equality is a proxy for "the standard's machinery still
# works", and failing on divergence would go red every time a release lands, in
# the window before the monthly update.yml closes it. A host with NO claude is
# different in kind — the hooks, skills and slash commands deployed there do
# nothing at all, silently, which is what vm-431 did until 2026-08-13.
#
# The function is EXTRACTED from estate-watchdog.sh, so these cannot drift from
# the code they test.
#
# First run caught a real defect: ${${(f)out}[1]} subscripts a SCALAR, which in
# zsh yields a CHARACTER, so every host parsed as "2" and a fleet running five
# different versions reported as aligned on a version that does not exist.
#
# Usage: ansible/tests/claude-version-tests.sh
set -uo pipefail

WATCHDOG="$(dirname "$0")/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

typeset -a SSH
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10)
typeset -a CLAUDE_HOSTS

eval "$(sed -n '/^check_claude_versions() {/,/^}/p' "$WATCHDOG")"
typeset -f check_claude_versions >/dev/null || {
  print -r -- "could not extract check_claude_versions from $WATCHDOG"; exit 1; }

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

# --- 1. a real host reports a real version --------------------------------
CLAUDE_HOSTS=(192.0.2.28)
out=$(check_claude_versions 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" == *"2."* ]]; then
  ok "a live host reports its version ($out)"
else
  bad "a live host reports its version" "rc=$rc out=$out"
fi

# --- 2. the version must not be a single character ------------------------
# The exact defect above. "2 x1" is what a scalar subscript produces, and it
# reads as a plausible answer, which is why it survived a first look.
CLAUDE_HOSTS=(192.0.2.28)
out=$(check_claude_versions 2>&1)
if [[ "$out" =~ '[0-9]+\.[0-9]+\.[0-9]+' ]]; then
  ok "the version is a full version, not one character"
else
  bad "the version is a full version" "out=$out"
fi

# --- 3. divergence is REPORTED, not failed --------------------------------
# Two hosts known to differ. If this ever fails because they have converged,
# that is the monthly update working, not a broken test — widen the list.
# .31 was the second host until 2026-08-14, when VM 431 was decommissioned; an
# unreachable host FAILS by contract, so leaving it here would have broken this
# suite rather than testing it. Replaced with .20, measured the same day:
# .28 is 2.1.228 and .20 is 2.1.220.
CLAUDE_HOSTS=(192.0.2.28 192.0.2.20)
out=$(check_claude_versions 2>&1); rc=$?
if (( rc == 0 )); then
  ok "version drift is reported without failing ($out)"
else
  bad "version drift is reported without failing" "rc=$rc out=$out"
fi

# --- 4. an unreachable host FAILS -----------------------------------------
CLAUDE_HOSTS=(192.0.2.1)          # TEST-NET-1, guaranteed unroutable
out=$(check_claude_versions 2>&1); rc=$?
if (( rc == 1 )) && [[ "$out" == *unreachable* ]]; then
  ok "an unreachable host fails rather than passing silently"
else
  bad "an unreachable host fails" "rc=$rc out=$out"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
