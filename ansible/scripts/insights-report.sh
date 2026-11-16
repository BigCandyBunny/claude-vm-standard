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
# /insights reads only THIS machine's transcripts, so the fleet's are pulled in
# first. Project dirs are named after each host's paths (-home-leif-..., -mnt-...)
# and sessions by UUID, so nothing collides with bb's own; *.jsonl is in
# ~/.claude/.gitignore, so none of it reaches claude-config. Tested by hand on
# 2026-11-15 with vm-222: all 33 of its sessions entered the report.
PROJECTS_DIR="/Users/leifnaess/.claude/projects"
# Homebrew's GNU rsync, as the deploy pins (ansible_rsync_path).
RSYNC="/opt/homebrew/bin/rsync"
SCRIPT_DIR="${0:A:h}"
# The control node's .env (PVE token, FLEET_MIN_HOSTS), at top level so its
# values reach this shell and not just the inventory's subshell. launchd hands
# this job no environment. Absent in the tests' copies of this script.
if [[ -r "$SCRIPT_DIR/load-env.sh" ]]; then
  . "$SCRIPT_DIR/load-env.sh" && load_env
else
  print -r -- "WARN: no load-env.sh beside $0; .env not loaded"
fi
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
pull_err=$(mktemp) || fail "could not create pull error file"
pull_out=$(mktemp) || fail "could not create pull stats file"
inv_err=$(mktemp) || fail "could not create inventory error file"
trap 'rm -f "$before" "$pull_err" "$pull_out" "$inv_err"' EXIT

# --- pull the fleet's transcripts ------------------------------------------
# The claude_vms IPs, from the same tag-derived inventory the deploy uses.
# Tests replace the FLEET_HOSTS line and never call this.
resolve_fleet() {
  (cd "$SCRIPT_DIR/.." && ansible-inventory --list 2>"$inv_err") |
    jq -r '._meta.hostvars as $v | .claude_vms.hosts[]? | $v[.].ansible_host // empty'
}
FLEET_HOSTS=$(resolve_fleet | tr '\n' ' ')
fleet=(${=FLEET_HOSTS})
# An empty fleet pulls nothing and "succeeds": the report would quietly shrink
# back to bb alone. Same floor, same variable, as the deploy and monthly-update.
MIN_HOSTS="${FLEET_MIN_HOSTS:-5}"
(( ${#fleet} >= MIN_HOSTS )) ||
  fail "inventory resolved only ${#fleet} host(s), expected >= $MIN_HOSTS — the report was NOT generated. inventory said: $(tr '\n' ' ' <"$inv_err" | cut -c1-300)"
[[ -x "$RSYNC" ]] || fail "rsync not executable at $RSYNC"

# A host that fails is recorded, not fatal: the report is still worth having.
# The run fails at the END, naming it, so a report covering eight of nine VMs
# never reads like one covering nine.
#
# rsync's exit code says the transfer worked, not that it carried anything: a
# filter regression or a Claude Code layout change copies nothing at rc=0. So
# each host's count is read from --stats -- `reg: N` in "Number of files" is
# what MATCHED (stable on a rerun; "transferred" falls to 0 once pulled), and
# is absent when nothing did. Zero on one host is legitimate (Claude Code's
# cleanup period empties an idle VM); zero across the fleet is not.
pull_failed=()
pulled_total=0
for h in $fleet; do
  if "$RSYNC" -a -m --stats --timeout=60 -e "ssh -o BatchMode=yes -o ConnectTimeout=15" \
       '--include=*/' '--include=/*/*.jsonl' '--exclude=*' \
       "leif@$h:.claude/projects/" "$PROJECTS_DIR/" >"$pull_out" 2>"$pull_err"; then
    n=$(sed -n 's/^Number of files:.*reg: \([0-9,]*\).*/\1/p' "$pull_out" | tr -d ,)
    n=${n:-0}
    pulled_total=$(( pulled_total + n ))
    log "pulled $n transcript(s) from $h"
  else
    log "WARN: pull from $h failed: $(tr '\n' ' ' <"$pull_err")"
    pull_failed+=("$h")
  fi
done
(( pulled_total > 0 )) ||
  fail "pulled 0 transcripts from ${#fleet} host(s) — the filters or Claude Code's transcript layout changed; the report was NOT generated"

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

# No workdir skips the push but NOT the fleet-pull verdict below.
if WORKDIR=$(mktemp -d); then
  if push_summary; then
    :
  else
    notify "Hermes will report it missing at 08:00" "Insights push to Hermes failed"
  fi
  rm -rf "$WORKDIR"
else
  log "WARN: no workdir for the Hermes push"
fi

if (( ${#pull_failed} )); then
  log "FAILED: fleet pull incomplete: ${pull_failed[*]} — the report covers the other $(( ${#fleet} - ${#pull_failed} )) host(s) and bb"
  notify "fleet pull incomplete: ${pull_failed[*]}" "Claude insights FAILED"
  exit 1
fi

exit 0
