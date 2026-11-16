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
# NOT in `make check`, and not by oversight. This suite is macOS-only two ways:
# variant() patches the runner with BSD `sed -i ''`, which GNU sed reads as a
# filename, and scripts/insights-report.sh hardcodes the control node's claude
# path. Both were demonstrated by the first CI run, not assumed. It lives in
# `make check-fleet`; making it portable would mean parameterising CLAUDE_BIN
# and moving off `sed -i ''`, and is worth doing.
#
# Its Hermes half WAS portable and left on 2026-08-14 for
# tests/digest-negative-tests.sh, which runs in the gate.
#
# Usage: ansible/tests/insights-negative-tests.sh
set -uo pipefail

# Four of the five cases fail on purpose; without this every run would spray
# failure banners across the desktop.
export INSIGHTS_NO_NOTIFY=1
# The floor's default (5) is what case 6 measures against, not a caller's export.
unset FLEET_MIN_HOSTS

cd "$(dirname "$0")/.." || exit 1
SRC="scripts/insights-report.sh"
WORK="$(mktemp -d)"
PASS=0
FAIL=0

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

[ -f "$SRC" ] || { echo "FAIL  $SRC not found"; exit 1; }

# The fleet pull, stubbed for every variant: five fake hosts, each a local
# fixture tree, and the REAL rsync run against it -- so the filters themselves
# are exercised, not just their spelling. The stub records its arguments, drops
# the ssh `-e`, and rewrites leif@<host>:.claude/projects/ to the fixture. No
# case touches the network or the real ~/.claude/projects. A case that wants a
# failing host, or an empty fleet, overrides RSYNC.
REAL_RSYNC=/opt/homebrew/bin/rsync
[ -x "$REAL_RSYNC" ] || { echo "FAIL  $REAL_RSYNC not found"; exit 1; }
FIXTURE="$WORK/fleet"
EMPTY_FIXTURE="$WORK/fleet-empty"
for n in 1 2 3 4 5; do
  p="$FIXTURE/10.0.0.$n/-home-leif-proj$n"
  mkdir -p "$p/sess-$n/subagents" "$p/memory" "$EMPTY_FIXTURE/10.0.0.$n/-home-leif-proj$n/memory"
  printf '{}\n' >"$p/sess-$n.jsonl"
  printf '{}\n' >"$p/sess-$n/subagents/agent-$n.jsonl"
  printf 'note\n' >"$p/memory/m.md"
  printf 'note\n' >"$EMPTY_FIXTURE/10.0.0.$n/-home-leif-proj$n/memory/m.md"
  printf '{}\n' >"$FIXTURE/10.0.0.$n/stray.jsonl"
done

# make_stub <path> <fixture root>
make_stub() {
  cat >"$1" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >>"$WORK/rsync-ok.args"
out=(); skip=
for a in "\$@"; do
  if [ -n "\$skip" ]; then skip=; continue; fi
  case "\$a" in
    -e) skip=1; continue ;;
    leif@*:.claude/projects/) h=\${a#leif@}; a="$2/\${h%%:*}/" ;;
  esac
  out+=("\$a")
done
exec $REAL_RSYNC "\${out[@]}"
EOF
  chmod +x "$1"
}
STUB_OK="$WORK/rsync-ok"
make_stub "$STUB_OK" "$FIXTURE"
STUB_EMPTY="$WORK/rsync-empty"
make_stub "$STUB_EMPTY" "$EMPTY_FIXTURE"
STUB_ONE_DOWN="$WORK/rsync-one-down"
printf '#!/bin/sh\ncase "$*" in *@10.0.0.3:*) echo "ssh: connect to host 10.0.0.3: timed out" >&2; exit 255;; esac\nexec "%s" "$@"\n' "$STUB_OK" >"$STUB_ONE_DOWN"
chmod +x "$STUB_ONE_DOWN"
FIVE_HOSTS="10.0.0.1 10.0.0.2 10.0.0.3 10.0.0.4 10.0.0.5"

