#!/usr/bin/env zsh
# Tests for the weekly fleet verify: the launchd wrapper (scripts/vm-verify.sh)
# and the estate watchdog check that reads what it leaves behind.
#
# Both halves matter and they fail differently. The wrapper's job is to make a
# run that verified NOTHING loud — Ansible counts "no hosts matched" as success,
# so an empty inventory produces a clean PLAY RECAP and exit 0, and a *verifier*
# reporting that is the worst lie in the estate: it says the fleet is healthy
# having looked at no host at all. The watchdog's job is to notice the wrapper
# stopped running, which no exit code can say, because a job that never fires
# leaves the last one's success sitting there looking current.
#
# check_fleet_verify is extracted from the watchdog with sed rather than copied,
# so the tests cannot drift from the thing that runs — same technique as
# openrouter-credit-tests.sh. The wrapper is driven with stub `ansible-inventory`
# and `ansible-playbook` on PATH, so this suite needs no fleet and no network,
# which is why it belongs in `make check`.
#
# Run: ansible/tests/vm-verify-tests.sh
set -uo pipefail

# bb has a real .env at the repo root and exports its keys from ~/.zshenv. A
# fixture run must see neither, or it passes or fails on the control node's
# values instead of its own.
export CLAUDE_VM_ENV_FILE=/dev/null
unset GOLDEN_AUTHOR_HOSTS FLEET_MIN_HOSTS GOLDEN_SRC

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
WRAPPER="$HERE/../scripts/vm-verify.sh"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# --- the watchdog check ----------------------------------------------------

eval "$(sed -n '/^check_fleet_verify() {/,/^}/p' "$WATCHDOG")"
typeset -f check_fleet_verify >/dev/null || {
  print -r -- "could not extract check_fleet_verify from $WATCHDOG"; exit 1; }

VERIFY_STATUS="$TMP/.vm-verify-status"
VERIFY_MAX_AGE_H=192

# write_status <state> <detail> [age-in-hours]
#
# BSD `touch -t` with a BSD-computed stamp, GNU `touch -d @epoch` otherwise. The
# suite has to age a file, and that is the one operation macOS and Linux spell
# incompatibly — which is exactly how this file first went red on a CI runner
# while passing on bb.
write_status() {
  print -r -- "$1 $2" >"$VERIFY_STATUS"
  [[ -n "${3:-}" ]] || return 0
  if date -v-1H '+%Y' >/dev/null 2>&1; then
    touch -t "$(date -v-${3}H '+%Y%m%d%H%M')" "$VERIFY_STATUS"
  else
    touch -d "@$(( $(date +%s) - ${3} * 3600 ))" "$VERIFY_STATUS"
  fi
}

print -r -- "Tests for the weekly fleet verify"
print -r -- ""

# --- 1. it has never run ---------------------------------------------------
# Not the same as "it failed", and the message has to say which. A missing file
# is the state right after installing the agent, and also the state after
# someone deletes the job.
rm -f "$VERIFY_STATUS"
out=$(check_fleet_verify); rc=$?
if (( rc != 0 )) && [[ "$out" == *"never completed a run"* ]]; then
  ok "no status file reads as never-run, not as failure ($out)"
else
  bad "missing status file" "rc=$rc out=$out"
fi

# --- 2. a fresh green run --------------------------------------------------
write_status OK "2026-08-16 05:31 · 10 hosts, 0 failed" 2
out=$(check_fleet_verify); rc=$?
if (( rc == 0 )) && [[ "$out" == *"10 hosts, 0 failed"* ]]; then
  ok "a fresh green run passes and reports its evidence ($out)"
else
  bad "fresh OK" "rc=$rc out=$out"
fi

# --- 3. the run failed -----------------------------------------------------
# The detail carries the hosts. A verdict that names no host is not a lead.
write_status FAIL "2026-08-16 05:33 · verify exited 2; failed: vm-225, vm-229" 2
out=$(check_fleet_verify); rc=$?
if (( rc != 0 )) && [[ "$out" == *"vm-225, vm-229"* ]]; then
  ok "a failed run fails the check and names the hosts ($out)"
else
  bad "recorded failure" "rc=$rc out=$out"
fi

# --- 4. the job stopped firing --------------------------------------------
# The case no exit code can report: launchd holds the last run's success
# forever, so a green status from three weeks ago reads exactly like a green
# status from Monday. Only age separates them.
write_status OK "10 hosts, 0 failed" 500
out=$(check_fleet_verify); rc=$?
if (( rc != 0 )) && [[ "$out" == *"stale"* || "$out" == *"ago"* ]]; then
  ok "a stale green run fails — the weekly job has stopped ($out)"
