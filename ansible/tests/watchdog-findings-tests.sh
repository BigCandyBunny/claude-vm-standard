#!/usr/bin/env zsh
# Tests for the half of the watchdog that decides what to SAY about a finding,
# as opposed to whether one exists.
#
# The bug this suite pins: on 2026-08-25 the report carried 3 PROBLEMs, of which
# two were the previous Monday's vm-222 failure — already worked on, and unable
# to change before the following Monday 05:30 whatever anyone did — and one was
# a memory note Claude Code had written to itself. Three different mechanisms,
# one class: the watchdog restating its own history in the voice it uses for a
# fire. The functions here are what stop that, so they are worth pinning
# individually:
#
#   finding_key    identity that survives a day passing but not a changed fault
#   next_fire      when the job that owns a latched record fires again
#   render_finding NEW vs REPEAT, and the two lines that make a repeat actionable
#
# Every function is EXTRACTED from the watchdog with sed rather than copied, so
# the suite cannot drift from the thing that runs — same technique as
# vm-verify-tests.sh and openrouter-credit-tests.sh. `now` is injected into every
# assertion, so nothing here depends on the day it runs.
#
# Run: ansible/tests/watchdog-findings-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

TAB=$'\t'   # `print -r` does not expand \t, and the state file is tab-separated

for fn in finding_key load_findings save_findings next_fire render_finding; do
  eval "$(sed -n "/^${fn}() {/,/^}/p" "$WATCHDOG")"
  typeset -f "$fn" >/dev/null || {
    print -r -- "could not extract $fn from $WATCHDOG"; exit 1; }
done

# The declarations those functions close over. Extracted too, for the same
# reason: a test that hardcodes REMEDY passes after someone empties it.
eval "$(sed -n '/^typeset -A REMEDY$/,/^REMEDY=(/p' "$WATCHDOG")"
PY="${WATCHDOG_PY:-/usr/bin/python3}"
[[ -x "$PY" ]] || PY=$(command -v python3)
AGENT_DIR="$TMP/agents"
mkdir -p "$AGENT_DIR"

# write_plist <agent> <body-xml> — an installed plist, in the real format.
write_plist() {
  cat >"$AGENT_DIR/no.justresults.$1.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>no.justresults.$1</string>
    <key>ProgramArguments</key><array><string>/bin/true</string></array>
$2
</dict>
</plist>
XML
}

WEEKLY='    <key>StartCalendarInterval</key>
    <dict><key>Weekday</key><integer>1</integer><key>Hour</key><integer>5</integer><key>Minute</key><integer>30</integer></dict>'
DAILY='    <key>StartCalendarInterval</key>
    <dict><key>Hour</key><integer>6</integer><key>Minute</key><integer>40</integer></dict>'

# epoch <YYYY-mm-dd HH:MM> — local time, GNU form then BSD form.
epoch() {
  local e
  e=$(date -d "$1" +%s 2>/dev/null)
  # With the seconds spelled out. BSD date fills any field the format does not
  # name from the CURRENT clock, so '%H:%M' alone gave two stamps a day apart
  # 86399 s between them whenever a second ticked between the two calls, and
  # "a day-old finding reads REPEAT" read NEW — about one run in eight.
  [[ "$e" == <-> ]] || e=$(date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null)
  [[ "$e" == <-> ]] || { print -r -- "cannot parse '$1'" >&2; exit 1; }
  print -r -- "$e"
}

# 2026-08-25 is a Tuesday, 2026-08-24 and 2026-08-31 are Mondays. Asserted
# rather than assumed, because every weekday case below rests on it.
print -r -- "## the calendar these tests assume"
for d wd in 2026-08-24 Mon 2026-08-25 Tue 2026-08-31 Mon; do
  got=$(date -d "$d" '+%a' 2>/dev/null || date -j -f '%Y-%m-%d' "$d" '+%a')
  [[ "$got" == "$wd" ]] && ok "$d is a $wd" || bad "$d" "got $got, expected $wd"