# variant <name> <sed-expr...> ; emits a patched runner pointed at a temp report dir
variant() {
  local name="$1"; shift
  local dir="$WORK/$name"
  mkdir -p "$dir/reports" "$dir/projects"
  local out="$dir/runner.sh"
  cp "$SRC" "$out"
  # Every variant gets an isolated report dir so the real one is never touched,
  # and the stubbed fleet pull above.
  sed -i '' "s|^REPORT_DIR=.*|REPORT_DIR=\"$dir/reports\"|" "$out"
  sed -i '' "s|^PROJECTS_DIR=.*|PROJECTS_DIR=\"$dir/projects\"|" "$out"
  sed -i '' "s|^FLEET_HOSTS=.*|FLEET_HOSTS=\"$FIVE_HOSTS\"|" "$out"
  sed -i '' "s|^RSYNC=.*|RSYNC=\"$STUB_OK\"|" "$out"
  # sed exits 0 having matched nothing. A missed substitution here would pull
  # the real fleet into the real ~/.claude/projects -- refuse to run instead.
  local want
  for want in "REPORT_DIR=\"$dir/reports\"" "PROJECTS_DIR=\"$dir/projects\"" \
              "FLEET_HOSTS=\"$FIVE_HOSTS\"" "RSYNC=\"$STUB_OK\""; do
    grep -qxF "$want" "$out" || { echo "ABORT  variant $name: '$want' not substituted" >&2; exit 2; }
  done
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

# 6. The inventory resolves too few hosts — no PVE token under launchd, a broken
#    inventory script. An empty fleet pulls nothing and succeeds; the report
#    would quietly go back to covering bb alone. Refuse before claude runs.
r=$(variant thin-fleet 's|^FLEET_HOSTS=.*|FLEET_HOSTS="10.0.0.1 10.0.0.2"|' \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
run_case "an inventory below the floor is caught" "inventory resolved only 2 host(s)" "$r"
if ls "$(dirname "$r")/reports"/report-*.html >/dev/null 2>&1; then
  printf 'FAIL  %s\n      a report was generated from a fleet below the floor\n' "the thin fleet stops before claude"
  FAIL=$((FAIL + 1))
else
  printf 'PASS  %s\n' "the thin fleet stops before claude"
  PASS=$((PASS + 1))
fi

# 7. One host unreachable. The report is still worth having, so it is
#    generated, but the run must FAIL and name the host — a report that
#    silently covers eight of nine VMs reads exactly like one that covers nine.
r=$(variant one-down "s|^RSYNC=.*|RSYNC=\"$STUB_ONE_DOWN\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
run_case "an unreachable host fails the run and is named" "fleet pull incomplete: 10.0.0.3" "$r"
if ls "$(dirname "$r")/reports"/report-*.html >/dev/null 2>&1; then
  printf 'PASS  %s\n' "the report is still generated when one host is down"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      no report was generated\n' "the report is still generated when one host is down"
  FAIL=$((FAIL + 1))
fi

# 8. What the pull asks for: every host, transcripts only, non-interactively.
#    An rsync without the filters would copy subagent trees and memory too; one
#    without BatchMode hangs launchd on a password prompt.
rm -f "$WORK/rsync-ok.args"
r=$(variant pull-args \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
"$r" >/dev/null 2>&1
args="$WORK/rsync-ok.args"
missing=""
for want in "--include=/*/*.jsonl" "--exclude=*" "BatchMode=yes" \
            "leif@10.0.0.1:.claude/projects/" "leif@10.0.0.5:.claude/projects/"; do
  grep -qxF -- "$want" "$args" 2>/dev/null || grep -qF -- "$want" "$args" 2>/dev/null || missing="$missing $want"
done
if [ -z "$missing" ]; then
  printf 'PASS  %s\n' "the pull asks every host for transcripts only, in batch mode"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      missing from the rsync arguments:%s\n' "the pull asks every host for transcripts only, in batch mode" "$missing"
  FAIL=$((FAIL + 1))
fi

# 9. What the pull actually COPIES, through the real rsync: each project's
#    top-level transcripts, and nothing else -- not subagent trees, not memory,
#    not a stray file at the root. Dropping `--include=*/` or putting
#    `--exclude=*` first both copy nothing at rc=0; this case goes red on either.
got="$(dirname "$r")/projects"
bad=""
for n in 1 2 3 4 5; do
  [ -f "$got/-home-leif-proj$n/sess-$n.jsonl" ] || bad="$bad missing:proj$n/sess-$n.jsonl"
done
extra=$(cd "$got" 2>/dev/null && find . -type f ! -path './-home-leif-proj*/sess-*.jsonl' | tr '\n' ' ')
[ -z "$extra" ] || bad="$bad unexpected:$extra"
if [ -z "$bad" ]; then
  printf 'PASS  %s\n' "the pull copies top-level transcripts and nothing else"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n     %s\n' "the pull copies top-level transcripts and nothing else" "$bad"
  FAIL=$((FAIL + 1))
fi

# 10. Every host answers and none sends a transcript -- a filter regression,
#     or a Claude Code layout change. rsync exits 0 for all of them; without a
#     count the report silently shrinks back to bb alone. Refuse before claude.
r=$(variant empty-fleet "s|^RSYNC=.*|RSYNC=\"$STUB_EMPTY\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
run_case "a fleet that sends no transcripts is caught" "pulled 0 transcripts from 5 host(s)" "$r"

# 11. The per-host count is logged, so a host that went quiet is visible.
r=$(variant counts \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
out=$("$r" 2>&1)
if grep -qF "pulled 1 transcript(s) from 10.0.0.4" <<<"$out"; then
  printf 'PASS  %s\n' "each host's transcript count is logged"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      got: %s\n' "each host's transcript count is logged" "$(grep -m3 -E 'pulled|FAILED' <<<"$out" | tr '\n' ' ')"
  FAIL=$((FAIL + 1))
fi

# 12. The same count on a rerun, when every transcript is already on bb. A count
#     of what was TRANSFERRED falls to 0 here and would fail every run in which
#     no VM had a new session; the count must be of what MATCHED.
out=$("$r" 2>&1)
if grep -qF "pulled 1 transcript(s) from 10.0.0.4" <<<"$out"; then
  printf 'PASS  %s\n' "the count is the same on an up-to-date rerun"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      got: %s\n' "the count is the same on an up-to-date rerun" "$(grep -m3 -E 'pulled|FAILED' <<<"$out" | tr '\n' ' ')"
  FAIL=$((FAIL + 1))
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