else
  bad "stale OK" "rc=$rc out=$out"
fi

# --- 5. stale AND failed reports the staleness first -----------------------
# Both are true; "it has not run in weeks" is the actionable one, because the
# recorded failure is three weeks of no information rather than a live finding.
# Same reasoning as the dangling-import check ordering in verify.yml.
write_status FAIL "verify exited 2; failed: vm-225" 500
out=$(check_fleet_verify); rc=$?
if (( rc != 0 )) && [[ "$out" == *"stale"* || "$out" == *"ago"* ]]; then
  ok "stale beats failed in the message ($out)"
else
  bad "stale + failed ordering" "rc=$rc out=$out"
fi

# --- 6. a truncated or garbage status file --------------------------------
# An empty file must not parse as OK. This is the shape a disk-full or
# killed-mid-write run leaves behind.
: >"$VERIFY_STATUS"
out=$(check_fleet_verify); rc=$?
if (( rc != 0 )); then
  ok "an empty status file is never a pass ($out)"
else
  bad "empty status file" "rc=$rc out=$out"
fi

write_status WAT "something unparseable" 1
out=$(check_fleet_verify); rc=$?
if (( rc != 0 )); then
  ok "an unrecognised state is never a pass ($out)"
else
  bad "unknown state" "rc=$rc out=$out"
fi

# --- the wrapper -----------------------------------------------------------

print -r -- ""

STUBS="$TMP/bin"
mkdir -p "$STUBS" "$TMP/ansible"

# make_stubs <inventory-host-count> <playbook-rc> [recap-text]
make_stubs() {
  local n="$1" rc="$2" recap="${3:-}"
  {
    print -r -- '#!/bin/sh'
    print -r -- "i=0; while [ \$i -lt $n ]; do echo '  |--vm-4\$i'; i=\$((i+1)); done"
  } >"$STUBS/ansible-inventory"
  {
    print -r -- '#!/bin/sh'
    print -r -- "cat <<'EOF'
$recap
EOF"
    print -r -- "exit $rc"
  } >"$STUBS/ansible-playbook"
  chmod +x "$STUBS/ansible-inventory" "$STUBS/ansible-playbook"
}

# `status` is READ-ONLY in zsh, so the results below use $st. The watchdog
# itself carries the same note: assigning to it aborts the enclosing function
# silently, which is how check_ci once returned nothing for every repo.
#
# run_wrapper — returns the wrapper's exit code, leaves status/log in $TMP
run_wrapper() {
  PATH="$STUBS:$PATH" \
  VM_VERIFY_ANSIBLE_DIR="$TMP/ansible" \
  VM_VERIFY_STATUS="$TMP/.wrapper-status" \
  VM_VERIFY_LOG="$TMP/wrapper.log" \
  VM_VERIFY_WAIT="${WRAPPER_WAIT:-0}" \
  VM_VERIFY_WAIT_STEP=0 \
    "$WRAPPER" >/dev/null 2>&1
}

RECAP_GREEN='PLAY RECAP *****
vm-420                     : ok=36   changed=0    unreachable=0    failed=0    skipped=0'
RECAP_RED='PLAY RECAP *****
vm-420                     : ok=36   changed=0    unreachable=0    failed=0    skipped=0
vm-225                     : ok=12   changed=0    unreachable=0    failed=1    skipped=0
vm-229                     : ok=0    changed=0    unreachable=1    failed=0    skipped=0'

# --- 8. the empty-inventory trap ------------------------------------------
# The whole reason the wrapper exists. Ansible exits 0 over zero hosts, so
# without this floor the weekly verify would report a perfectly healthy fleet
# every Monday while the Proxmox token was dead.
make_stubs 0 0 "$RECAP_GREEN"
rm -f "$TMP/.wrapper-status"
run_wrapper; rc=$?
st=$(cat "$TMP/.wrapper-status" 2>/dev/null)
if (( rc != 0 )) && [[ "$st" == FAIL* && "$st" == *inventor* ]]; then
  ok "an empty inventory refuses to run and records why ($st)"
else
  bad "inventory floor" "rc=$rc status=$st"
fi

# --- 9. a floor breach still writes a status ------------------------------
# It has to. A refused run that wrote nothing is indistinguishable from a job
# that never fired, and the watchdog would report the wrong diagnosis.
if [[ -s "$TMP/.wrapper-status" ]]; then
  ok "a refused run still leaves a status file for the watchdog to find"
else
  bad "refused run status" "no status file written"
fi