done

# --- finding_key -----------------------------------------------------------
#
# A day passing must not reset a finding's clock, and a DIFFERENT fault must not
# inherit an old one's. The age suffix is the only volatile part of any evidence
# string this watchdog produces, so it is the only thing normalised — a general
# digit-collapse would make vm-222 and vm-223 the same finding, which is the
# opposite mistake and a worse one.
print -r -- ""
print -r -- "## finding_key"

A="weekly fleet verify — last run FAILED — verify exited 2; failed: vm-222 (25h ago)"
B="weekly fleet verify — last run FAILED — verify exited 2; failed: vm-222 (49h ago)"
C="weekly fleet verify — last run FAILED — verify exited 2; failed: vm-223 (25h ago)"
D="weekly fleet verify — last run FAILED — verify exited 2; failed: vm-222 (3d ago)"
E="weekly fleet verify — last run FAILED — verify exited 2; failed: vm-222 (9d ago)"

[[ "$(finding_key "$A")" == "$(finding_key "$B")" ]] \
  && ok "a day passing keeps the identity" \
  || bad "age normalisation" "25h and 49h produced different keys"

[[ "$(finding_key "$A")" != "$(finding_key "$C")" ]] \
  && ok "a different host is a different finding" \
  || bad "over-normalisation" "vm-222 and vm-223 collapsed to one key"

[[ "$(finding_key "$D")" == "$(finding_key "$E")" ]] \
  && ok "the Nd form normalises too" \
  || bad "age normalisation" "3d and 9d produced different keys"

# The exit code IS part of the fault. verify exiting 2 (a host failed) and
# exiting 4 (the play reached no host) are different problems with different
# fixes, and merging them would hide the second behind the first.
F="weekly fleet verify — last run FAILED — verify exited 4; failed: vm-222 (25h ago)"
[[ "$(finding_key "$A")" != "$(finding_key "$F")" ]] \
  && ok "a different exit code is a different finding" \
  || bad "over-normalisation" "exit 2 and exit 4 collapsed to one key"

# A filling disk. Its numbers move daily; the fault (which disk, which
# threshold) does not, and must keep one identity. Crossing from 80% to 90%
# is a new fault, and so is another disk.
G="root fill .22 — over 90%, now 91% (95G of 104G)"
H="root fill .22 — over 90%, now 93% (97G of 104G)"
I="root fill .22 — over 80%, now 85% (88G of 104G)"
J="root fill .28 — over 90%, now 91% (95G of 104G)"
[[ "$(finding_key "$G")" == "$(finding_key "$H")" ]] \
  && ok "a disk filling further keeps the identity" \
  || bad "disk normalisation" "91% and 93% produced different keys"
[[ "$(finding_key "$G")" != "$(finding_key "$I")" ]] \
  && ok "crossing a threshold is a different finding" \
  || bad "over-normalisation" "over 80% and over 90% collapsed to one key"
[[ "$(finding_key "$G")" != "$(finding_key "$J")" ]] \
  && ok "another disk is a different finding" \
  || bad "over-normalisation" ".22 and .28 collapsed to one key"

[[ "$(finding_key "no unpushed standard on localhost — 1 uncommitted path(s) at 7630c71")" \
   == "no unpushed standard on localhost — 1 uncommitted path(s) at 7630c71" ]] \
  && ok "evidence with no age suffix is left alone" \
  || bad "finding_key" "rewrote a string it should have passed through"

# MULTI-LINE evidence. Plenty of checks produce it — `git fetch` failing prints
# four lines and a blank one — and the state file is ONE TAB-SEPARATED LINE per
# finding. A key holding a newline writes a record that reads back truncated at
# the first line, never matches the full key again, and so reports NEW every
# morning for ever: the precise bug this file exists to prevent, surviving in
# the case nobody tested. Found live on 2026-08-25, one run after the fix landed.
G=$'golden checkout in sync — Connection to github.com closed by remote host.\nfatal: Could not read from remote repository.\n\ncannot reach origin'
key=$(finding_key "$G")
[[ "$key" != *$'\n'* ]] \
  && ok "a key is a single line whatever the evidence looked like" \
  || bad "finding_key" "a newline survived into the key"

