#!/bin/zsh
# Tests for the watchdog's CI-health check.
#
# The check exists because aios CI was red on every run from 2026-08-07 to
# 2026-08-13 and nothing surfaced it. A check for that must itself be tested,
# or it joins the class of things that look like they are watching.
#
# The function is EXTRACTED from estate-watchdog.sh rather than copied, so these
# tests cannot drift from the code they test — the same argument negative-tests.sh
# makes for running verify.yml itself instead of a copy of its assertions.
#
# The first run of these caught a real defect: `status` is a read-only variable
# in zsh, so assigning to it aborted check_ci on EVERY repo. It had looked fine.
#
# Usage: ansible/tests/ci-watchdog-tests.sh
set -uo pipefail

WATCHDOG="$(dirname "$0")/../scripts/estate-watchdog.sh"
GH="${WATCHDOG_GH:-/opt/homebrew/bin/gh}"
PASS=0
FAIL=0

eval "$(sed -n '/^check_ci() {/,/^}/p' "$WATCHDOG")"

ok()   { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad()  { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

# --- guard: the extraction itself must have worked -------------------------
if ! typeset -f check_ci >/dev/null; then
  print -r -- "check_ci could not be extracted from $WATCHDOG — did it get renamed?"
  exit 1
fi

if [[ ! -x "$GH" ]]; then
  print -r -- "SKIP: $GH not found (set WATCHDOG_GH)"
  exit 0
fi

# --- 1. a green repo passes, and says which branch -------------------------
out=$(check_ci homepage-app 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" == *green* ]]; then
  ok "a green default branch passes ($out)"
else
  bad "a green default branch passes" "rc=$rc out=$out"
fi

# --- 2. a repo that does not exist FAILS --------------------------------- #
# The important direction: an unreachable repo must never read as healthy.
out=$(check_ci "no-such-repo-$$" 2>&1); rc=$?
if (( rc == 1 )); then
  ok "a missing repo fails rather than passing silently"
else
  bad "a missing repo fails" "rc=$rc out=$out"
fi

# --- 3. a repo with no CI run FAILS ---------------------------------------
# "No workflow" reads as green to anyone glancing at the repo page. It is not.
out=$(check_ci knowledge-scout 2>&1); rc=$?
if (( rc == 1 )) && [[ "$out" == *"no CI run"* ]]; then
  ok "a repo with no CI run on its default branch fails"
else
  bad "a repo with no CI run fails" "rc=$rc out=$out"
fi

# --- 4. the default branch is read, never assumed -------------------------
# Four repos in this estate still default to `master`. A check hardcoding `main`
# would report "no CI run" for all of them — a false alarm that mutes the alert.
branch=$("$GH" api repos/BigCandyBunny/claude-config --jq .default_branch 2>/dev/null)
if [[ "$branch" == "master" ]]; then
  out=$(check_ci claude-config 2>&1)
  if [[ "$out" == *master* ]]; then
    ok "a master-default repo is checked on master, not main"
  else
    bad "a master-default repo is checked on master" "out=$out"
  fi
else
  print -r -- "  skip  master-default case (claude-config now defaults to $branch)"
fi

# --- 5. a DELETED workflow must not report red forever --------------------
# Deleting a workflow does not delete its runs. aios kept reporting
# "Deploy failure" after deploy.yml was removed, which is a permanent false
# alarm about a file that no longer exists.
out=$(check_ci aios 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" != *Deploy* ]]; then
  ok "runs of a deleted workflow are ignored ($out)"
else
  bad "runs of a deleted workflow are ignored" "rc=$rc out=$out"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