# --- 10. a green fleet ----------------------------------------------------
make_stubs 10 0 "$RECAP_GREEN"
run_wrapper; rc=$?
st=$(cat "$TMP/.wrapper-status" 2>/dev/null)
if (( rc == 0 )) && [[ "$st" == OK* ]]; then
  ok "a clean verify records OK ($st)"
else
  bad "green run" "rc=$rc status=$st"
fi

# --- 11. a red fleet names the hosts --------------------------------------
# Both buckets: a host that FAILED an assertion and a host that was never
# reached. Unreachable is not a pass — the standard on that host is unknown,
# which is exactly what the verify is for.
make_stubs 10 2 "$RECAP_RED"
run_wrapper; rc=$?
st=$(cat "$TMP/.wrapper-status" 2>/dev/null)
if (( rc != 0 )) && [[ "$st" == FAIL* && "$st" == *vm-225* && "$st" == *vm-229* ]]; then
  ok "a failing verify records FAIL and names both buckets ($st)"
else
  bad "red run" "rc=$rc status=$st"
fi

# --- 11a. the isolation play is named, not its host ------------------------
# It runs once, on bb, so the recap blames `localhost`. This line is what Leif
# reads in Telegram, and "failed: localhost" names neither the fault nor a VM.
make_stubs 10 2 "$RECAP_RED
localhost                  : ok=1    changed=0    unreachable=0    failed=1    skipped=0"
run_wrapper
st=$(cat "$TMP/.wrapper-status" 2>/dev/null)
if [[ "$st" == *"vm-229, VM isolation"* && "$st" != *localhost* ]]; then
  ok "a failed isolation play is called that ($st)"
else
  bad "isolation label" "status=$st"
fi

# --- 11b. rc=0 with a bad recap must still exit non-zero ------------------
# Ansible does not always signal a bad host through its exit status, and the
# wrapper used to `exit "$rc"` after writing FAIL to the status file — so the
# record said FAIL and the exit code said success. launchd believes the exit
# code, so the weekly verify would have looked green while recording a failure.
# Same defect was found in claude-update.sh on 2026-08-18 and fixed there first.
make_stubs 10 0 "$RECAP_RED"
run_wrapper; rc=$?
st=$(cat "$TMP/.wrapper-status" 2>/dev/null)
if (( rc != 0 )) && [[ "$st" == FAIL* ]]; then
  ok "a bad recap under a zero exit code still fails the run ($st)"
else
  bad "rc=0 with a bad recap" "rc=$rc status=$st"
fi

# --- 12. the run at login ---------------------------------------------------
# launchd runs a missed Monday 05:30 at the next WAKE, and not at all after a
# power-off — the gap that skipped the watchdog and the backup pull on
# 2026-10-11. A verify is read-only and idempotent, so the agent simply also
# runs at load. At login the network may not be up, and the floor above would
# then record "inventory resolved only 0 host(s)" as the week's verdict: a
# recorded FAIL that cannot change until the job fires again. So the wrapper
# asks the inventory again for a bounded time before it believes an empty one.
#
# 12a. An inventory that is empty twice and then resolves is USED.
{
  print -r -- '#!/bin/sh'
  print -r -- "n=\$(cat '$TMP/asks' 2>/dev/null || echo 0); n=\$((n+1)); echo \$n >'$TMP/asks'"
  print -r -- "[ \$n -lt 3 ] && exit 0"
  print -r -- "i=0; while [ \$i -lt 10 ]; do echo '  |--vm-4\$i'; i=\$((i+1)); done"
} >"$STUBS/ansible-inventory"
{
  print -r -- '#!/bin/sh'
  print -r -- "cat <<'EOF'
$RECAP_GREEN
EOF"
} >"$STUBS/ansible-playbook"
chmod +x "$STUBS/ansible-inventory" "$STUBS/ansible-playbook"
rm -f "$TMP/asks" "$TMP/.wrapper-status"
WRAPPER_WAIT=60 run_wrapper; rc=$?
st=$(cat "$TMP/.wrapper-status" 2>/dev/null)
if (( rc == 0 )) && [[ "$st" == OK* && "$(cat "$TMP/asks")" == 3 ]]; then
  ok "an inventory that resolves during the wait is used ($st)"
else
  bad "inventory late" "rc=$rc asks=$(cat "$TMP/asks" 2>/dev/null) status=$st"
fi

# 12b. The agent runs at load and keeps its Monday slot.
verdict=$(python3 - "$HERE/../scripts/no.justresults.vm-verify.plist" <<'PY'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
problems = []
if p.get("RunAtLoad") is not True:
    problems.append("RunAtLoad is not true")
slot = p.get("StartCalendarInterval") or {}
if (slot.get("Weekday"), slot.get("Hour"), slot.get("Minute")) != (1, 5, 30):
    problems.append("the Monday 05:30 slot is gone: %r" % slot)
print("; ".join(problems))
PY
)
if [[ -z "$verdict" ]]; then
  ok "the agent runs at load and still on Mondays at 05:30"
