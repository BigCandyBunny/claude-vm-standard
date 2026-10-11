#!/usr/bin/env bash
# Negative tests for preflight.sh.
#
# A preflight that cannot fail is decoration — worse than nothing, because it
# reads like evidence. Each case below breaks exactly one precondition and
# asserts preflight.sh catches it, exits non-zero, and says why.
#
# These run preflight.sh itself, steered through its environment overrides
# (PREFLIGHT_GOLDEN_SRC / PREFLIGHT_AUTHOR_HOST / PREFLIGHT_MIN_HOSTS), not a
# copy of its logic — so the tests cannot drift from the script they test.
#
# Case 3 is the one that found a real bug on 2026-08-11: `golden checkout clean`
# was written as `test -z "$(git status --porcelain)"`, which PASSES on a
# missing repo because git fails, stdout is empty, and empty reads as clean.
# True by construction — house/verification.md §2. Keep this case.
#
# Only the offline groups run here (deploy, proxmox). The `fleet` and `github`
# groups need the live estate and real credentials; asserting them would make
# this suite fail on a laptop with no tunnel, which is how a test suite gets
# muted. Their failure paths are the same `check()` helper these cases exercise.
#
# The passing cases are driven against FIXTURES — a temp golden checkout with
# its own bare origin, and a temp ~/.claude reached through PREFLIGHT_AUTHOR_HOME.
# That is what lets this suite live in `make check` and run on a CI runner with
# no fleet, no credentials and no ssh. Until 2026-08-16 it was wired into no
# target at all and ran nowhere; the day it was wired in, two of its eight cases
# were already broken — one by a rename it had never noticed, and one that
# asserted "a healthy estate passes" against the LIVE estate, which had a real
# finding in it at the time. A test that depends on the estate being healthy
# goes red for reasons that are not its subject.
#
# Usage: ansible/tests/preflight-negative-tests.sh
set -uo pipefail

# bb has a real .env at the repo root and exports its keys from ~/.zshenv. A
# fixture run must see neither, or it passes or fails on the control node's
# values instead of its own.
export CLAUDE_VM_ENV_FILE=/dev/null
unset GOLDEN_AUTHOR_HOSTS FLEET_MIN_HOSTS GOLDEN_SRC

cd "$(dirname "$0")/.." || exit 1
PREFLIGHT="./scripts/preflight.sh"
PASS=0
FAIL=0

if [ ! -x "$PREFLIGHT" ]; then
  printf 'FAIL  preflight.sh is not executable at %s\n' "$PREFLIGHT"
  exit 1
fi

# run_case <name> <expected substring> <expected rc> <groups> -- <env...>
#
# Asserts BOTH the exit status and the reason. Exit status alone would pass a
# script that failed for an unrelated cause, which is how a negative test starts
# lying about what it proves.
#
# `groups` is not optional, and that is deliberate: the first cut of this suite
# omitted it, so all eight cases ran every group and SSHed the whole fleet eight
# times over. A suite that slow, and that dependent on the estate being up, is
# one somebody stops running.
run_case() {
  local name="$1" expect="$2" want_rc="$3" groups="$4"; shift 4
  [ "${1:-}" = "--" ] && shift
  local out rc
  # shellcheck disable=SC2086  # $groups is a deliberate word-split list
  out=$(env "$@" "$PREFLIGHT" $groups 2>&1)
  rc=$?

  if [ "$rc" -ne "$want_rc" ]; then
    printf 'FAIL  %s\n      expected rc=%s, got rc=%s\n' "$name" "$want_rc" "$rc"
    FAIL=$((FAIL + 1))
    return
  fi
  if ! printf '%s' "$out" | grep -qF "$expect"; then
    printf 'FAIL  %s\n      rc was right but the reason was missing: %s\n' "$name" "$expect"
    FAIL=$((FAIL + 1))
    return
  fi
  printf 'ok    %s\n' "$name"
  PASS=$((PASS + 1))
}

# 1 — a missing golden checkout is caught, and exits non-zero.
run_case "missing golden checkout fails" \
  "FAIL   golden checkout present" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 2 — and it is reported as a FAILED count, not a quiet row.