[[ "$key" != *$'\t'* ]] \
  && ok "a key carries no tab, so it cannot split the state file's fields" \
  || bad "finding_key" "a tab survived into the key"

# Collapsed, not truncated. The lines after the first are where a fetch failure
# actually says what went wrong, and two different faults whose first line
# matches must not become one finding.
[[ "$key" == *"cannot reach origin"* ]] \
  && ok "the later lines are kept, not dropped" \
  || bad "finding_key" "collapsed by truncating: $key"

H=$'golden checkout in sync — Connection to github.com closed by remote host.\nfatal: some other reason entirely'
[[ "$(finding_key "$H")" != "$key" ]] \
  && ok "two faults sharing a first line stay distinct" \
  || bad "finding_key" "truncation merged two different faults"

# --- next_fire -------------------------------------------------------------
print -r -- ""
print -r -- "## next_fire"

write_plist weekly "$WEEKLY"
write_plist daily "$DAILY"
write_plist nocal '    <key>RunAtLoad</key><true/>'

# Tuesday: the whole point. This is the case that made the 2026-08-25 report
# unactionable — "REPEAT since 08-24" with no way to know whether to wait.
got=$(next_fire weekly "$(epoch '2026-08-25 12:00')")
[[ "$got" == "Mon 2026-08-31 05:30|6" ]] \
  && ok "Tuesday noon -> the following Monday, 6 days out" \
  || bad "weekly from Tuesday" "got '$got'"

# Monday before the hour is TODAY. Reporting next week here would tell the
# reader to wait seven days for a run coming in ninety minutes.
got=$(next_fire weekly "$(epoch '2026-08-24 04:00')")
[[ "$got" == "Mon 2026-08-24 05:30|0" ]] \
  && ok "Monday 04:00 -> today, not next week" \
  || bad "weekly before the hour" "got '$got'"

got=$(next_fire weekly "$(epoch '2026-08-24 06:00')")
[[ "$got" == "Mon 2026-08-31 05:30|7" ]] \
  && ok "Monday 06:00 -> next Monday, not today" \
  || bad "weekly after the hour" "got '$got'"

got=$(next_fire daily "$(epoch '2026-08-25 05:00')")
[[ "$got" == "Tue 2026-08-25 06:40|0" ]] \
  && ok "daily before the hour -> today" \
  || bad "daily before the hour" "got '$got'"

got=$(next_fire daily "$(epoch '2026-08-25 07:00')")
[[ "$got" == "Wed 2026-08-26 06:40|1" ]] \
  && ok "daily after the hour -> tomorrow" \
  || bad "daily after the hour" "got '$got'"

# Silence, not a guess. A next-run time that is wrong is worse than one that is
# absent, because absent is visibly absent and wrong is not.
[[ -z "$(next_fire nocal "$(epoch '2026-08-25 12:00')")" ]] \
  && ok "a plist with no StartCalendarInterval says nothing" \
  || bad "next_fire" "invented a time for a job that has none"

[[ -z "$(next_fire does-not-exist "$(epoch '2026-08-25 12:00')")" ]] \
  && ok "a missing plist says nothing" \
  || bad "next_fire" "invented a time for an agent with no plist"

write_plist broken '    <key>StartCalendarInterval</key><dict><key>Weekday'
[[ -z "$(next_fire broken "$(epoch '2026-08-25 12:00')")" ]] \
  && ok "an unparsable plist says nothing" \
  || bad "next_fire" "did not survive malformed XML"

# --- render_finding --------------------------------------------------------
print -r -- ""
print -r -- "## render_finding"