else
  bad "vm-verify plist" "$verdict"
fi

# --- 13. one run must not become two findings -----------------------------
#
# vm-verify leaves two records of the same firing: launchd's exit code and
# ~/.vm-verify-status. Reading both as verdicts is how the 2026-08-25 report
# said "3 PROBLEM(S)" when vm-222's guard.py drift and a memory note were all
# that was wrong — the fault was counted once as `vm-verify — last exit code 2`
# and once as `weekly fleet verify — last run FAILED`.
#
# The file wins, because vm-verify.sh's record() writes it on EVERY path out
# including the refusals, so it carries strictly more than the exit code. The
# demotion is therefore specific to vm-verify and must not leak to an agent
# whose exit code is the only record there is.
print -r -- ""
print -r -- "## one run, one finding"

eval "$(sed -n '/^check_agent() {/,/^}/p' "$WATCHDOG")"
typeset -f check_agent >/dev/null || {
  print -r -- "could not extract check_agent from $WATCHDOG"; exit 1; }
eval "$(sed -n '/^typeset -A AGENT_STATUS_READER$/,/^AGENT_STATUS_READER=(/p' "$WATCHDOG")"

# A stub launchctl, because the real one answers about this machine and the
# assertions are about what the function DOES with an answer.
STUB="$TMP/bin"; mkdir -p "$STUB"
# The program path must be one that genuinely EXISTS on both platforms, because
# check_agent's second assertion is `[[ -e $prog ]]`. /bin/true is not that
# path: macOS has only /usr/bin/true, so a fixture naming it fails the "program
# missing" branch on the machine this actually runs on and passes on CI.
cat >"$STUB/launchctl" <<'STUBEOF'
#!/bin/sh
printf '\tprogram = %s\n' "${STUB_PROG:?}"
printf '\tlast exit code = %s\n' "${STUB_RC:-0}"
STUBEOF
chmod +x "$STUB/launchctl"
PATH="$STUB:$PATH"
export STUB_PROG="$WRAPPER" STUB_RC=0

STUB_RC=2 out=$(check_agent vm-verify); rc=$?
if (( rc == 0 )) && [[ "$out" == *"weekly fleet verify"* ]]; then
  ok "vm-verify's exit code is corroboration, and names its carrier ($out)"
else
  bad "agent demotion" "rc=$rc out=$out"
fi

STUB_RC=2 out=$(check_agent claude-update); rc=$?
if (( rc != 0 )) && [[ "$out" == *"exit code 2"* ]]; then
  ok "an agent with no status-file reader still fails on its exit code ($out)"
else
  bad "demotion leaked" "rc=$rc out=$out"
fi

# The demotion is about the VERDICT, not about looking. An agent whose program
# was deleted is the 2026-08-09 case and stays a failure whatever else reads it.
STUB_PROG=/no/such/program out=$(check_agent vm-verify); rc=$?
if (( rc != 0 )) && [[ "$out" == *missing* ]]; then
  ok "a demoted agent still fails when its program is gone ($out)"
else
  bad "agent demotion too broad" "rc=$rc out=$out"
fi

printf '#!/bin/sh\nexit 1\n' >"$STUB/launchctl"
out=$(check_agent vm-verify); rc=$?
if (( rc != 0 )) && [[ "$out" == *"not loaded"* ]]; then
  ok "a demoted agent still fails when it is not loaded ($out)"
else
  bad "agent demotion too broad" "rc=$rc out=$out"
fi

# --- 12. the two halves agree on the file ---------------------------------
# The wrapper writes it and the watchdog reads it. One path, declared in two
# scripts, is how a check quietly stops watching anything.
w_default=$(sed -n 's/^STATUS=.*VM_VERIFY_STATUS:-\$HOME\/\([^}]*\)}.*/\1/p' "$WRAPPER" | head -1)
d_default=$(sed -n 's/^VERIFY_STATUS=.*WATCHDOG_VERIFY_STATUS:-\$HOME\/\([^}]*\)}.*/\1/p' "$WATCHDOG" | head -1)
if [[ -n "$w_default" && "$w_default" == "$d_default" ]]; then
  ok "wrapper and watchdog agree on the status file (~/$w_default)"
else
  bad "status path agreement" "wrapper=${w_default:-?} watchdog=${d_default:-?}"
fi

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