run_case "missing checkout reports a failure count" \
  "FAILED:" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 3 — THE REGRESSION. `clean` must not pass on a repo that is not there.
run_case "clean check does not pass a missing repo" \
  "FAIL   golden checkout clean" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 4 — nor may `current`, for the same reason.
run_case "current check does not pass a missing repo" \
  "FAIL   golden checkout current" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 6 — the inventory floor fires on count, not on the command succeeding. This is
#     the empty-inventory hazard: `no hosts matched` exits 0 and patches nothing.
run_case "inventory floor fires on host count" \
  "below floor of 99" 1 proxmox \
  -- PREFLIGHT_MIN_HOSTS=99

# 7 — a fix hint is printed for the failure, so the FAIL is actionable in Leif's
#     own terminal rather than an invitation to try an interactive login.
run_case "a failure prints a fix command" \
  "Fix in your own terminal" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# --- fixtures for the passing cases ----------------------------------------
#
# A golden checkout that is present, clean and current, and an author checkout
# to match — both real git repos with a real bare origin, because a fake origin
# would only prove the fake. `git fetch` against a local path needs no network.
FIXTURES=$(mktemp -d)
trap 'rm -rf "$FIXTURES"' EXIT

make_repo() {  # make_repo <name>
  git init -q --bare "$FIXTURES/$1.git"
  git init -q "$FIXTURES/$1"
  git -C "$FIXTURES/$1" config user.email t@t
  git -C "$FIXTURES/$1" config user.name t
  printf 'the standard\n' >"$FIXTURES/$1/CLAUDE.md"
  printf '{}\n'           >"$FIXTURES/$1/settings.json"
  git -C "$FIXTURES/$1" add -A
  git -C "$FIXTURES/$1" commit -qm base
  git -C "$FIXTURES/$1" remote add origin "$FIXTURES/$1.git"
  git -C "$FIXTURES/$1" push -q -u origin HEAD:master
}
make_repo golden
make_repo author

# 8 — and a healthy set of preconditions still passes, so the cases above prove
#     the checks fire rather than that the script is simply broken.
run_case "a healthy deploy group passes" \
  "ALL PASS" 0 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"

# 9 — the case that only started existing when the singleton became a list:
#     work sitting on a machine origin has never seen. Untracked, because that is
#     the half a commit count cannot see — and the half that was true on bb,
#     which held 2098 lines of skills in no commit at all.
mkdir -p "$FIXTURES/author/skills/graphify"
printf 'a whole skill\n' >"$FIXTURES/author/skills/graphify/SKILL.md"
run_case "untracked work on an author machine fails" \
  "FAIL   no unpushed standard here" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"
rm -rf "$FIXTURES/author/skills"

# 10 — and settings.json is exempt, on every machine. It holds per-machine
#      choices the deploy deliberately never ships, so it is dirty forever by
#      design, and counting it would make preflight permanently red — which is
#      how a guard gets muted. The exemption is one path, not a mood: case 9
#      proves real work beside it still fails.
printf '{"effortLevel":"high"}\n' >"$FIXTURES/author/settings.json"
run_case "a locally modified settings.json still passes" \
  "ALL PASS" 0 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"

# 11 — an unreachable authoring host is a WARN, not a FAIL (2026-09-25). A
#      closed laptop (bb-laptop, .16) held every deploy red for days while it
#      could hold nothing: the deploy playbook already warns and continues on an
#      unreachable author host, and the daily watchdog still fails on it, so the
#      machine stays covered. What preflight must not do is let a reachable
#      host with unpushed work through -- cases 9 and 12 hold that.
run_case "unreachable authoring host warns and does not block" \
  "WARN   authoring host reachable (no-such-host.invalid)" 0 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=no-such-host.invalid,localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"

# 12 — the warning must not swallow a real finding on another author host.
mkdir -p "$FIXTURES/author/skills/graphify"
printf 'a whole skill\n' >"$FIXTURES/author/skills/graphify/SKILL.md"
run_case "a warned host does not hide unpushed work elsewhere" \
  "FAIL   no unpushed standard here" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=no-such-host.invalid,localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"
rm -rf "$FIXTURES/author/skills"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
