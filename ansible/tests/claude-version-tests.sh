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

# --- stubbed hosts, so drift can be tested without a fleet that happens to ---
# --- disagree. The live fleet is aligned as of 2026-08-18, which made the ---
# --- old divergence test pass vacuously: it asserted rc==0 against "aligned". ---
typeset -A STUB_VER
cv_stub() {
  local host="${1#leif@}"
  [[ -n "${STUB_VER[$host]:-}" ]] || return 255
  print -r -- "${STUB_VER[$host]} (Claude Code)"
}

# --- 3. drift INSIDE the bound is reported, not failed --------------------
SSH=(cv_stub)
STUB_VER=( a 2.1.234  b 2.1.220 )   # 14 behind, inside a 25 bound
CLAUDE_HOSTS=(a b)
CLAUDE_MAX_DRIFT=25
out=$(check_claude_versions 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" == *drift* ]]; then
  ok "drift inside the bound is reported without failing ($out)"
else
  bad "drift inside the bound" "rc=$rc out=$out"
fi

# --- 3b. drift BEYOND the bound fails ------------------------------------
STUB_VER=( a 2.1.234  b 2.1.200 )   # 34 behind
CLAUDE_HOSTS=(a b)
CLAUDE_MAX_DRIFT=25
out=$(check_claude_versions 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"34 releases behind"* ]]; then
  ok "drift beyond the bound fails and names the lag ($out)"
else
  bad "drift beyond the bound" "rc=$rc out=$out"
fi

# --- 3c. exactly at the bound still passes -------------------------------
STUB_VER=( a 2.1.234  b 2.1.209 )   # exactly 25
CLAUDE_HOSTS=(a b)
CLAUDE_MAX_DRIFT=25
out=$(check_claude_versions 2>&1); rc=$?
if (( rc == 0 )); then
  ok "a lag exactly at the bound passes ($out)"
else
  bad "boundary" "rc=$rc out=$out"
fi

# --- 3d. a differing MINOR fails regardless of the patch number -----------
# Patch numbers reset on a minor bump, so 2.2.1 vs 2.1.234 is not "233 ahead".
# Comparing patches across minors would read a newer host as catastrophically
# stale, or a stale one as current.
STUB_VER=( a 2.2.1  b 2.1.234 )
CLAUDE_HOSTS=(a b)
CLAUDE_MAX_DRIFT=25
out=$(check_claude_versions 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *minor* ]]; then
  ok "a differing minor fails rather than being patch-compared ($out)"
else
  bad "minor mismatch" "rc=$rc out=$out"
fi

# --- 3e. an aligned fleet passes and says so ------------------------------
STUB_VER=( a 2.1.234  b 2.1.234 )
CLAUDE_HOSTS=(a b)
out=$(check_claude_versions 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" == *aligned* ]]; then
  ok "an aligned fleet passes ($out)"
else
  bad "aligned" "rc=$rc out=$out"
fi

# --- 3f. an unparseable version fails, never reads as current -------------
STUB_VER=( a 2.1.234  b "not-a-version" )
CLAUDE_HOSTS=(a b)
out=$(check_claude_versions 2>&1); rc=$?
if (( rc != 0 )); then
  ok "an unparseable version fails instead of passing ($out)"
else
  bad "unparseable" "rc=$rc out=$out"
fi

# --- 3g. the DEFAULT bound is 7, pinned ----------------------------------
# The number is the contract between this check and the weekly updater. Reading
# it from the script rather than restating it, so a silent edit to one without
# the other fails here instead of in six days of unnoticed drift.
default_drift=$(sed -n 's/^CLAUDE_MAX_DRIFT="\${WATCHDOG_CLAUDE_MAX_DRIFT:-\([0-9]*\)}"/\1/p' "$WATCHDOG")
if [[ "$default_drift" == "7" ]]; then
  ok "the default drift bound is 7, matching the weekly update cadence"
else
  bad "default bound" "expected 7, script says '${default_drift:-<unset>}'"
fi

SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10)   # back to live for test 4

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