write_plist vm-verify "$WEEKLY"
NOW=$(epoch '2026-08-25 06:40')
ENTRY="weekly fleet verify — last run FAILED — verify exited 2; failed: vm-222 (25h ago)"

out=$(render_finding "$ENTRY" "$NOW" "$NOW")
[[ "$out" == *"weekly fleet verify — NEW"* ]] \
  && ok "first sighting reads NEW" \
  || bad "render_finding" "first sighting did not say NEW: ${out%%$'\n'*}"

out=$(render_finding "$ENTRY" "$(epoch '2026-08-24 06:40')" "$NOW")
[[ "$out" == *"REPEAT since 08-24 (1d)"* ]] \
  && ok "a day-old finding reads REPEAT with its date" \
  || bad "render_finding" "got: ${out%%$'\n'*}"

# The two lines the 2026-08-25 report owed the reader and did not carry.
[[ "$out" == *"cannot clear before Mon 2026-08-31 05:30 (in 6d)"* ]] \
  && ok "a repeat says when it can next change" \
  || bad "render_finding" "no next-firing line: $out"

[[ "$out" == *"launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify"* ]] \
  && ok "a repeat says how to change it now" \
  || bad "render_finding" "no re-run line: $out"

# The evidence must survive intact. A headline that drops "failed: vm-222"
# leaves the reader knowing something is wrong and not what.
[[ "$out" == *"failed: vm-222"* ]] \
  && ok "the evidence is kept, not summarised away" \
  || bad "render_finding" "evidence lost: $out"

# A check_agent label IS an agent name, so it needs no REMEDY entry.
write_plist claude-update "$WEEKLY"
out=$(render_finding "claude-update — last exit code 2" "$NOW" "$NOW")
[[ "$out" == *"no.justresults.claude-update"* ]] \
  && ok "an agent label resolves itself, with no REMEDY entry" \
  || bad "render_finding" "did not derive the agent from the label: $out"

# Multi-line evidence must not break the bullet list either: an unindented
# continuation line reads as a new finding on a phone, and a blank one splits
# the message. Same fault as above, seen from the report's side.
out=$(render_finding "$G" "$NOW" "$NOW")
[[ "$(print -r -- "$out" | grep -c '^    ')" -ge 3 ]] \
  && ok "every evidence line is indented under its bullet" \
  || bad "render_finding" "continuation lines are not indented: $out"

[[ "$(print -r -- "$out" | grep -c '^$')" -eq 0 ]] \
  && ok "no blank line splits the finding" \
  || bad "render_finding" "a blank line survived into the bullet"

[[ "$(print -r -- "$out" | grep -c '^• ')" -eq 1 ]] \
  && ok "a multi-line finding is still exactly one bullet" \
  || bad "render_finding" "multi-line evidence produced more than one bullet"

# And it must survive the state file, which is the half that decides whether it
# says NEW tomorrow.
FINDINGS="$TMP/multiline-findings"
typeset -a FAILURES; FAILURES=("$G")
typeset -A FIRST_SEEN
D1=$(epoch '2026-08-24 06:40')
save_findings "$D1"
[[ "$(wc -l <"$FINDINGS" | tr -d ' ')" == 1 ]] \
  && ok "a multi-line finding writes exactly one state-file record" \
  || bad "save_findings" "wrote $(wc -l <"$FINDINGS" | tr -d ' ') lines for one finding"

load_findings
[[ "${FIRST_SEEN[$(finding_key "$G")]:-}" == "$D1" ]] \
  && ok "a multi-line finding reads back as the same finding tomorrow" \
  || bad "state round trip" "multi-line finding lost its date — it would read NEW for ever"

FINDINGS="$TMP/findings"

# A live check has no job to wait for and must not be given a fabricated one.
out=$(render_finding "aios /health — connection refused" "$NOW" "$NOW")
[[ "$out" != *"kickstart"* && "$out" != *"cannot clear"* ]] \
  && ok "a live finding gets no schedule and no re-run command" \
  || bad "render_finding" "attached a schedule to a live check: $out"
