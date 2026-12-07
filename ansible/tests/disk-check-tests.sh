#!/usr/bin/env zsh
# Tests for estate-watchdog.sh's disk checks: the wiring between the ssh hop
# and disk_check.py, whose verdicts tests/test_disk_check.py covers.
#
# The functions are extracted from the watchdog with sed rather than copied, so
# the tests cannot drift from the thing that runs. The ssh hop is the SSH array,
# replaced by a stub, so every branch runs offline and this suite is in
# `make check`.
#
# What matters here: an unreachable host or a failed pvesh is a FAILURE, never
# an empty answer read as a clean disk; a note stays a note; and every finding
# lands in FAILURES in the CURRENT shell, not in a subshell that discards it.
#
# Run: ansible/tests/disk-check-tests.sh
set -uo pipefail

HERE="${0:A:h}"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
DISK_CHECK="$HERE/../scripts/disk_check.py"
PY="${PY:-python3}"
PVE_HOST="root@192.0.2.11"
PVE_DISK_PROBE="probe"
PASS=0
FAIL=0

for fn in check check_root_fill disk_verdict check_pve_disk; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$WATCHDOG")"
  typeset -f "$fn" >/dev/null || { print -r -- "could not extract $fn from $WATCHDOG"; exit 1; }
done

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

# The stub stands in for the ssh hop: STUB_OUT is what the remote printed,
# STUB_RC its exit status. What it was asked goes to a file, because the
# checks call it inside $(...), where a variable set would not survive.
STUB_OUT=""
STUB_RC=0
ARGS_FILE=$(mktemp)
trap 'rm -f "$ARGS_FILE"' EXIT
ssh_stub() { print -r -- "$*" >"$ARGS_FILE"; print -r -- "$STUB_OUT"; return $STUB_RC }
stub_args() { cat "$ARGS_FILE" }
typeset -a SSH
SSH=(ssh_stub)

DF='Filesystem     1024-blocks     Used Available Capacity Mounted on
/dev/sda1        120791536 55182444  65592708      PCT% /'

envelope() {  # envelope <tank10 used fraction> <extra backup vmid or "">
  "$PY" -c '
import json, sys
G = 1024**3
st = lambda n, f: {"storage": n, "active": 1, "enabled": 1, "total": 100*G, "used": int(100*G*f)}
bk = lambda v: {"vmid": v, "ctime": 1796000000, "size": G, "volid": f"b:backup/vzdump-qemu-{v}.vma.zst"}
vmids = [222] + ([int(sys.argv[2])] if sys.argv[2] else [])
print(json.dumps({"storage": [st("fast10", 0.2), st("tank10", float(sys.argv[1]))],
                  "backups": {"proxmox_backup": [bk(v) for v in vmids]},
                  "guests": [{"vmid": 222}], "jobs": []}))' "$1" "$2"
}

# run <fn>: OUT is what it printed; FAILURES and CHECKS are what it recorded,
# from a second call in THIS shell, since $(...) is a subshell.
typeset -a FAILURES
run() { FAILURES=(); CHECKS=0; OUT=$("$@"); FAILURES=(); CHECKS=0; "$@" >/dev/null; }

print -r -- "Tests for the watchdog's disk checks"
print -r -- ""

# --- root fill on a VM -------------------------------------------------------
STUB_OUT="${DF/PCT/46}"; STUB_RC=0
out=$(check_root_fill 192.0.2.22); rc=$?
if (( rc == 0 )) && [[ "$out" == "46% (53G of 115G)" ]] && [[ "$(stub_args)" == "leif@192.0.2.22 df -Pk /" ]]; then
  ok "a healthy root passes with its numbers ($out)"
else
  bad "healthy root" "rc=$rc out=$out args=$(stub_args)"
fi

STUB_OUT="${DF/PCT/85}"
out=$(check_root_fill 192.0.2.22); rc=$?
(( rc == 75 )) && ok "a root at 85% is a note (rc 75)" || bad "root at 85%" "rc=$rc out=$out"

STUB_OUT="${DF/PCT/93}"
out=$(check_root_fill 192.0.2.22); rc=$?
(( rc == 1 )) && [[ "$out" == "over 90%, now 93% (53G of 115G)" ]] && ok "a root at 93% fails ($out)" || bad "root at 93%" "rc=$rc out=$out"

STUB_OUT="ssh: connect to host 192.0.2.22 port 22: Operation timed out"; STUB_RC=255
out=$(check_root_fill 192.0.2.22); rc=$?
if (( rc != 0 && rc != 75 )) && [[ "$out" == *"could not read"* ]]; then
  ok "an unreachable host fails rather than reading as empty ($out)"
else
  bad "unreachable host" "rc=$rc out=$out"
fi
STUB_RC=0

# --- the verdict dispatcher --------------------------------------------------
disk_verdict ok "x" >/dev/null;   r1=$?
disk_verdict note "x" >/dev/null; r2=$?
disk_verdict fail "x" >/dev/null; r3=$?
disk_verdict bogus "x" >/dev/null; r4=$?
if (( r1 == 0 && r2 == 75 && r3 == 1 && r4 == 1 )); then
  ok "ok/note/fail map to 0/75/1 and an unknown verdict fails"
else
  bad "disk_verdict" "ok=$r1 note=$r2 fail=$r3 bogus=$r4"
fi

# --- pve: one check per finding, in this shell -------------------------------
STUB_OUT=$(envelope 0.95 101); STUB_RC=0
run check_pve_disk
if (( CHECKS == 4 )) && (( ${#FAILURES[@]} == 1 )) && [[ "${FAILURES[1]}" == "pve storage tank10 — over 90%, now 95%"* ]]; then
  ok "four findings checked, the full pool is the one FAILURE (${FAILURES[1]})"
else
  bad "pve findings" "checks=$CHECKS failures=${(j:|:)FAILURES}"
fi
if [[ "$OUT" == *"  note  pve backups of deleted guests — 1 backups of deleted VMIDs 101"* ]]; then
  ok "a backup of a deleted VMID is a note, not a failure"
else
  bad "orphan note" "$OUT"
fi
[[ "$(stub_args)" == "root@192.0.2.11 probe" ]] && ok "the probe goes to PVE_HOST" || bad "probe target" "$(stub_args)"

STUB_OUT=$(envelope 0.2 ""); STUB_RC=0
run check_pve_disk
(( CHECKS == 4 && ${#FAILURES[@]} == 0 )) && ok "a healthy pve is four passes" || bad "healthy pve" "checks=$CHECKS failures=${(j:|:)FAILURES}"

STUB_OUT=""; STUB_RC=255
run check_pve_disk
if (( CHECKS == 1 && ${#FAILURES[@]} == 1 )) && [[ "${FAILURES[1]}" == *"192.0.2.11"* ]]; then
  ok "an unreachable pve is one FAILURE naming it (${FAILURES[1]})"
else
  bad "unreachable pve" "checks=$CHECKS failures=${(j:|:)FAILURES}"
fi

# A pvesh that died half-way under set -e: ssh exits non-zero, but suppose a
# wrapper swallowed it -- the truncated JSON must still fail, never pass.
STUB_OUT='{"storage":[{"storage":"local"'; STUB_RC=0
run check_pve_disk
(( CHECKS == 1 && ${#FAILURES[@]} == 1 )) && ok "a truncated document is one FAILURE (${FAILURES[1]})" \
  || bad "truncated document" "checks=$CHECKS failures=${(j:|:)FAILURES}"

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
