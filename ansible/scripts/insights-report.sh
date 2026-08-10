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

# --- push the summary to Hermes (vm-225) for the 08:00 briefing -------------
#
# The report is generated here; Hermes runs on another host, so this is a copy
# and not a symlink. A push failure is logged and notified but does NOT fail
# the run -- the report itself succeeded, and the Hermes side reports its own
# absence loudly rather than relying on this exit code.

SUMMARIZER="${0:A:h}/insights_summary.py"
# The IP, not "vm-225": that name only exists inside the Proxmox dynamic
# inventory, which this script never loads. Confirm with
# `ansible-inventory --host vm-225` if Hermes ever moves.
HERMES_HOST="${HERMES_HOST:-192.0.2.25}"
HERMES_DEST="${HERMES_DEST:-.hermes/insights-latest.md}"

push_summary() {
  [[ -f "$SUMMARIZER" ]] || { log "WARN: summarizer missing at $SUMMARIZER"; return 1; }

  local staged="$WORKDIR/insights-latest.md"
  if ! /usr/bin/python3 "$SUMMARIZER" "$new_report" >"$staged" 2>"$WORKDIR/summary.err"; then
    log "WARN: could not summarize the report: $(<"$WORKDIR/summary.err")"
    return 1
  fi
  [[ -s "$staged" ]] || { log "WARN: summarizer produced an empty file"; return 1; }

  if ! scp -o BatchMode=yes -o ConnectTimeout=15 \
        "$staged" "leif@${HERMES_HOST}:${HERMES_DEST}" >/dev/null 2>"$WORKDIR/scp.err"; then
    log "WARN: scp to $HERMES_HOST failed: $(<"$WORKDIR/scp.err")"
    return 1
  fi

  log "pushed summary to ${HERMES_HOST}:${HERMES_DEST} ($(wc -c <"$staged" | tr -d ' ') bytes)"
  return 0
}

WORKDIR=$(mktemp -d) || { log "WARN: no workdir for the Hermes push"; exit 0; }
if push_summary; then
  :
else
  notify "Hermes will report it missing at 08:00" "Insights push to Hermes failed"
fi
rm -rf "$WORKDIR"

exit 0
