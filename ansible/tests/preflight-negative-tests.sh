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
# Usage: ansible/tests/preflight-negative-tests.sh
set -uo pipefail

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

# 5 — an unreachable authoring host is a failure, never a warning. The deploy
#     playbook may warn-and-continue; the preflight's job is to say so first.
run_case "unreachable authoring host fails" \
  "FAIL   authoring host reachable" 1 deploy \
  -- PREFLIGHT_AUTHOR_HOST=no-such-host.invalid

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

# 8 — and the healthy estate still passes, so the cases above are proving the
#     checks fire, not that the script is simply broken.
run_case "a healthy deploy group passes" \
  "ALL PASS" 0 deploy \
  -- PREFLIGHT_GROUPS_UNUSED=1

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
