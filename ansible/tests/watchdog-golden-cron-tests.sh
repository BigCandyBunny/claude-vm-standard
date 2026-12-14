#!/usr/bin/env zsh
# Tests for three watchdog checks that were inline `bash -c` strings, and so
# untestable, until each of them misreported:
#
#   check_golden_checkout   2026-11-27: the golden checkout was on a branch with
#                           no upstream. `@{u}` failed, `behind` came back empty,
#                           and the report read "[: : integer expression
#                           expected / commit(s) behind origin" — a FAIL whose
#                           text never named the actual fault.
#   check_hermes_cron_jobs  labelled "all 4 cron jobs present" and asserting
#                           `>= 4` while the store held 5, so deleting any one
#                           job passed.
#   check_hermes_telegram   2026-12-13: red for two days over a working Telegram.
#                           It parsed the interpreter out of the unit's
#                           ExecStart, and a Hermes update quoted that path and
#                           pointed it at a launcher.
#
# All are extracted from the watchdog with sed rather than copied, so the suite
# cannot drift from the thing that runs. The golden checkout is a real git repo
# against a local bare origin; the ssh hop is stubbed. No fleet, no network, so
# it belongs in `make check`.
#
# Run: ansible/tests/watchdog-golden-cron-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

for fn in check_golden_checkout check_hermes_cron_jobs check_hermes_telegram; do
  eval "$(sed -n "/^${fn}() {/,/^}/p" "$WATCHDOG")"
  typeset -f "$fn" >/dev/null || { print -r -- "could not extract $fn from $WATCHDOG"; exit 1; }
done

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# --- check_golden_checkout -------------------------------------------------
print -r -- "## check_golden_checkout"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
G() { git -C "$1" "${@:2}" >/dev/null 2>&1; }

git init -q --bare -b master "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/seed" 2>/dev/null
G "$TMP/seed" commit -q --allow-empty -m one
G "$TMP/seed" push -q origin master
git clone -q "$TMP/origin.git" "$TMP/golden" 2>/dev/null

GOLDEN_SRC="$TMP/golden"
GOLDEN_BRANCH=master

out=$(check_golden_checkout); rc=$?
(( rc == 0 )) && [[ "$out" == *clean* && "$out" == *"$(git -C "$TMP/golden" rev-parse --short HEAD)"* ]] \
  && ok "current and clean passes with the sha ($out)" \
  || bad "clean" "rc=$rc out=$out"

# The 2026-11-27 case: a branch with no upstream.
G "$TMP/golden" checkout -q -b refactor/shipgh
out=$(check_golden_checkout); rc=$?
(( rc != 0 )) && [[ "$out" == *refactor/shipgh* && "$out" == *master* ]] \
  && ok "a branch other than master fails and names both ($out)" \
  || bad "wrong branch" "rc=$rc out=$out"
[[ "$out" != *"integer expression"* && "$out" != *"fatal:"* ]] \
  && ok "no shell or git noise in the finding" \
  || bad "wrong branch noise" "$out"

G "$TMP/golden" checkout -q --detach master
out=$(check_golden_checkout); rc=$?
(( rc != 0 )) && [[ "$out" == *detached* ]] \
  && ok "a detached HEAD fails and says so ($out)" \
  || bad "detached" "rc=$rc out=$out"
G "$TMP/golden" checkout -q master

# Behind: origin moves on, the checkout does not.
G "$TMP/seed" commit -q --allow-empty -m two
G "$TMP/seed" push -q origin master
out=$(check_golden_checkout); rc=$?
(( rc != 0 )) && [[ "$out" == "1 commit(s) behind origin/master"* ]] \
  && ok "behind origin fails with the count ($out)" \
  || bad "behind" "rc=$rc out=$out"
G "$TMP/golden" merge -q --ff-only origin/master

# A narrowed remote.origin.fetch never moves origin/master, so a fetch that
# relies on it reads "0 behind" against a stale ref — green while the deploy
# ships an old standard. The deploy's ~/.claude fetch names its refspec for this
# reason; so must this one.
G "$TMP/seed" push -q origin master:other
G "$TMP/golden" config remote.origin.fetch '+refs/heads/other:refs/remotes/origin/other'
G "$TMP/seed" commit -q --allow-empty -m three
G "$TMP/seed" push -q origin master
out=$(check_golden_checkout); rc=$?
(( rc != 0 )) && [[ "$out" == "1 commit(s) behind origin/master"* ]] \
  && ok "a narrowed fetch refspec cannot hide being behind ($out)" \
  || bad "narrow refspec" "rc=$rc out=$out"
G "$TMP/golden" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
G "$TMP/golden" fetch -q origin
G "$TMP/golden" merge -q --ff-only origin/master

print -r -- x > "$TMP/golden/stray"
out=$(check_golden_checkout); rc=$?
(( rc != 0 )) && [[ "$out" == "1 local change(s)"* ]] \
  && ok "a dirty checkout fails ($out)" \
  || bad "dirty" "rc=$rc out=$out"
