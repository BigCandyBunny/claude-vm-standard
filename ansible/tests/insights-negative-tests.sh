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
# Cases 18, 19, 21 and 22 measure what the runner exports, not what the caller had.
unset CLAUDE_CODE_OAUTH_TOKEN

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
STUB_ALL_DOWN="$WORK/rsync-all-down"
printf '#!/bin/sh\necho "ssh: connect to host: timed out" >&2\nexit 255\n' >"$STUB_ALL_DOWN"
chmod +x "$STUB_ALL_DOWN"
# Host 10.0.0.2 copies normally, then reports exit 24: a source file vanished
# mid-transfer (Claude Code's cleanup deleting an old transcript).
STUB_VANISHED="$WORK/rsync-vanished"
printf '#!/bin/sh\n"%s" "$@" || exit $?\ncase "$*" in *@10.0.0.2:*) echo "file has vanished: sess-old.jsonl" >&2; exit 24;; esac\n' "$STUB_OK" >"$STUB_VANISHED"
chmod +x "$STUB_VANISHED"
# The Hermes push, for the cases that need it: a summarizer that prints a fixed
# summary, and an scp that copies the staged file into $WORK instead of to
# vm-225. variant_push() refuses to emit a runner whose scp was not replaced.
FAKE_SUMMARIZER="$WORK/fake-summarizer.py"
printf 'print("## At a glance\\nfixture summary")\n' >"$FAKE_SUMMARIZER"
STUB_SCP="$WORK/scp-stub"
printf '#!/bin/sh\nprintf "%%s\\n" "${CLAUDE_CODE_OAUTH_TOKEN-unset}" >>"%s/scp-env"\nfor a; do last2=$last1; last1=$a; done\ncp "$last2" "%s/hermes-pushed.md"\n' "$WORK" "$WORK" >"$STUB_SCP"
chmod +x "$STUB_SCP"
# Records whether the OAuth token reached rsync's environment, then pulls.
STUB_ENVSPY="$WORK/rsync-envspy"
printf '#!/bin/sh\nprintf "%%s\\n" "${CLAUDE_CODE_OAUTH_TOKEN-unset}" >>"%s/rsync-env"\nexec "%s" "$@"\n' "$WORK" "$STUB_OK" >"$STUB_ENVSPY"
chmod +x "$STUB_ENVSPY"
# Host 10.0.0.2 copies, then exits 23: a partial transfer (permissions, I/O).
# Unlike 24 that is a real failure, and must stay one.
STUB_PARTIAL="$WORK/rsync-partial"
printf '#!/bin/sh\n"%s" "$@" || exit $?\ncase "$*" in *@10.0.0.2:*) echo "rsync error: some files could not be transferred (code 23)" >&2; exit 23;; esac\n' "$STUB_OK" >"$STUB_PARTIAL"
chmod +x "$STUB_PARTIAL"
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
  # The real token file, once it exists, must not leak into the stubs.
  sed -i '' "s|^CLAUDE_TOKEN_FILE=.*|CLAUDE_TOKEN_FILE=\"$WORK/no-default-token\"|" "$out"
  # sed exits 0 having matched nothing. A missed substitution here would pull
  # the real fleet into the real ~/.claude/projects -- refuse to run instead.
  local want
  for want in "REPORT_DIR=\"$dir/reports\"" "PROJECTS_DIR=\"$dir/projects\"" \
              "FLEET_HOSTS=\"$FIVE_HOSTS\"" "RSYNC=\"$STUB_OK\"" \
              "CLAUDE_TOKEN_FILE=\"$WORK/no-default-token\""; do
    grep -qxF "$want" "$out" || { echo "ABORT  variant $name: '$want' not substituted" >&2; exit 2; }
  done
  local expr
  for expr in "$@"; do sed -i '' "$expr" "$out"; done
  chmod +x "$out"
  printf '%s' "$out"
}

