#!/usr/bin/env zsh
# Tests for estate-watchdog.sh's OpenRouter credit check.
#
# The function is extracted from the watchdog with sed rather than copied, so
# the tests cannot drift from the thing that actually runs — same technique as
# claude-version-tests.sh.
#
# Unlike that suite this one needs NO network and no fleet: check_openrouter_credit
# reaches the host through the SSH array, and an array can be replaced by a stub
# function, so every branch is drivable offline. That is why this runs in
# `make check` while claude-version-tests.sh does not.
#
# Run: ansible/tests/openrouter-credit-tests.sh
set -uo pipefail

WATCHDOG="$(dirname "$0")/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

VM225="leif@192.0.2.25"
OR_MIN_CREDIT=2
PY="${PY:-python3}"

eval "$(sed -n '/^check_openrouter_credit() {/,/^}/p' "$WATCHDOG")"
typeset -f check_openrouter_credit >/dev/null || {
  print -r -- "could not extract check_openrouter_credit from $WATCHDOG"; exit 1; }

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

# The stub stands in for the ssh hop. STUB_OUT is what the remote command would
# have printed; STUB_RC is its exit status.
STUB_OUT=""
STUB_RC=0
or_stub() { print -r -- "$STUB_OUT"; return $STUB_RC }
typeset -a SSH
SSH=(or_stub)

print -r -- "Tests for check_openrouter_credit"
print -r -- ""

# --- 1. healthy: comfortably above the floor -------------------------------
STUB_OUT='{"data":{"total_credits":10,"total_usage":0.95}}'; STUB_RC=0
out=$(check_openrouter_credit); rc=$?
if (( rc == 0 )) && [[ "$out" == *'$9.05 of $10.00 left'* ]]; then
  ok "healthy balance passes and reports the number ($out)"
else
  bad "healthy balance" "rc=$rc out=$out"
fi

# --- 2. below the floor: the case the check exists for ---------------------
# $1.50 left against a $2 floor. This must FAIL while the account still works,
# which is the entire point — a check that fires only once the cap has already
# stopped aios and Hermes would be an obituary, not a warning.
STUB_OUT='{"data":{"total_credits":10,"total_usage":8.5}}'; STUB_RC=0
out=$(check_openrouter_credit); rc=$?
if (( rc != 0 )) && [[ "$out" == *"below the"* ]]; then
  ok "a balance under the floor fails while there is still headroom ($out)"
else
  bad "low balance" "rc=$rc out=$out"
fi

# --- 3. exactly at the floor is still OK -----------------------------------
STUB_OUT='{"data":{"total_credits":10,"total_usage":8}}'; STUB_RC=0
out=$(check_openrouter_credit); rc=$?
if (( rc == 0 )); then
  ok "a balance exactly at the floor passes ($out)"
else
  bad "boundary" "rc=$rc out=$out"
fi

# --- 4. the endpoint answered with something else --------------------------
# An HTML error page or a changed schema must not be read as healthy.
STUB_OUT='<html>502 Bad Gateway</html>'; STUB_RC=0
out=$(check_openrouter_credit); rc=$?
if (( rc != 0 )) && [[ "$out" == *"not the expected JSON"* ]]; then
  ok "a non-JSON response fails rather than passing vacuously"
else
  bad "malformed response" "rc=$rc out=$out"
fi

# --- 5. valid JSON, wrong shape --------------------------------------------
STUB_OUT='{"data":{"credits":10}}'; STUB_RC=0
out=$(check_openrouter_credit); rc=$?
if (( rc != 0 )); then
  ok "valid JSON missing the fields fails"
else
  bad "wrong schema" "rc=$rc out=$out"
fi

# --- 6. the hop itself failed ----------------------------------------------
# No key on vm-225, or curl refused. A failed check is never a pass.
STUB_OUT=''; STUB_RC=1
out=$(check_openrouter_credit); rc=$?
if (( rc != 0 )) && [[ "$out" == *"could not read credits"* ]]; then
  ok "an unreachable host or missing key fails loudly"
else
  bad "ssh/curl failure" "rc=$rc out=$out"
fi

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