[[ "$out" == *"connection refused"* ]] \
  && ok "a live finding still carries its evidence" \
  || bad "render_finding" "lost the evidence: $out"

# --- the state file --------------------------------------------------------
#
# Round-trip through the format the watchdog writes. The property that matters
# is that a CLEARED finding disappears: an append-only file would make every
# fault permanent, which is the same failure as never forgetting the exit code.
print -r -- ""
print -r -- "## the findings state file"

FINDINGS="$TMP/findings"
typeset -a FAILURES
typeset -A FIRST_SEEN

DAY1=$(epoch '2026-08-24 06:40')
DAY2=$(epoch '2026-08-25 06:40')

# Round-tripped through the real pair, not through a reimplementation of the
# format: the property under test is that yesterday's write is readable by
# today's read, and a test that parses the file itself cannot see them disagree.
A_FAIL="weekly fleet verify — last run FAILED — failed: vm-222 (25h ago)"
B_FAIL="aios /health — connection refused"

FAILURES=("$A_FAIL" "$B_FAIL")
save_findings "$DAY1"
load_findings
(( ${#FIRST_SEEN[@]} == 2 )) \
  && ok "both findings survive a save/load round trip" \
  || bad "state round trip" "loaded ${#FIRST_SEEN[@]}, expected 2"

[[ "${FIRST_SEEN[$(finding_key "$A_FAIL")]:-}" == "$DAY1" ]] \
  && ok "a key holding spaces and an em dash round-trips intact" \
  || bad "state round trip" "the tab-separated key did not survive"

# The whole point of the file: a finding's clock is set once and does not
# restart every morning. If it did, everything would read NEW for ever and the
# file would be doing nothing at all.
FAILURES=("$A_FAIL" "$B_FAIL")
save_findings "$DAY2"
load_findings
[[ "${FIRST_SEEN[$(finding_key "$A_FAIL")]:-}" == "$DAY1" ]] \
  && ok "a second run preserves the original first-seen, not today's" \
  || bad "first-seen" "the clock restarted: got ${FIRST_SEEN[$(finding_key "$A_FAIL")]:-none}"

# Evidence aged by a day is the same finding. This is finding_key and the state
# file together, which is where the 2026-08-25 report would have gone wrong: the
# fleet-verify line carries "(25h ago)" one morning and "(49h ago)" the next.
FAILURES=("weekly fleet verify — last run FAILED — failed: vm-222 (49h ago)")
save_findings "$DAY2"
load_findings
[[ "${FIRST_SEEN[$(finding_key "$A_FAIL")]:-}" == "$DAY1" ]] \
  && ok "the same fault a day older keeps its original date" \
  || bad "first-seen" "an aged age-suffix reset the clock"

# A cleared finding must LEAVE. An append-only file would make every fault
# permanent, which is the same failure as launchd never forgetting an exit code
# — and it is how a mute list ends up hiding a live fault behind a stale entry.
(( ${#FIRST_SEEN[@]} == 1 )) \
  && ok "a finding that cleared drops out of the file" \
  || bad "self-clearing" "${#FIRST_SEEN[@]} entries remain, expected 1"

FAILURES=()
save_findings "$DAY2"
load_findings
(( ${#FIRST_SEEN[@]} == 0 )) \
  && ok "a clean run empties the file" \
  || bad "self-clearing" "${#FIRST_SEEN[@]} entries survived a clean run"

# A half-written line must not date a finding to 1970 — that would render as a
# REPEAT some 20000 days old, which reads as a bug rather than as a finding.
print -r -- "not-a-number${TAB}some finding" >"$FINDINGS"
load_findings
(( ${#FIRST_SEEN[@]} == 0 )) \
  && ok "a garbled line is skipped, not trusted" \
  || bad "state parsing" "accepted a non-numeric timestamp"

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
