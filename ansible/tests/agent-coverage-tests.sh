#!/bin/zsh
# Every scheduled job this repo ships must be WATCHED by the estate watchdog.
#
# claude-update.sh shipped on 2026-08-18 with a plist and no watchdog entry. Its
# first launchd firing, 2026-08-24 04:30, died on PATH having updated nothing;
# the agent sat at "last exit code 1" for a week and no report mentioned it. The
# job's own header argued it needed no liveness check because version drift
# would expose a stalled updater -- which is false, since a fleet that stops
# updating together stays at drift 0 and reads as aligned.
#
# So the invariant is one-directional and structural: every
# scripts/no.justresults.<label>.plist must appear in the watchdog's agent loop.
# The reverse does not hold -- aios-briefing and aios-status-endpoint are watched
# here but their plists are deployed from elsewhere.
#
# Reads both artifacts rather than restating either, so a new plist fails HERE
# rather than in however many weeks it takes someone to notice the silence.
#
# Run: ansible/tests/agent-coverage-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$HERE/../scripts"
WATCHDOG="$SCRIPTS/estate-watchdog.sh"
PASS=0
FAIL=0
ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

print -r -- "Tests for scheduled-agent coverage"
print -r -- ""

# The loop body, extracted rather than hardcoded: `for a in <labels>; do`
# continued over as many lines as it takes.
watched=$(sed -n '/^  for a in /,/; do$/p' "$WATCHDOG" | tr '\\\n' '  ' \
            | sed 's/.*for a in //; s/;[[:space:]]*do[[:space:]]*$//' | tr -s ' ')

if [[ -n "$watched" ]]; then
  ok "the watchdog's agent list is readable — $watched"
else
  bad "agent list" "could not extract the 'for a in ...' loop from $WATCHDOG"
fi

# --- 1. every plist in scripts/ is watched --------------------------------
typeset -a plists unwatched
plists=(${SCRIPTS}/no.justresults.*.plist(N))
if (( ${#plists[@]} == 0 )); then
  bad "plists found" "no plist in $SCRIPTS — this suite would pass vacuously"
else
  for p in "${plists[@]}"; do
    label="${${p:t:r}#no.justresults.}"
    [[ " $watched " == *" $label "* ]] || unwatched+=("$label")
  done
  if (( ${#unwatched[@]} == 0 )); then
    ok "all ${#plists[@]} scheduled jobs appear in the watchdog's agent list"
  else
    bad "unwatched job(s)" "${(j:, :)unwatched} — add to the 'for a in' loop in estate-watchdog.sh"
  fi
fi

# --- 2. the check can fail ------------------------------------------------
# house/verification.md §2: name an input that makes it fire, or it is
# decoration. A label no plist declares must NOT be reported as covered.
if [[ " $watched " == *" no-such-agent "* ]]; then
  bad "the check can fail" "a nonexistent label matched the watched list"
else
  ok "a label that is not in the list does not match (the check can fail)"
fi

# --- 3. each plist points at a program that exists IN THIS CHECKOUT ---------
# A registered agent whose program was archived is the 2026-08-09 case: launchd
# reports it fine and it never runs. check_agent asserts this at runtime; here
# the same assertion is made against the repo, where it is cheap.
#
# Judged relative to this checkout, never as the absolute path the plist carries.
# The first version tested `[[ -e $prog ]]` against /Users/leifnaess/..., which
# exists on bb and on no runner: green on the control node, red in CI, and
# asserting the machine rather than the repo. Both halves are kept, because a
# plist pointing outside ansible/scripts is the archived-path bug even when the
# file it names happens to exist.
typeset -a broken
for p in "${plists[@]}"; do
  prog=$(sed -n 's|.*<string>\(/[^<]*\.sh\)</string>.*|\1|p' "$p" | head -1)
  [[ -n "$prog" ]] || { broken+=("${p:t} declares no program"); continue; }
  [[ "$prog" == */ansible/scripts/*.sh ]] ||
    broken+=("${p:t} -> $prog is not under ansible/scripts")
  [[ -e "$SCRIPTS/${prog:t}" ]] ||
    broken+=("${p:t} -> ${prog:t} is not in this checkout")
done
if (( ${#broken[@]} == 0 )); then
  ok "every plist names a script that is in ansible/scripts here"
else
  bad "plist program" "${(j:; :)broken}"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
