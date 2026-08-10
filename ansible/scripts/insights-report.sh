#!/bin/zsh
# Generate a Claude Code insights report unattended, for launchd
# (no.justresults.claude-insights). Run every 1st and 15th.
#
# The governing principle: a failure must be loud. `claude -p` can exit 0
# having produced nothing, so success is asserted on a NEW report file
# appearing -- not on the exit code alone.
#
# Author: Leif Naess

set -u

CLAUDE_BIN="/Users/leifnaess/.local/bin/claude"
REPORT_DIR="/Users/leifnaess/.claude/usage-data"
export PATH="/Users/leifnaess/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

log() { print -r -- "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# Set INSIGHTS_NO_NOTIFY=1 to silence the Notification Centre banners, so the
# negative tests do not spray four failure alerts across the desktop.
notify() {
  [[ -n "${INSIGHTS_NO_NOTIFY:-}" ]] && return 0
  /usr/bin/osascript -e "display notification \"$1\" with title \"$2\"${3:+ subtitle \"$3\"}" 2>/dev/null
}

fail() {
  log "FAILED: $*"
  notify "$1" "Claude insights FAILED"
  exit 1
}

[[ -x "$CLAUDE_BIN" ]] || fail "claude binary not executable at $CLAUDE_BIN"
[[ -d "$REPORT_DIR" ]] || fail "report directory missing: $REPORT_DIR"

# Marker for "newer than": anything written after this run started.
before=$(mktemp) || fail "could not create marker file"
trap 'rm -f "$before"' EXIT

log "generating insights report"
cd "$HOME" || fail "could not cd to $HOME"
"$CLAUDE_BIN" -p "/insights"
rc=$?
log "claude exited rc=$rc"

# The real check: did a timestamped report appear after we started?
new_report=$(find "$REPORT_DIR" -maxdepth 1 -name 'report-*.html' -newer "$before" 2>/dev/null | sort | tail -1)

if [[ -z "$new_report" ]]; then
  fail "claude exited rc=$rc but wrote no new report to $REPORT_DIR"
fi

if [[ ! -s "$new_report" ]]; then
  fail "report written but empty: $new_report"
fi

log "OK: $new_report ($(wc -c < "$new_report" | tr -d ' ') bytes)"
notify "$(basename "$new_report")" "Claude insights ready" "open ~/.claude/usage-data/report.html"
exit 0
