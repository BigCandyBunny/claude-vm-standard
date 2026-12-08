#!/usr/bin/env zsh
# Tests for estate-watchdog.sh's host-contract wiring: the ssh hop between
# host_contract.py's probe and its judge, whose verdicts
# tests/test_host_contract.py covers.
#
# The functions are extracted from the watchdog with sed rather than copied, so
# the tests cannot drift from the thing that runs. The ssh hop is the SSH array,
# replaced by a stub, so every branch runs offline and this suite is in
# `make check`.
#
# What matters here: an unreachable host or a probe cut short is a FAILURE,
# never a host with nothing wrong; a contract that will not load is a failure
# that says no host was checked, and leaves no check passing over an empty host
# list; a note stays a note; and every finding lands in FAILURES in the CURRENT
# shell, not in a subshell that discards it.
#
# Run: ansible/tests/host-contract-tests.sh
set -uo pipefail

HERE="${0:A:h}"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
HOST_CONTRACT="$HERE/../scripts/host_contract.py"
PY="${PY:-python3}"
LAN_PREFIX="192.0.2"
PASS=0
FAIL=0

for fn in check disk_verdict load_contract_hosts check_host_contract check_host_contracts check_claude_versions; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$WATCHDOG")"
  typeset -f "$fn" >/dev/null || { print -r -- "could not extract $fn from $WATCHDOG"; exit 1; }
done

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/contract.json" <<'EOF'
{"hosts": {
  "vm-222": {"octet": 22, "user": "leif", "ports": [4002]},
  "vm-428": {"octet": 28, "user": "leif", "reason": "dev host"}
}}
EOF
HOST_CONTRACT_FILE="$TMP/contract.json"

# The stub stands in for the ssh hop: STUB_OUT is what the remote printed,
# STUB_RC its exit status. Its arguments and its stdin (the probe) go to files,
# because the checks call it inside $(...), where a variable set would not
# survive.
STUB_OUT=""
STUB_RC=0
ssh_stub() { print -r -- "$*" >"$TMP/args"; cat >"$TMP/stdin"; print -r -- "$STUB_OUT"; return $STUB_RC }
typeset -a SSH
SSH=(ssh_stub)

# run <fn...>: OUT is what it printed; FAILURES is what it recorded, from a
# second call in THIS shell, since $(...) is a subshell.
typeset -a FAILURES
typeset -i CHECKS=0
run() { FAILURES=(); CHECKS=0; OUT=$("$@"); FAILURES=(); CHECKS=0; "$@" >/dev/null; }

HEALTHY='BEGIN
ports 22 4002
failed system
failed user
END'

print -r -- "Tests for the watchdog's host-contract wiring"
print -r -- ""

# --- the host list comes from the contract ---------------------------------
typeset -a CONTRACT_HOSTS CLAUDE_HOSTS
CONTRACT_ERROR=""
load_contract_hosts; rc=$?
if (( rc == 0 )) && [[ "${CONTRACT_HOSTS[*]}" == "vm-222|leif@192.0.2.22 vm-428|leif@192.0.2.28" ]]; then
  ok "the hosts come from the contract (${CONTRACT_HOSTS[*]})"
else
  bad "hosts from the contract" "rc=$rc hosts=${CONTRACT_HOSTS[*]}"
fi

HOST_CONTRACT_FILE="$TMP/missing.json"
load_contract_hosts; rc=$?
if (( rc != 0 )) && (( ${#CONTRACT_HOSTS[@]} == 0 )) && [[ "$CONTRACT_ERROR" == *"cannot read"* ]]; then
  ok "an unreadable contract is an error with its reason ($CONTRACT_ERROR)"
else
  bad "unreadable contract" "rc=$rc hosts=${CONTRACT_HOSTS[*]} err=$CONTRACT_ERROR"
fi

run check_host_contracts
if (( ${#FAILURES[@]} == 1 )) && [[ "${FAILURES[1]}" == "host contract — "*"no host"* ]]; then
  ok "with no contract the section fails and says no host was checked"
else
  bad "no contract, no silence" "failures=${FAILURES[*]} out=$OUT"
fi

CLAUDE_HOSTS=()
out=$(check_claude_versions); rc=$?
if (( rc != 0 )); then
  ok "the version check refuses an empty host list ($out)"
else
  bad "empty host list" "rc=$rc out=$out"
fi
HOST_CONTRACT_FILE="$TMP/contract.json"
load_contract_hosts

# --- one host, through the stub ----------------------------------------------
STUB_OUT="$HEALTHY"; STUB_RC=0
run check_host_contract vm-222 leif@192.0.2.22
if (( ${#FAILURES[@]} == 0 )) && [[ "$OUT" == *"ok    vm-222 ports — 4002 listening"* ]]; then
  ok "a healthy host passes with its evidence"
else
  bad "healthy host" "failures=${FAILURES[*]} out=$OUT"
fi
if [[ "$(<"$TMP/args")" == "leif@192.0.2.22 bash -s" ]] && grep -q "^echo BEGIN" "$TMP/stdin"; then
  ok "the probe goes to the host on stdin, for bash"
else
  bad "probe delivery" "args=$(<"$TMP/args")"
fi

STUB_OUT="${HEALTHY/ports 22 4002/ports 22}"
run check_host_contract vm-222 leif@192.0.2.22
if [[ "${FAILURES[*]}" == "vm-222 ports — 4002 not listening" ]]; then
  ok "the gateway port down is a finding in this shell"
else
  bad "port down" "failures=${FAILURES[*]} out=$OUT"
fi

STUB_OUT="${HEALTHY/failed system/failed system x.service}"
run check_host_contract vm-222 leif@192.0.2.22
if (( ${#FAILURES[@]} == 0 )) && [[ "$OUT" == *"note  vm-222 other failed units — x.service (system)"* ]]; then
  ok "an undeclared failed unit is a note, not a problem"
else
  bad "note" "failures=${FAILURES[*]} out=$OUT"
fi

STUB_OUT="ssh: connect to host 192.0.2.22 port 22: Operation timed out"; STUB_RC=255
run check_host_contract vm-222 leif@192.0.2.22
if (( ${#FAILURES[@]} == 1 )) && [[ "${FAILURES[1]}" == "vm-222 contract — "*"timed out"* ]]; then
  ok "an unreachable host fails with ssh's reason"
else
  bad "unreachable" "failures=${FAILURES[*]} out=$OUT"
fi

STUB_OUT="${HEALTHY%END}"; STUB_RC=0
run check_host_contract vm-222 leif@192.0.2.22
if (( ${#FAILURES[@]} == 1 )) && [[ "${FAILURES[1]}" == "vm-222 contract — "*"END"* ]]; then
  ok "a probe cut short fails rather than passing what it reached"
else
  bad "cut short" "failures=${FAILURES[*]} out=$OUT"
fi

# --- the section: every host, one call ----------------------------------------
STUB_OUT="$HEALTHY"; STUB_RC=0
run check_host_contracts
if (( ${#FAILURES[@]} == 0 )) && [[ "$OUT" == *"vm-222 ports"* && "$OUT" == *"vm-428 contract — declares nothing: dev host"* ]]; then
  ok "the section checks every host in the contract"
else
  bad "section" "failures=${FAILURES[*]} out=$OUT"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
