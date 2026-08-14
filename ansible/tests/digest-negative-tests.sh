#!/usr/bin/env bash
# Negative tests for scripts/hermes-insights-digest.sh.
#
# Split out of insights-negative-tests.sh on 2026-08-14 so these can run in CI.
# That suite tests two artifacts, and only one of them is portable: its runner
# half patches scripts/insights-report.sh with BSD `sed -i ''` (GNU sed reads the
# expression as a filename) and the script under test hardcodes the control
# node's claude path, so it is macOS-only and stays in `make check-fleet`. These
# four cases need nothing but bash and a temp directory, so they belong in the
# gate — a test that can run on every push and does not is just a slower test.
#
# `hermes cron --no-agent` treats empty stdout as "say nothing". Every case here
# asserts the digest SPEAKS, because on the phone silence is indistinguishable
# from a quiet fortnight. It exits 0 throughout — a non-zero exit would be
# Hermes's error, not a message to Leif.
#
# Usage: ansible/tests/digest-negative-tests.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
DIGEST="scripts/hermes-insights-digest.sh"
WORK="$(mktemp -d)"
PASS=0
FAIL=0

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

[ -f "$DIGEST" ] || { echo "FAIL  $DIGEST not found"; exit 1; }

# digest_case <name> <expected substring> <summary-file-state>
digest_case() {
  local name="$1" expect="$2" state="$3" home out
  home="$WORK/hermes-$name"
  mkdir -p "$home/.hermes"

  case "$state" in
    missing) ;;
    empty)   : >"$home/.hermes/insights-latest.md" ;;
    fresh)   printf '*Claude Code insights*\nreal content\n' >"$home/.hermes/insights-latest.md" ;;
    stale)   printf 'old content\n' >"$home/.hermes/insights-latest.md"
             touch -t 202601010900 "$home/.hermes/insights-latest.md" ;;
  esac

  out=$(HOME="$home" bash "$DIGEST" 2>&1)

  if [ -z "$out" ]; then
    printf 'FAIL  %s\n      digest said NOTHING — Hermes would deliver silence\n' "$name"
    FAIL=$((FAIL + 1))
    return
  fi
  if ! grep -qF "$expect" <<<"$out"; then
    printf 'FAIL  %s\n      spoke, but not the stated message\n' "$name"
    printf '      expected to see: %s\n      got: %s\n' "$expect" "$(head -1 <<<"$out")"
    FAIL=$((FAIL + 1))
    return
  fi
  printf 'PASS  %s\n' "$name"
  PASS=$((PASS + 1))
}

echo "Negative tests for scripts/hermes-insights-digest.sh"
echo
digest_case "digest reports a missing summary"  "NO REPORT ARRIVED"        missing
digest_case "digest reports a stale summary"    "REPORT IS STALE"          stale
digest_case "digest reports an empty summary"   "SUMMARY FILE IS EMPTY"    empty
digest_case "digest delivers a fresh summary"   "real content"             fresh

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