# variant_push <name> <sed-expr...> ; a variant whose Hermes push lands in
# $WORK/hermes-pushed.md. Aborts unless both the summarizer and scp seams took.
variant_push() {
  local out
  out=$(variant "$@") || exit 2
  sed -i '' "s|^SUMMARIZER=.*|SUMMARIZER=\"$FAKE_SUMMARIZER\"|" "$out"
  sed -i '' "s|^  if ! scp -o BatchMode|  if ! $STUB_SCP -o BatchMode|" "$out"
  grep -qxF "SUMMARIZER=\"$FAKE_SUMMARIZER\"" "$out" &&
    grep -qF "if ! $STUB_SCP -o BatchMode" "$out" &&
    ! grep -qE '^ *if ! scp ' "$out" ||
    { echo "ABORT  variant_push $1: Hermes seams not substituted" >&2; exit 2; }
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
if grep -qF "1 transcript(s) present on 10.0.0.4" <<<"$out"; then
  printf 'PASS  %s\n' "each host's transcript count is logged"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      got: %s\n' "each host's transcript count is logged" "$(grep -m3 -E 'present on|FAILED' <<<"$out" | tr '\n' ' ')"
  FAIL=$((FAIL + 1))
fi

# 12. The same count on a rerun, when every transcript is already on bb. A count
#     of what was TRANSFERRED falls to 0 here and would fail every run in which
#     no VM had a new session; the count must be of what MATCHED.
out=$("$r" 2>&1)
if grep -qF "1 transcript(s) present on 10.0.0.4" <<<"$out"; then
  printf 'PASS  %s\n' "the count is the same on an up-to-date rerun"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      got: %s\n' "the count is the same on an up-to-date rerun" "$(grep -m3 -E 'present on|FAILED' <<<"$out" | tr '\n' ' ')"
  FAIL=$((FAIL + 1))
fi

# 13. -m prunes the directories the filters emptied. Without it bb collects an
#     empty subagents/ and memory/ tree for every session on every VM.
got="$(dirname "$r")/projects"
empties=$(cd "$got" 2>/dev/null && find . -mindepth 1 -type d -empty | tr '\n' ' ')
if [ -z "$empties" ]; then
  printf 'PASS  %s\n' "the pull leaves no empty directories behind"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      empty dirs: %s\n' "the pull leaves no empty directories behind" "$empties"
  FAIL=$((FAIL + 1))
fi

# 14. Every host unreachable. The total is 0, but the cause is the network, not
#     the filters -- the failure must say so, not blame the transcript layout.
r=$(variant all-down "s|^RSYNC=.*|RSYNC=\"$STUB_ALL_DOWN\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
run_case "a fleet with every host down says so" "pull failed on all 5 host(s)" "$r"
out=$("$r" 2>&1)
if grep -qF "transcript layout changed" <<<"$out"; then
  printf 'FAIL  %s\n      blamed the layout: %s\n' "an all-down fleet does not blame the layout" "$(grep -m1 FAILED <<<"$out")"
  FAIL=$((FAIL + 1))
else
  printf 'PASS  %s\n' "an all-down fleet does not blame the layout"
  PASS=$((PASS + 1))
fi

# 15. rsync exit 24: a transcript vanished mid-pull (Claude Code's cleanup).
#     Everything else arrived; that host is not a failure.
r=$(variant vanished "s|^RSYNC=.*|RSYNC=\"$STUB_VANISHED\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
out=$("$r" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qF "1 transcript(s) present on 10.0.0.2" <<<"$out"; then
  printf 'PASS  %s\n' "a file vanishing mid-pull is not a failed host"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      rc=%s: %s\n' "a file vanishing mid-pull is not a failed host" "$rc" "$(grep -m2 -E 'WARN|FAILED' <<<"$out" | tr '\n' ' ')"
  FAIL=$((FAIL + 1))
fi

# 16. One host down: the summary Hermes delivers at 08:00 must say the fleet
#     pull was incomplete, or the digest reads like full-fleet coverage.
rm -f "$WORK/hermes-pushed.md"
r=$(variant_push partial-push "s|^RSYNC=.*|RSYNC=\"$STUB_ONE_DOWN\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
HERMES_HOST=192.0.2.1 "$r" >/dev/null 2>&1; rc=$?
# Four of five hosts answered: the line must say 4, and the run must still fail.
if [ $rc -eq 1 ] &&
   grep -qF "fleet pull incomplete: 10.0.0.3" "$WORK/hermes-pushed.md" 2>/dev/null &&
   grep -qF "covers the other 4 host(s) and bb" "$WORK/hermes-pushed.md"; then
  printf 'PASS  %s\n' "a partial pull is marked in the Hermes summary"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      rc=%s, pushed: %s\n' "a partial pull is marked in the Hermes summary" "$rc" "$(tr '\n' ' ' <"$WORK/hermes-pushed.md" 2>/dev/null || echo '<nothing pushed>')"
  FAIL=$((FAIL + 1))
fi

# 17. One host down AND claude writes no report: the final FAILED line must
#     still name the host, not only the later failure.
r=$(variant down-then-noop "s|^RSYNC=.*|RSYNC=\"$STUB_ONE_DOWN\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|/usr/bin/true|')
out=$("$r" 2>&1)
if grep 'FAILED:' <<<"$out" | grep -F 'wrote no new report' | grep -qF 'fleet pull incomplete: 10.0.0.3'; then
  printf 'PASS  %s\n' "a later failure restates the incomplete pull"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      got: %s\n' "a later failure restates the incomplete pull" "$(grep -m1 'FAILED:' <<<"$out")"
  FAIL=$((FAIL + 1))
fi

# 18. The interactive sign-in expires and launchd cannot renew it. A token
#     file from `claude setup-token` must reach claude as CLAUDE_CODE_OAUTH_TOKEN.
printf 'tok-fixture\n' >"$WORK/oauth-token"
r=$(variant token "s|^CLAUDE_TOKEN_FILE=.*|CLAUDE_TOKEN_FILE=\"$WORK/oauth-token\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf %s "${CLAUDE_CODE_OAUTH_TOKEN:-unset}" >"$REPORT_DIR/report-ok.html"|')
"$r" >/dev/null 2>&1
seen=$(cat "$(dirname "$r")"/reports/report-ok.html 2>/dev/null)
if [ "$seen" = "tok-fixture" ]; then
  printf 'PASS  %s\n' "the token file reaches claude"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      claude saw CLAUDE_CODE_OAUTH_TOKEN=%s\n' "the token file reaches claude" "${seen:-<no report>}"
  grep -qxF "CLAUDE_TOKEN_FILE=\"$WORK/oauth-token\"" "$r" || printf '      (and the CLAUDE_TOKEN_FILE seam is absent)\n'
  FAIL=$((FAIL + 1))
fi

# 19. No token file: the run still works on the interactive sign-in, but says
#     it is living on borrowed time.
r=$(variant no-token "s|^CLAUDE_TOKEN_FILE=.*|CLAUDE_TOKEN_FILE=\"$WORK/no-such-token\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
out=$("$r" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qF "WARN: no unattended token" <<<"$out"; then
  printf 'PASS  %s\n' "a missing token file is warned about, not fatal"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      rc=%s, warned: %s\n' "a missing token file is warned about, not fatal" "$rc" "$(grep -c 'no unattended token' <<<"$out")"
  FAIL=$((FAIL + 1))
fi

# 20. rsync rc 23 (partial transfer) is a failed host. Only 24 is exempt; a
#     widened exemption would quietly accept permission and I/O errors.
r=$(variant partial-23 "s|^RSYNC=.*|RSYNC=\"$STUB_PARTIAL\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf x >"$REPORT_DIR/report-ok.html"|')
run_case "rsync rc 23 still fails the host" "fleet pull incomplete: 10.0.0.2" "$r"

# 21. An empty token file (pbpaste with an empty clipboard) is no token: warn,
#     and do not hand claude an empty CLAUDE_CODE_OAUTH_TOKEN.
: >"$WORK/empty-token-file"
r=$(variant empty-token "s|^CLAUDE_TOKEN_FILE=.*|CLAUDE_TOKEN_FILE=\"$WORK/empty-token-file\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf %s "${CLAUDE_CODE_OAUTH_TOKEN-unset}" >"$REPORT_DIR/report-ok.html"|')
out=$("$r" 2>&1)
seen=$(cat "$(dirname "$r")"/reports/report-ok.html 2>/dev/null)
if [ "$seen" = "unset" ] && grep -qF "WARN: no unattended token" <<<"$out"; then
  printf 'PASS  %s\n' "an empty token file is warned about and not exported"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      claude saw CLAUDE_CODE_OAUTH_TOKEN=%s, warned: %s\n' "an empty token file is warned about and not exported" "${seen:-<empty>}" "$(grep -c 'no unattended token' <<<"$out")"
  FAIL=$((FAIL + 1))
fi

# 22. The token reaches claude and nothing else: not rsync/ssh to nine hosts,
#     not the scp to Hermes.
rm -f "$WORK/rsync-env" "$WORK/scp-env"
r=$(variant_push token-scope "s|^RSYNC=.*|RSYNC=\"$STUB_ENVSPY\"|" \
      "s|^CLAUDE_TOKEN_FILE=.*|CLAUDE_TOKEN_FILE=\"$WORK/oauth-token\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf %s "${CLAUDE_CODE_OAUTH_TOKEN-unset}" >"$REPORT_DIR/report-ok.html"|')
HERMES_HOST=192.0.2.1 "$r" >/dev/null 2>&1
seen=$(cat "$(dirname "$r")"/reports/report-ok.html 2>/dev/null)
leaks=$(cat "$WORK/rsync-env" "$WORK/scp-env" 2>/dev/null | grep -vxc unset)
calls=$(cat "$WORK/rsync-env" "$WORK/scp-env" 2>/dev/null | wc -l | tr -d ' ')
if [ "$seen" = "tok-fixture" ] && [ "$leaks" -eq 0 ] && [ "$calls" -eq 6 ]; then
  printf 'PASS  %s\n' "the token reaches claude and no other process"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      claude saw %s; %s of %s rsync/scp calls (want 6) had the token\n' "the token reaches claude and no other process" "${seen:-<no report>}" "$leaks" "$calls"
  FAIL=$((FAIL + 1))
fi

# 23. An ANTHROPIC_API_KEY inherited from launchd outranks the Max token, so
#     claude -p billed the API. claude must not see the key.
r=$(variant no-api-key "s|^CLAUDE_TOKEN_FILE=.*|CLAUDE_TOKEN_FILE=\"$WORK/oauth-token\"|" \
      's|^"\$CLAUDE_BIN" -p "/insights"|printf %s "${ANTHROPIC_API_KEY-unset}" >"$REPORT_DIR/report-ok.html"|')
ANTHROPIC_API_KEY=key-fixture "$r" >/dev/null 2>&1
seen=$(cat "$(dirname "$r")"/reports/report-ok.html 2>/dev/null)
if [ "$seen" = "unset" ]; then
  printf 'PASS  %s\n' "claude runs on the Max token, not an inherited API key"
  PASS=$((PASS + 1))
else
  printf 'FAIL  %s\n      claude saw ANTHROPIC_API_KEY=%s\n' "claude runs on the Max token, not an inherited API key" "${seen:-<no report>}"
  FAIL=$((FAIL + 1))
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
