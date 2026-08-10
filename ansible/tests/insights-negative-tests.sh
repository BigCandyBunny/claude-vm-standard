#!/usr/bin/env bash
# Negative tests for scripts/insights-report.sh.
#
# The launchd job's whole reason for existing is that `claude -p` can exit 0
# having produced nothing — an unrecognised command, unreadable session data,
# a truncated write. Trusting the exit code would make an unattended job that
# reports success forever while the last real report ages out.
#
# Each case below breaks exactly one thing in a copy of the script, points it
# at a throwaway report directory, and asserts the runner FAILS. No case
# invokes claude, so the suite is fast and offline.
#
# Usage: ansible/tests/insights-negative-tests.sh
set -uo pipefail

# Four of the five cases fail on purpose; without this every run would spray
# failure banners across the desktop.
export INSIGHTS_NO_NOTIFY=1

cd "$(dirname "$0")/.." || exit 1
SRC="scripts/insights-report.sh"
WORK="$(mktemp -d)"
PASS=0
FAIL=0

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

[ -f "$SRC" ] || { echo "FAIL  $SRC not found"; exit 1; }

# variant <name> <sed-expr...> ; emits a patched runner pointed at a temp report dir
variant() {
  local name="$1"; shift
  local dir="$WORK/$name"
  mkdir -p "$dir/reports"
  local out="$dir/runner.sh"
  cp "$SRC" "$out"
  # Every variant gets an isolated report dir so the real one is never touched.
  sed -i '' "s|^REPORT_DIR=.*|REPORT_DIR=\"$dir/reports\"|" "$out"
  local expr
  for expr in "$@"; do sed -i '' "$expr" "$out"; done
  chmod +x "$out"
  printf '%s' "$out"
}

# run_case <name> <expected substring in output>
run_case() {
  local name="$1" expect="$2" runner="$3" out rc
  out=$("$runner" 2>&1)
  rc=$?

  if [ $rc -eq 0 ]; then
    printf 'FAIL  %s\n      runner reported success on a broken run\n' "$name"
    FAIL=$((FAIL + 1))
    return
  fi
  if ! grep -qF "$expect" <<<"$out"; then
    printf 'FAIL  %s\n      failed, but not for the stated reason\n' "$name"
    printf '      expected to see: %s\n' "$expect"
    printf '      got: %s\n' "$(grep -m2 FAILED <<<"$out" | tr -s ' ')"
    FAIL=$((FAIL + 1))
    return
  fi
  printf 'PASS  %s\n' "$name"
  PASS=$((PASS + 1))
}

echo "Negative tests for scripts/insights-report.sh"
echo

# 1. The binary is gone — a PATH change or an uninstalled claude. launchd would
#    otherwise log a shell "command not found" and exit 0 from the script.
r=$(variant missing-binary 's|^CLAUDE_BIN=.*|CLAUDE_BIN="/nonexistent/claude"|')
run_case "missing claude binary is caught" "not executable" "$r"

# 2. The case the whole guard exists for: claude exits 0 and writes no report.
r=$(variant silent-noop 's|^"\$CLAUDE_BIN" -p "/insights"|/usr/bin/true|')
run_case "rc=0 with no new report is caught" "wrote no new report" "$r"

# 3. A report that is created but empty — a truncated or failed write. Present
#    on disk, so a file-existence check alone would call this a success.
r=$(variant empty-report \
      's|^"\$CLAUDE_BIN" -p "/insights"|touch "$REPORT_DIR/report-empty.html"|')
run_case "an empty report file is caught" "report written but empty" "$r"

# 4. The report directory itself is missing — the check must fire before claude
#    runs, not after a wasted minute of analysis.
r=$(variant missing-dir 's|^REPORT_DIR=.*|REPORT_DIR="/nonexistent/usage-data"|')
run_case "missing report directory is caught" "report directory missing" "$r"

# 5. Positive control: the same runner MUST pass when a non-empty report
#    appears. Without this the four cases above could all be passing because
#    the script fails unconditionally.
r=$(variant happy-path \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
if out=$("$r" 2>&1) && grep -q '^\[.*\] OK: ' <<<"$out"; then
  printf 'PASS  %s\n' "a real report passes"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      runner rejected a valid report\n      got: %s\n' \
    "a real report passes" "$(tr -s ' ' <<<"$out" | tail -1)"
  FAIL=$((FAIL + 1))
fi


# --- the Hermes side ---------------------------------------------------------
#
# hermes cron --no-agent treats empty stdout as "say nothing". Every case below
# asserts the digest SPEAKS, because on the phone silence is indistinguishable
# from a quiet fortnight. It exits 0 throughout — a non-zero exit would be
# Hermes's error, not a message to Leif.

DIGEST="scripts/hermes-insights-digest.sh"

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

echo
digest_case "digest reports a missing summary"  "NO REPORT ARRIVED"        missing
digest_case "digest reports a stale summary"    "REPORT IS STALE"          stale
digest_case "digest reports an empty summary"   "SUMMARY FILE IS EMPTY"    empty
digest_case "digest delivers a fresh summary"   "real content"             fresh

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