rm -f "$TMP/golden/stray"

GOLDEN_SRC="$TMP/nowhere"
out=$(check_golden_checkout); rc=$?
(( rc != 0 )) && [[ "$out" == "no checkout at"* ]] \
  && ok "a missing checkout fails ($out)" \
  || bad "missing" "rc=$rc out=$out"

# --- check_hermes_cron_jobs ------------------------------------------------
print -r -- ""
print -r -- "## check_hermes_cron_jobs"

STUB_OUT=""
STUB_RC=0
cron_stub() { print -r -- "$*" > "$TMP/ssh-args"; print -r -- "$STUB_OUT"; return $STUB_RC }
typeset -a SSH
SSH=(cron_stub)
VM225="leif@stub"
HERMES_CRON_JOBS="Topic news digest,Inbox scan,Insights digest,Estate watchdog,YOLO daily report"

listing() {
  local n
  print -r -- "  Scheduled Jobs"
  for n in "$@"; do
    print -r -- ""
    print -r -- "  0123456789ab [active]"
    print -r -- "    Name:      $n"
    print -r -- "    Schedule:  0 7 * * *"
  done
}

STUB_OUT=$(listing "Topic news digest" "Inbox scan" "Insights digest" "Estate watchdog" "YOLO daily report")
out=$(check_hermes_cron_jobs); rc=$?
(( rc == 0 )) && [[ "$out" == *"5 of 5"* ]] \
  && ok "all expected jobs present passes ($out)" \
  || bad "all present" "rc=$rc out=$out"

# The case `>= 4` let through: five expected, one gone.
STUB_OUT=$(listing "Topic news digest" "Inbox scan" "Insights digest" "Estate watchdog")
out=$(check_hermes_cron_jobs); rc=$?
(( rc != 0 )) && [[ "$out" == *"YOLO daily report"* ]] \
  && ok "one missing job fails and names it ($out)" \
  || bad "one missing" "rc=$rc out=$out"

# Names are matched whole, not as substrings.
STUB_OUT=$(listing "Topic news digest" "Inbox scan v2" "Insights digest" "Estate watchdog" "YOLO daily report")
out=$(check_hermes_cron_jobs); rc=$?
(( rc != 0 )) && [[ "$out" == *"Inbox scan"* ]] \
  && ok "a near-match name does not count ($out)" \
  || bad "near match" "rc=$rc out=$out"

# An extra job is not a fault, but it is said.
STUB_OUT=$(listing "Topic news digest" "Inbox scan" "Insights digest" "Estate watchdog" "YOLO daily report" "Something new")
out=$(check_hermes_cron_jobs); rc=$?
(( rc == 0 )) && [[ "$out" == *"Something new"* ]] \
  && ok "an unexpected extra job passes and is named ($out)" \
  || bad "extra" "rc=$rc out=$out"

# An unreadable store is a failure, never zero jobs read as fine.
STUB_OUT=""; STUB_RC=255
out=$(check_hermes_cron_jobs); rc=$?
(( rc != 0 )) && [[ "$out" == *"could not list"* ]] \
  && ok "a failed ssh hop fails ($out)" \
  || bad "ssh failure" "rc=$rc out=$out"
STUB_RC=0

# --- check_hermes_telegram -------------------------------------------------
print -r -- ""
print -r -- "## check_hermes_telegram"

PY="${PY:-python3}"
NOW=1797246432   # 2026-12-14 11:07:12 UTC, when the fixture was captured

# What vm-225 answers: "<its clock> <the gateway's MainPID>", then
# gateway_state.json, captured 2026-12-14 and trimmed to the keys around the
# ones read. Arguments: state, writer_pid, heartbeat, MainPID, error_message.
tg_answer() {
  print -r -- "$NOW ${4:-1912384}"
  print -r -- '{"pid":1912384,"kind":"hermes-gateway","gateway_state":"running","platforms":{"telegram":{"state":"'"${1:-connected}"'","error_code":null,"error_message":'"${5:-null}"',"updated_at":"2026-12-14T01:14:34.133139+00:00","writer_pid":'"${2:-1912384}"',"needs_attention":false,"retrying_since":null}},"updated_at":"'"${3:-2026-12-14T11:06:45.979505+00:00}"'","code_version":"1.0.2"}'
}

# Connected ten hours ago and still connected: only the file's own heartbeat
# has to be fresh, never the time of the last state change.
STUB_OUT=$(tg_answer)
out=$(check_hermes_telegram); rc=$?
(( rc == 0 )) && [[ "$out" == *"connected"* && "$out" == *"1912384"* ]] \
  && ok "connected under the running gateway passes ($out)" \
  || bad "connected" "rc=$rc out=$out"

args=$(<"$TMP/ssh-args")
[[ "$args" == "leif@stub "* && "$args" == *"show hermes-gateway -p MainPID --value"* \
   && "$args" == *"cat /home/leif/projects/hermes/gateway_state.json"* ]] \
  && ok "it asks vm-225 for the gateway's PID and the state file" \
  || bad "remote command" "$args"

# What Hermes writes when polling dies mid-session (DEGRADED_STATUS_MESSAGE).
STUB_OUT=$(tg_answer retrying "" "" "" '"connected but not yet confirmed active; recovering in background"')
out=$(check_hermes_telegram); rc=$?
(( rc != 0 )) && [[ "$out" == *"retrying"* && "$out" == *"recovering in background"* ]] \
  && ok "retrying fails with Hermes's own reason ($out)" \
  || bad "retrying" "rc=$rc out=$out"

# Only "connected" passes: any other state is a fault, not a list of known ones.
STUB_OUT=$(tg_answer fatal)
out=$(check_hermes_telegram); rc=$?
(( rc != 0 )) && [[ "$out" == "telegram is fatal" ]] \
  && ok "a state that is neither connected nor retrying fails ($out)" \
  || bad "fatal" "rc=$rc out=$out"

# A restart merges into the old file, so the entry can outlive its process.
STUB_OUT=$(tg_answer connected 1111)
out=$(check_hermes_telegram); rc=$?
(( rc != 0 )) && [[ "$out" == *"1111"* && "$out" == *"1912384"* ]] \
  && ok "an earlier process's 'connected' fails and names both PIDs ($out)" \
  || bad "old writer" "rc=$rc out=$out"

# systemd reports MainPID=0 for a stopped unit.
STUB_OUT=$(tg_answer connected 1912384 "" 0)
out=$(check_hermes_telegram); rc=$?
(( rc != 0 )) && [[ "$out" == *"not running"* ]] \
  && ok "a stopped gateway fails ($out)" \
  || bad "stopped" "rc=$rc out=$out"

# The heartbeat bound is 10 minutes: 9 passes, 11 does not. The finding names the
# moment, not the age: an age differs every morning, and one fault would be NEW
# each time.
STUB_OUT=$(tg_answer connected 1912384 "2026-12-14T10:58:12+00:00")
out=$(check_hermes_telegram); rc=$?
(( rc == 0 )) \
  && ok "a heartbeat 9 minutes old passes ($out)" \
  || bad "fresh heartbeat" "rc=$rc out=$out"

STUB_OUT=$(tg_answer connected 1912384 "2026-12-14T10:56:12+00:00")
out=$(check_hermes_telegram); rc=$?
STUB_OUT="$((NOW + 86400)) ${STUB_OUT#* }"
next=$(check_hermes_telegram)
(( rc != 0 )) && [[ "$out" == *"2026-12-14 10:56 UTC"* && "$out" == "$next" ]] \
  && ok "one 11 minutes old fails, in the same words a day later ($out)" \
  || bad "stale heartbeat" "rc=$rc out=$out next=$next"

STUB_OUT="$NOW 1912384
{\"platforms\":{},\"updated_at\":\"2026-12-14T11:06:45+00:00\"}"
out=$(check_hermes_telegram); rc=$?
(( rc != 0 )) && [[ "$out" == *"no telegram"* ]] \
  && ok "no telegram entry fails ($out)" \
  || bad "no entry" "rc=$rc out=$out"

# A changed format is a red that says so, never a traceback and never a pass.
typeset -A ODD
ODD=(
  "not JSON"      "$NOW 1912384
{\"platforms\":"
  "platforms is a list" "$NOW 1912384
{\"platforms\":[],\"updated_at\":\"2026-12-14T11:06:45+00:00\"}"
  "no heartbeat"  "$NOW 1912384
{\"platforms\":{\"telegram\":{\"state\":\"connected\",\"writer_pid\":1912384}}}"
  "empty answer"  ""
)
for k in "${(@k)ODD}"; do
  STUB_OUT="${ODD[$k]}"
  out=$(check_hermes_telegram 2>&1); rc=$?
  (( rc != 0 )) && [[ "$out" == *"cannot read gateway_state.json"* && "$out" != *Traceback* ]] \
    && ok "$k fails and says the file is unreadable ($out)" \
    || bad "$k" "rc=$rc out=$out"
done

STUB_OUT=$(tg_answer); STUB_RC=255
out=$(check_hermes_telegram); rc=$?
(( rc != 0 )) && [[ "$out" == *"could not fetch"* ]] \
  && ok "a failed ssh hop fails ($out)" \
  || bad "ssh failure" "rc=$rc out=$out"
STUB_RC=0

# The check that runs is the one tested here.
grep -qE '^  check "telegram connected" check_hermes_telegram$' "$WATCHDOG" \
  && ok "the watchdog calls it" \
  || bad "wiring" "no 'check \"telegram connected\" check_hermes_telegram' in the watchdog"

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
