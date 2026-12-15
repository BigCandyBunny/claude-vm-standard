#!/bin/zsh
# Estate watchdog — assert the unattended machinery is actually working, and
# say so where Leif will see it.
#
# Runs on bb, because bb is the only host with ssh to the whole fleet. It writes
# a report and pushes it to vm-225, where a Hermes --no-agent cron job delivers
# it to Telegram. Same path as the insights digest, for the same reason: it is
# the one delivery route in this estate that is proven.
#
# Every check here exists because something in this class failed silently:
#
#   launchd agents   three pointed at a path archived on 2026-08-09. One had
#                    restarted 3830 times unheard; one had not come due yet and
#                    would have skipped a month of patching in total silence.
#   hermes home      `hermes gateway restart` rewrites the unit to the CLI's
#                    default HERMES_HOME, which orphans every real job and
#                    disables Telegram. Caused a real outage on 2026-08-10.
#   backups          rsync exits 0 having copied nothing.
#   ollama           every aios summarization path depends on it. It lived on a
#                    laptop that sleeps until 2026-08-11; now VM 431 (.31), which
#                    is always on — so a failure is a fault, not a shut lid.
#
# Reporting rule: failures are always sent. A clean run is silent EXCEPT on the
# weekly heartbeat day, because a watchdog that only ever speaks on failure is
# indistinguishable from a watchdog that has stopped running.
#
# Author: Leif Naess

set -u

# One argument, and anything else is refused: an unrecognised flag that fell
# through would run the full watchdog and push a report nobody asked for.
IF_MISSED=0
case "${1:-}" in
  "")          ;;
  --if-missed) IF_MISSED=1 ;;
  *) print -r -- "unknown argument: $1 (the only one is --if-missed)" >&2; exit 2 ;;
esac

# The control node's .env, before any default below is taken: WATCHDOG_* (the
# tests) > .env > the tracked default. launchd hands this agent no environment,
# so without this line .env reaches a deploy typed by hand and not this.
. "${0:A:h}/load-env.sh"
load_env

# AIOS moved from vm-428 to vm-229 on 2026-12-07; Coolify holds :8000 there, so the
# app publishes 127.0.0.1:8010 (an untracked docker-compose.override.yml on 229).
AIOS_HOST="${WATCHDOG_AIOS_HOST:-leif@${LAN_PREFIX:-}.29}"
AIOS_PORT="${WATCHDOG_AIOS_PORT:-8010}"
VM225="${WATCHDOG_VM225:-leif@${LAN_PREFIX:-}.25}"
VM222="${WATCHDOG_VM222:-leif@${LAN_PREFIX:-}.22}"
# Where aios-backup-pull.sh writes: one .env key read by both, so moving the
# mirror (to an external volume) cannot leave this check watching the old place.
AIOS_MIRROR="${WATCHDOG_AIOS_MIRROR:-${AIOS_MIRROR_DIR:-$HOME/backups/aios-mirror}}"
# The Proxmox node, as root: pvesh and pvesm need it. bb already reaches it so.
PVE_HOST="${WATCHDOG_PVE_HOST:-root@${LAN_PREFIX:-}.11}"
# Disk fill and backup retention are JUDGED in disk_check.py (stdlib, tested in
# tests/test_disk_check.py); this script only fetches the facts. One predicate
# for the 80/90 thresholds, not one per caller.
DISK_CHECK="${WATCHDOG_DISK_CHECK:-${0:A:h}/disk_check.py}"
# One JSON document from pve: its storage, the backups on every active storage
# that holds backups, the guests, and the backup jobs. `set -eo pipefail`, so a
# pvesh that fails leaves the document unparseable and the check FAILS. That
# does not reach the pvesm in the `for` word list: a failing pvesm sends no
# backups at all, and disk_check.py's require_backups_read is what refuses it.
PVE_DISK_PROBE='set -eo pipefail; n=$(hostname)
printf "{\"storage\":"; pvesh get /nodes/$n/storage --output-format json
printf ",\"backups\":{"; sep=
for s in $(pvesm status --content backup | awk "NR>1 && \$3==\"active\" {print \$1}"); do
  printf "%s\"%s\":" "$sep" "$s"
  pvesh get /nodes/$n/storage/$s/content --content backup --output-format json; sep=,
done
printf "},\"guests\":"; pvesh get /cluster/resources --type vm --output-format json
printf ",\"jobs\":"; pvesh get /cluster/backup --output-format json; printf "}"'
REPORT="${WATCHDOG_REPORT:-$HOME/.estate-watchdog-report.md}"

# Absolute path: launchd hands this agent PATH=/usr/bin:/bin:/usr/sbin:/sbin, so
# a bare `gh` is not found. Verified 2026-08-13 that gh's keyring auth DOES work
# from a stripped environment, so no token needs to live in a file for this.
GH="${WATCHDOG_GH:-/opt/homebrew/bin/gh}"
# How old the installed release may be: see check_gh_current. 35 days was the
# longest gap in the 60 releases to 2026-12-10, plus a month between upgrades.
# verify.yml's gh_max_age_days is the same bound for the VMs.
GH_MAX_AGE_DAYS="${WATCHDOG_GH_MAX_AGE_DAYS:-75}"

# Repos expected to hold a green gate. This list is the rollout, and it grows as
# `/ci-standard scaffold` lands each repo — deliberately explicit rather than
# "every repo with a ci.yml", so that a repo losing its workflow is a FAILURE
# here rather than silently dropping out of the check.
typeset -a CI_REPOS
CI_REPOS=(${=WATCHDOG_CI_REPOS:-aios homepage-app agentic-guardrails})

# justresults.no analytics — self-hosted Plausible, reached over its public
# hostname (it runs on the ML350 under Coolify behind a Cloudflare Tunnel, not
# in the Proxmox estate, so there is no LAN path to it).
PLAUSIBLE_URL="${WATCHDOG_PLAUSIBLE_URL:-https://analytics.justresults.no}"
PLAUSIBLE_SITE="${WATCHDOG_PLAUSIBLE_SITE:-justresults.no}"
PLAUSIBLE_BEACON="${WATCHDOG_PLAUSIBLE_BEACON:-/js/script.tagged-events.outbound-links.js}"
# Same convention as the Proxmox token: a mode-600 file, not an env var, because
# launchd hands this agent almost no environment.
PLAUSIBLE_TOKEN_FILE="${WATCHDOG_PLAUSIBLE_TOKEN_FILE:-$HOME/.config/plausible-token}"

# The per-host contract, and the host list it carries: see check_host_contract.
HOST_CONTRACT="${WATCHDOG_HOST_CONTRACT:-${0:A:h}/host_contract.py}"
HOST_CONTRACT_FILE="${WATCHDOG_HOST_CONTRACT_FILE:-${0:A:h}/host_contract.json}"

# Hosts carrying the Claude standard: the contract's hosts, one list instead of
# two. Compare the contract against `ansible-inventory --graph claude_vms` when
# the fleet changes. An unreadable contract leaves this empty, and both the
# contract section and check_claude_versions then fail rather than pass over no
# hosts.
typeset -a CLAUDE_HOSTS CONTRACT_HOSTS
CONTRACT_ERROR=""
# Floor for OpenRouter account credit, in dollars. The budget cap is ACCOUNT
# level, so exhausting it stops aios and Hermes together -- GLM has been the
# PRIMARY for both since 2026-08-14, not a fallback. $2 is roughly days of
# warning at the current burn, which is what the Anthropic key never gave: it
# emptied in a day, nothing announced it, and it surfaced two days later only
# because the news digest's state file had stopped moving.
OR_MIN_CREDIT="${WATCHDOG_OR_MIN_CREDIT:-2}"
# Where scripts/vm-verify.sh records the weekly fleet verify, and how old that
# record may get before its age is itself the finding. 192h = 8 days: one week
# plus a day, so a Monday run that slid to Tuesday because the Mac was shut is
# not an alarm, while a week genuinely skipped is. The path is declared here and
# in vm-verify.sh; tests/vm-verify-tests.sh fails if the two ever disagree,
# because a watchdog reading a file nobody writes reports "never run" forever
# and a wrapper writing a file nobody reads is not wired to anything.
VERIFY_STATUS="${WATCHDOG_VERIFY_STATUS:-$HOME/.vm-verify-status}"
# The AIS-OS morning briefing: where it writes briefings/<date>.md, and its
# launchd slot. The slot is a copy of the Hour/Minute in AIS-OS's
# infra/launchd/no.justresults.aios-briefing.plist, which lives in another repo and
# which no test here can read: a change there needs one here, by hand.
BRIEFINGS="${WATCHDOG_BRIEFINGS:-$HOME/projects/AIS-OS/briefings}"
BRIEFING_SCHEDULE="${WATCHDOG_BRIEFING_SCHEDULE:-06:00}"
# How long to wait for a briefing that is being written while this runs (the
# login race between the two catch-ups), and how often to look. A run takes 1-3
# minutes, plus the catch-up's own wait for the network.
BRIEFING_WAIT="${WATCHDOG_BRIEFING_WAIT:-600}"
BRIEFING_POLL="${WATCHDOG_BRIEFING_POLL:-10}"
# Last night's bar counts, so the report can say what the nightly ADDED rather
# than only what exists. A total alone cannot distinguish a healthy estate from
# one whose ingestion died a month ago.
TRADEFLOW_STATE="${WATCHDOG_TRADEFLOW_STATE:-$HOME/.tradeflow-bars-state}"

# How many patch releases a host may sit behind the newest one in the estate
# before the drift becomes a FAILURE rather than a note.
#
# 7 releases, paired with the WEEKLY updater. Claude Code shipped 2.1.220 ->
# 2.1.234 in the 18 days to 2026-08-18, about 0.8 releases a day, so 7 is roughly
# nine days: one missed Monday does not alarm, two do. It was 25 (a month) for
# exactly as long as updates were monthly -- claude-update.yml and its 04:30
# Monday agent are what make the tighter bound honest. Loosen this if the weekly
# job goes away, or it goes red in a window nothing is going to close.
CLAUDE_MAX_DRIFT="${WATCHDOG_CLAUDE_MAX_DRIFT:-7}"

# The release `claude update` would install, read from the manifest the CLI
# itself reads. Not npm: the two disagree. On 2026-08-24 npm's `stable` tag said
# 2.1.231 while `latest` said 2.1.241, and the fleet sets no autoUpdatesChannel,
# whose default inside the 2.1.234 binary is `latest` -- so `stable` would have
# been a permanently wrong reference that reads the fleet as AHEAD of upstream.
CLAUDE_RELEASE_URL="${WATCHDOG_CLAUDE_RELEASE_URL:-https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/latest}"

# How far behind that release the fleet may sit before it is a FAILURE.
#
# This is the half of the check that CLAUDE_MAX_DRIFT cannot see. Drift compares
# hosts to EACH OTHER, so a fleet that stops updating together stays at spread 0
# and reports "aligned" for ever on a version that is months old. That is not
# hypothetical: on 2026-08-24 the weekly updater's first real launchd firing died
# on PATH, every host stayed at 2.1.234, upstream was at 2.1.241 -- and the
# watchdog said aligned. claude-update.sh's header claimed drift would catch a
# stalled updater; it cannot, and this is what does.
#
# 10 releases. Measured cadence is 0.8-1.2 a day (2.1.220 -> 2.1.234 in 18 days;
# 2.1.234 -> 2.1.241 in 6), so a normal week peaks near 7 behind on the Sunday
# before Monday's run, and 10 leaves headroom over that without letting two
# missed Mondays pass unremarked. This is the pair CLAUDE.md demands for every
# scheduled job -- the agent's exit code says a run FAILED, this says it stopped
# happening -- and it needs no status file because the fleet's own version is
# the record.
CLAUDE_MAX_UPSTREAM_LAG="${WATCHDOG_CLAUDE_MAX_UPSTREAM_LAG:-10}"
VERIFY_MAX_AGE_H="${WATCHDOG_VERIFY_MAX_AGE_H:-192}"
# Machines whose ~/.claude may hold standard work GitHub has not got. NOT "the
# canonical machine" — GitHub is canonical, and this is the list of places a
# change can hide before it gets there. `localhost` is bb itself, checked
# without ssh. Declared identically in deploy-claude-standard.yml and
# preflight.sh; tests/authoring-host-tests.sh fails if the three disagree,
# because a guard pointed at a machine nobody edits reports green for ever.
STANDARD_HOSTS="${WATCHDOG_STANDARD_HOSTS:-${GOLDEN_AUTHOR_HOSTS:-bb-laptop,localhost}}"
# The tree the deploy reads (check_golden_checkout).
export GOLDEN_SRC="${WATCHDOG_GOLDEN_SRC:-${GOLDEN_SRC:-$HOME/Claude-Workspace/sources/claude-config}}"
# The branch the deploy pulls (deploy-claude-standard.yml: origin/master).
GOLDEN_BRANCH="${WATCHDOG_GOLDEN_BRANCH:-master}"
# The gateway's cron jobs, by name, comma-separated. A job added or retired on
# vm-225 is a one-line change here, or the check says so the next morning.
HERMES_CRON_JOBS="${WATCHDOG_HERMES_CRON_JOBS:-Topic news digest,Inbox scan,Insights digest,Estate watchdog,YOLO daily report}"
# Per-machine by design and therefore permanently dirty: settings.json carries
# permissions.defaultMode, which the deploy deliberately never ships
# (verify.yml asserts permissions is null on every VM). Counting it would
# make this check red for ever, and house/enforcement.md is explicit that a
# guard which cries wolf gets muted.
STANDARD_EXEMPT="${WATCHDOG_STANDARD_EXEMPT:-settings.json}"
# Paths under ~/.claude that a MACHINE writes, not a human. Claude Code's
# auto-memory appends to projects/<slug>/memory/*.md during ordinary sessions,
# so this tree goes dirty on its own — and on 2026-08-25 exactly one such file
# (catalyze-pr-workflow.md) made "no unpushed standard on localhost" a top-line
# PROBLEM about work nobody had done. A watchdog that reports its own estate's
# robots is the purest form of crying wolf.
#
# The pathspec is the WHOLE robot bucket, not a sample: `git ls-files projects/`
# is 81 files and every one of them is projects/*/memory/*.md, because
# ~/.claude/.gitignore:89-97 admits nothing else from that tree. telemetry/ and
# usage-data/ need no entry here — they are ignored outright.
#
# These paths stay VISIBLE as a note in the report body, which reaches Telegram
# on every problem day and on the Monday heartbeat, so uncommitted memory is
# unseen for at most a week. That is the deliberate bound; a harder one would be
# a check of its own.
STANDARD_ROBOT="${WATCHDOG_STANDARD_ROBOT:-projects/*/memory/*.md}"
HEARTBEAT_DOW="${WATCHDOG_HEARTBEAT_DOW:-1}"   # 1 = Monday
# Where the previous run's findings are remembered, so this one can say which of
# them are NEW. Without it every morning restates the whole backlog in the same
# voice it uses for a fire, and the reader stops being able to tell them apart.
FINDINGS="${WATCHDOG_FINDINGS:-$HOME/.estate-watchdog-findings}"
# The INSTALLED plists — what launchd actually runs. Not scripts/*.plist in this
# repo, which is the copy; commit fff0c17 fixed a check that confused the two.
AGENT_DIR="${WATCHDOG_AGENT_DIR:-$HOME/Library/LaunchAgents}"
# Absolute, for the same reason as GH: launchd hands this agent
# PATH=/usr/bin:/bin:/usr/sbin:/sbin. Versioned, so a `brew upgrade` to a newer
# minor cannot change the interpreter under the job. Was Apple's /usr/bin/python3
# (3.9, past end of life) until 2026-12-08. The helpers stay stdlib only, so the
# Linux CI runner runs them under its own python3. insights-report.sh pins the
# same one; tests/test_interpreter_pin.py fails if the two disagree.
PY="${WATCHDOG_PY:-/opt/homebrew/bin/python3.13}"

# Agents that also write a status file which a check of its own reads. For these
# the FILE is the verdict and launchd's exit code is corroboration, because two
# records of one run must not become two findings: on 2026-08-25 vm-222's
# guard.py drift was reported once as `vm-verify — last exit code 2` and once as
# `weekly fleet verify — last run FAILED`, and the headline said 3 problems when
# there were 2.
#
# vm-verify only. Demoting an agent's exit code is safe ONLY where the status
# file is written on every path out of the wrapper including its refusals —
# vm-verify.sh's record() is (see its comment), and extending this map to
# another agent needs that same proof, not an assumption.
typeset -A AGENT_STATUS_READER
AGENT_STATUS_READER=(vm-verify "weekly fleet verify")

# Findings whose evidence is a RECORD written by a scheduled job, keyed to the
# agent that owns the record. Such a finding cannot change until that agent
# fires again, so the report owes the reader both the next firing and the way to
# force one. check_agent's own labels ARE the agent names and need no entry.
typeset -A REMEDY
REMEDY=("weekly fleet verify" vm-verify "aios briefing" aios-briefing)
# An ARRAY, not a string: zsh does not word-split unquoted parameters, so a
# string here becomes a single command name and every remote check fails for
# the wrong reason. Caught on the first run, 2026-08-10.
typeset -a SSH
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=15)

typeset -a FAILURES
typeset -i CHECKS=0

# check <label> <command...> — the command's exit status is the verdict.
check() {
  local label="$1"; shift
  CHECKS=$((CHECKS + 1))
  local out rc
  out=$("$@" 2>&1); rc=$?
  if (( rc == 0 )); then
    # Print the detail on success too. Checks already return their evidence —
    # "7d: 9 visitors, 14 pageviews", "aios-2026-08-13.dump 12h", "main green
    # (CI)" — and this discarded all of it, so the report said a thing was fine
    # without ever saying what it measured. A number nobody sees is a number
    # nobody can notice halving.
    print -r -- "  ok    $label${out:+ — $out}"
    return
  fi
  # 75 (EX_TEMPFAIL) is a check saying "I could not look, and that is not a
  # fault": printed, counted, and kept out of FAILURES, so it reaches the report
  # body without raising the header to PROBLEM. Not a pass — the line says so.
  # A check has to return it on purpose; no tool the checks call exits 75.
  # disk_check.py returns it for the other kind of note: worth saying, not yet
  # a fault (a disk past 80%, a backup nobody will restore).
  if (( rc == 75 )); then
    print -r -- "  note  $label — ${out:-(no output)}"
    return
  fi
  FAILURES+=("$label — ${out:-(no output)}")
  print -r -- "  FAIL  $label — ${out:-(no output)}"
}

# --- what is NEW, what is yesterday's, and when yesterday's can clear -------
#
# The bug class this exists for: a check whose oracle is a RECORD of a past run
# reports that record every morning until the job that wrote it runs again. On
# 2026-08-25 two of three PROBLEMs were the previous Monday's vm-222 failure,
# already worked on, and unable to change before the following Monday 05:30 no
# matter what anyone fixed. The script's header has always reasoned about the
# false-GREEN half of this (launchd keeps `last exit code = 0` for ever); this
# is the false-RED mirror, which went unhandled for as long.
#
# Nothing is suppressed. Suppression is how a real fault gets lost; the fix is
# to make the report say which findings it has already said, and what the reader
# would have to do to change them.

# finding_key <text> — the identity of a finding, stable across days.
#
# Normalises the volatile things a finding's evidence carries: the age suffix
# check_fleet_verify appends, "(25h ago)" -> "(Nh ago)", and a disk's numbers
# after "now" (disk_check.py: "over 90%, now 93% (97G of 104G)"), so a disk that
# fills further stays one finding while crossing 80 -> 90% is a new one.
# Nothing else, and
# deliberately not a general digit-collapse: "failed: vm-222" and "failed:
# vm-223" are different faults and must not share an identity.
#
# The stored key is the normalised STRING, not a hash of it. shasum on macOS and
# sha1sum on Linux are a portability split for no gain, and a state file you can
# read with cat is one you can debug at 07:00 on a phone.
#
# It is also flattened to ONE LINE, because plenty of evidence is not: a failing
# `git fetch` prints four lines and a blank one. The state file is one
# tab-separated record per finding, so a key holding a newline writes a record
# that reads back truncated at its first line, never matches the full key again,
# and reports NEW every morning for ever — the exact bug this function exists to
# prevent, in the one case the first version did not test. Found live on
# 2026-08-25, one run after that version landed.
#
# COLLAPSED, never truncated: the lines after the first are where a failure
# actually says what went wrong, and two faults sharing an opening line must
# stay two findings. Tabs go with the newlines, since a tab would split fields.
finding_key() {
  print -r -- "$1" \
    | sed -E 's/\(([0-9]+)([hd]) ago\)/(N\2 ago)/g; s/, now [0-9]+% \([^)]*\)/, now N%/g' \
    | tr '\n\r\t' '   ' | tr -s ' ' | sed -E 's/^ +//; s/ +$//'
}

# load_findings — fill FIRST_SEEN from the previous run's file.
#
# An absent, unreadable or garbled file means every finding reads NEW. That is
# the right answer on a first run, and the safe direction for a failed write:
# louder, never quieter. A line whose first field is not a number is skipped
# rather than trusted, so a half-written file cannot date a finding to 1970.
load_findings() {
  typeset -gA FIRST_SEEN
  FIRST_SEEN=()
  [[ -r "$FINDINGS" ]] || return 0
  local ts key
  while IFS=$'\t' read -r ts key; do
    [[ -n "$key" && "$ts" == <-> ]] && FIRST_SEEN[$key]="$ts"
  done <"$FINDINGS"
  return 0
}

# save_findings <now-epoch> — rewrite the file to EXACTLY the current findings.
#
# Two properties matter and both are about what is absent. A cleared finding
# falls out, so this is self-clearing rather than an ever-growing mute list —
# the shape that eventually hides a live fault behind a stale entry. And it is
# called once, after a complete run, so a watchdog that died halfway leaves
# yesterday's file intact and the findings it never reached read as REPEAT
# tomorrow rather than all resetting to NEW.
#
# printf, not `print -r`: the format is tab-separated and `print -r` does not
# expand \t, so the file would be separated by the two literal characters
# backslash-t, parse back as one field, and date every finding to today for ever.
save_findings() {
  local now="$1" f key
  : >"$FINDINGS" || return 0
  (( ${#FAILURES[@]} > 0 )) || return 0
  for f in "${FAILURES[@]}"; do
    key=$(finding_key "$f")
    printf '%s\t%s\n' "${FIRST_SEEN[$key]:-$now}" "$key" >>"$FINDINGS"
  done
  return 0
}

# next_fire <agent> [now-epoch] — "Mon 2026-08-31 05:30|6", or nothing.
#
# `launchctl print` does NOT carry a next-fire date for a calendar-interval job
# (checked on no.justresults.vm-verify, 2026-08-25: it prints runs, last exit
# code and the stream name, and stops). So the plist is the only source, and
# plistlib is a better reader of it than any sed.
#
# Nothing is printed when the plist is missing, unreadable, carries no
# StartCalendarInterval, or names no Hour: a next-run time that is wrong is
# worse than one that is absent, because absent is visibly absent.
#
# Whole-DAY granularity, so a run scheduled across a DST boundary is reported an
# hour out. That is fine for "wait or act?" and is not worth a timezone library.
next_fire() {
  local agent="$1" now="${2:-$(date +%s)}"
  local plist="$AGENT_DIR/no.justresults.$agent.plist"
  [[ -r "$plist" ]] || return 0
  "$PY" - "$plist" "$now" 2>/dev/null <<'PYEOF'
import plistlib, sys, time

path, now = sys.argv[1], int(sys.argv[2])
try:
    with open(path, "rb") as fh:
        spec = plistlib.load(fh).get("StartCalendarInterval")
except Exception:
    sys.exit(0)
if spec is None:
    sys.exit(0)
# launchd allows a single dict or an array of them.
intervals = [spec] if isinstance(spec, dict) else list(spec)

best = None
for iv in intervals:
    if not isinstance(iv, dict) or iv.get("Hour") is None:
        continue                      # "every hour" is not a time we can name
    weekday, hour, minute = iv.get("Weekday"), iv["Hour"], iv.get("Minute", 0)
    for day in range(8):              # 8, so a weekly job always finds its day
        base = time.localtime(now + day * 86400)
        cand = time.mktime((base.tm_year, base.tm_mon, base.tm_mday,
                            hour, minute, 0, 0, 0, -1))
        if cand <= now:
            continue
        got = time.localtime(cand)
        # launchd counts Sunday as 0 AND as 7; Python counts Monday as 0.
        if weekday is not None and (got.tm_wday + 1) % 7 != weekday % 7:
            continue
        if best is None or cand < best:
            best = cand
        break
if best is None:
    sys.exit(0)

# Calendar days apart, not floor(seconds/86400): from Tuesday noon to Monday
# 05:30 is 5.7 elapsed days and 6 nights' sleep, and the reader is counting the
# latter.
day_of = lambda t: time.mktime(t[:3] + (0, 0, 0, 0, 0, -1))
days = int(round((day_of(time.localtime(best)) - day_of(time.localtime(now))) / 86400))
print("%s|%d" % (time.strftime("%a %Y-%m-%d %H:%M", time.localtime(best)), days))
PYEOF
}

# render_finding <"label — evidence"> <first-seen-epoch> <now-epoch>
#
# One headline entry: the finding, how long it has been saying this, and — where
# a scheduled job owns the evidence — when it can next change and how to change
# it now. Indented continuation lines, so the bullet list stays scannable on a
# phone.
render_finding() {
  local entry="$1" seen="$2" now="$3"
  local label="${entry%% — *}"
  local age_d=$(( ( now - seen ) / 86400 ))

  if (( age_d < 1 )); then
    print -r -- "• $label — NEW"
  else
    # GNU form then BSD form, and the verdict is whether the OUTPUT LOOKS LIKE A
    # DATE — never the exit code. `date -r` means "reference file" on GNU and
    # "epoch" on BSD, so the wrong one here does not fail, it answers about the
    # wrong thing. Same rule as the stat pair in check_fleet_verify.
    local since
    since=$(date -d "@$seen" '+%m-%d' 2>/dev/null)
    [[ "$since" == <->-<-> ]] || since=$(date -r "$seen" '+%m-%d' 2>/dev/null)
    [[ "$since" == <->-<-> ]] || since="?"
    print -r -- "• $label — REPEAT since $since (${age_d}d)"
  fi
  # Every line indented under the bullet, blank ones dropped. Evidence is often
  # several lines (a failed `git fetch` is four and a blank), and unindented
  # continuation reads as a separate finding on a phone while a blank line
  # splits the message outright.
  print -r -- "${entry#* — }" | sed '/^[[:space:]]*$/d; s/^/    /'

  # The owning agent: a check_agent label IS one, and REMEDY names the rest.
  local agent="${REMEDY[$label]:-}"
  [[ -n "$agent" ]] || [[ ! -r "$AGENT_DIR/no.justresults.$label.plist" ]] || agent="$label"
  [[ -n "$agent" ]] || return 0

  local when; when=$(next_fire "$agent" "$now")
  if [[ -n "$when" ]]; then
    local at="${when%|*}" in_d="${when#*|}"
    case "$in_d" in
      0) print -r -- "    cannot clear before $at (today)" ;;
      1) print -r -- "    cannot clear before $at (tomorrow)" ;;
      *) print -r -- "    cannot clear before $at (in ${in_d}d)" ;;
    esac
  fi
  print -r -- "    re-run now: launchctl kickstart -k gui/$(id -u)/no.justresults.$agent"
}

# --- bb: launchd agents ----------------------------------------------------
#
# Asserts the program file EXISTS, not merely that the agent is registered.
# A registered agent whose program was deleted is exactly the 2026-08-09 case:
# launchd reports it fine and it never runs.

check_agent() {
  local label="$1"
  local prog
  prog=$(launchctl print "gui/$(id -u)/no.justresults.$label" 2>/dev/null \
           | awk '/^\tprogram = /{print $3; exit}')
  [[ -n "$prog" ]] || { echo "agent not loaded"; return 1; }
  [[ -e "$prog" ]] || { echo "program missing: $prog"; return 1; }
  local rc
  rc=$(launchctl print "gui/$(id -u)/no.justresults.$label" 2>/dev/null \
         | sed -n 's/.*last exit code = //p' | head -1)
  case "$rc" in
    ""|0|"(never exited)") return 0 ;;
  esac

  # Where a status-file reader already judges this agent's last run, the exit
  # code is the SAME FACT and must not be a second finding. On 2026-08-25
  # vm-222's guard.py drift arrived as `vm-verify — last exit code 2` AND as
  # `weekly fleet verify — last run FAILED`, so the headline said 3 problems
  # over 2, and fixing one thing would have cleared two lines.
  #
  # The file is the stronger oracle, not merely the tidier one: vm-verify.sh
  # writes it on every path out including its refusals, so it says WHY, and it
  # has an mtime, which is the only thing that can report a job that stopped
  # firing. This demotion is safe only under that pair of properties — it is
  # keyed to specific agents for that reason, and adding one needs the proof,
  # not the assumption.
  #
  # Everything above this line still fails: not loaded, and program missing,
  # are conditions no status file can speak for.
  local carrier="${AGENT_STATUS_READER[$label]:-}"
  if [[ -n "$carrier" ]]; then
    echo "rc $rc — verdict carried by \"$carrier\""
    return 0
  fi
  echo "last exit code $rc"
  return 1
}

# --- bb: the AIS-OS morning briefing --------------------------------------
#
# Oracle: a record, briefings/<date>.md, written by a daily job (06:00), judged
# against the most recent slot, never against an age bound. A 26 h bound passes
# a briefing that missed today because yesterday's is 24.6 h old at 06:40, so it
# would fire only on the second miss. Writer: a machine, and a machine closes
# the loop (aios-briefing-catchup, at login), so a miss is a FAIL.
#
# The briefing missed 2026-12-12 to -15, bb off over 06:00 each morning, and
# check_agent said ok all four days: `last exit code = 0` survives for ever.
#
# At login the briefing's catch-up and the watchdog's catch-up start together,
# so a briefing being written now is waited for, boundedly, not reported missed.

# The full path, so an editor or a `grep` naming the script is not a run. launchd
# starts it through its `env bash` shebang, so the path stays in the arguments.
briefing_running() { pgrep -f "${BRIEFINGS:h}/scripts/morning-briefing.sh" >/dev/null 2>&1; }

# check_aios_briefing [now] — now is for the tests; it defaults to the clock.
check_aios_briefing() {
  zmodload zsh/datetime
  local now="${1:-$EPOCHSECONDS}" slot day f waited=0
  [[ -d "$BRIEFINGS" ]] || { echo "no briefings directory at $BRIEFINGS"; return 1; }
  slot=$(SCHEDULE="$BRIEFING_SCHEDULE" last_scheduled_slot "$now")
  strftime -s day '%Y-%m-%d' "$slot"
  f="$BRIEFINGS/$day.md"

  while [[ ! -s "$f" ]] && briefing_running && (( waited < BRIEFING_WAIT )); do
    sleep "$BRIEFING_POLL"
    waited=$(( waited + BRIEFING_POLL ))
  done
  if [[ -s "$f" ]]; then
    echo "$day.md"
    return 0
  fi

  local -a newest=("$BRIEFINGS"/<->-<->-<->.md(N.L+0On))
  # "No briefing", not "the job did not run": morning-briefing.sh swallows a
  # failed briefing.py, which leaves the same evidence. The log tells them apart.
  local msg="no briefing for $day at the $BRIEFING_SCHEDULE slot (newest: ${${newest[1]:-none}:t}; log: ~/Library/Logs/aios-briefing.log)"
  briefing_running && msg+="; a run is still running after ${BRIEFING_WAIT}s"
  echo "$msg"
  return 1
}

# --- CI health -------------------------------------------------------------
#
# aios CI was red on EVERY run from 2026-08-07 to 2026-08-13 and nothing said so.
# Both jobs were dying during dependency install, so no lint, type check or test
# had actually executed on any commit for a week; when they finally ran they
# immediately found a real production bug. GitHub had been emailing about it the
# whole time, which is precisely the evidence that email is not a channel here.
#
# Checks the DEFAULT branch, read from the API rather than assumed: four repos in
# this estate still default to `master`, and hardcoding `main` is the same bug
# the review guard once shipped.

check_ci() {
  local repo="$1"
  local slug="BigCandyBunny/$repo"
  local branch run conclusion run_state created age

  branch=$("$GH" api "repos/$slug" --jq .default_branch 2>&1) || {
    echo "cannot reach GitHub: ${branch:0:80}"; return 1; }

  # Only workflows that STILL EXIST and are enabled. Deleting a workflow does not
  # delete its runs, so aios kept reporting "Deploy failure" after deploy.yml was
  # removed on 2026-08-13 — a permanent false alarm about a file that is gone,
  # which is the precise way a watchdog earns the right to be ignored.
  local active
  active=$("$GH" api "repos/$slug/actions/workflows" \
             --jq '[.workflows[] | select(.state == "active") | .name] | join(";")' 2>&1) || {
    echo "cannot list workflows: ${active:0:80}"; return 1; }
  [[ -n "$active" ]] || { echo "no workflows defined on $branch"; return 1; }

  # Latest run PER WORKFLOW, not the newest run overall. aios has two workflows,
  # and on 2026-08-13 a red Deploy sat on top of a green CI from the same commit
  # -- reporting only the newest would have said "main is failure" about a gate
  # that had just passed. A verdict that names no workflow is not a lead.
  run=$("$GH" run list --repo "$slug" --branch "$branch" --limit 30 \
          --json name,conclusion,status,createdAt \
          --jq 'group_by(.name) | map(sort_by(.createdAt) | last)
                | map("\(.name)|\(.conclusion)|\(.status)|\(.createdAt)") | join(";")' 2>&1) || {
    echo "gh run list failed: ${run:0:80}"; return 1; }

  # No runs at all on the default branch means the workflow is missing, disabled,
  # or filtered to branches that never fire — all of which read as "green" to
  # anyone glancing at the repo, and none of which are.
  [[ -n "$run" && "$run" != "null|null|null|null" ]] || {
    echo "no CI run on $branch — workflow missing or never triggered"; return 1; }

  # Only the names not already declared at the top of the function: re-declaring
  # an existing local with `local` makes zsh echo the assignment into stdout,
  # which lands in the report as noise.
  local -a bad ok_wf
  local entry name
  for entry in ${(s.;.)run}; do
    name="${entry%%|*}"; entry="${entry#*|}"
    # Skip runs belonging to a workflow that no longer exists.
    [[ ";$active;" == *";$name;"* ]] || continue
    conclusion="${entry%%|*}"; entry="${entry#*|}"
    # `status` is read-only in zsh, hence run_state — assigning to it silently
    # aborted the whole function on every repo. Found by testing it standalone.
    run_state="${entry%%|*}"; created="${entry#*|}"

    if [[ "$run_state" != "completed" ]]; then
      ok_wf+=("$name:$run_state")
      continue
    fi
    if [[ "$conclusion" == "success" ]]; then
      ok_wf+=("$name")
    else
      age=$(( ( $(date +%s) - $(date -j -f "%Y-%m-%dT%H:%M:%SZ" "$created" +%s 2>/dev/null || echo 0) ) / 86400 ))
      bad+=("$name $conclusion ${age}d")
    fi
  done

  if (( ${#bad[@]} > 0 )); then
    echo "$branch — ${(j:, :)bad}"
    return 1
  fi
  # Every run filtered out means the active workflows have never run on this
  # branch. Silence is not success.
  (( ${#ok_wf[@]} > 0 )) || {
    echo "no run on $branch for any active workflow"; return 1; }
  echo "$branch green (${(j:, :)ok_wf})"
  return 0
}

# The control node's own gh, which monthly-update.sh upgrades through brew. A
# live read: gh prints its release date, so an upgrade that stopped working
# shows as a release grown old. `brew upgrade gh` by hand clears it at once.
check_gh_current() {
  local out released age
  out=$("$GH" --version 2>&1) || { echo "gh does not run: ${out:0:80}"; return 1; }
  released=$(print -r -- "$out" | sed -nE '1s/^gh version .*\(([0-9]{4}-[0-9]{2}-[0-9]{2})\).*$/\1/p')
  [[ -n "$released" ]] || { echo "no release date in: ${out:0:80}"; return 1; }
  age=$("$PY" -c 'import datetime as d, sys; print((d.date.today() - d.date(*map(int, sys.argv[1].split("-")))).days)' "$released") || {
    echo "cannot compute the age of $released"; return 1; }
  if (( age > GH_MAX_AGE_DAYS )); then
    echo "installed release is $age days old ($released) — run: brew upgrade gh"
    return 1
  fi
  echo "gh ${${(z)out}[3]}, released $released"
}

# --- justresults.no analytics ----------------------------------------------
#
# The failure worth catching is not "few visitors" -- it is the beacon silently
# not loading, after which the dashboard reads zero and a broken site is
# indistinguishable from a quiet week. So the health check is separate from, and
# louder than, the number.
#
# Deliberately READ-ONLY. An earlier manual probe POSTed to /api/event to prove
# ingest works, which wrote a real synthetic pageview into production stats.
# Doing that on a schedule would corrupt the very numbers this is here to watch.

check_analytics_beacon() {
  local code
  code=$(curl -sS -o /tmp/.plausible-beacon.js -w '%{http_code}' --max-time 20 \
           "${PLAUSIBLE_URL}${PLAUSIBLE_BEACON}" 2>&1) || {
    echo "cannot reach $PLAUSIBLE_URL"; return 1; }
  [[ "$code" == "200" ]] || { echo "beacon returned HTTP $code"; return 1; }
  # A 200 serving an empty body would otherwise read as healthy.
  [[ -s /tmp/.plausible-beacon.js ]] || { echo "beacon is empty"; return 1; }
  rm -f /tmp/.plausible-beacon.js
  echo "beacon 200"
}

# Asserts the page still REFERENCES the beacon. A deploy that drops the script
# tag leaves Plausible itself perfectly healthy and collecting nothing, which no
# check against the analytics host alone could ever see.
check_analytics_wired() {
  local body
  body=$(curl -sS --max-time 20 "https://www.${PLAUSIBLE_SITE}/" 2>&1) || {
    echo "cannot fetch the site"; return 1; }
  [[ "$body" == *"${PLAUSIBLE_URL}${PLAUSIBLE_BEACON}"* ]] || {
    echo "the served page no longer loads the beacon"; return 1; }
  [[ "$body" == *"data-domain=\"${PLAUSIBLE_SITE}\""* ]] || {
    echo "beacon present but data-domain is wrong or missing"; return 1; }
  echo "script tag present"
}

# The number itself. Needs an API key; without one this is NOT registered as a
# check at all -- a check that cannot answer must not report ok, and one that
# can never pass until a human does something would just be muted.
check_analytics_stats() {
  local token out visitors pageviews
  # Accept either a bare token or `PLAUSIBLE_TOKEN=...` — the .env habit is the
  # natural way to write this file, and a KEY= prefix smuggled into the
  # Authorization header fails as a 401, which looks exactly like a bad token.
  # Also strips quotes and the trailing newline every editor adds.
  token=$(sed -E -e "/^[[:space:]]*(#|$)/d" \
                 -e "s/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=//" \
                 -e "s/^[\"']//" -e "s/[\"'][[:space:]]*$//" \
                 -e "s/[[:space:]]+$//" \
                 "$PLAUSIBLE_TOKEN_FILE" 2>/dev/null | head -1)
  [[ -n "$token" ]] || { echo "no token in $PLAUSIBLE_TOKEN_FILE"; return 1; }
  out=$(curl -sS --max-time 20 -H "Authorization: Bearer ${token}" \
          "${PLAUSIBLE_URL}/api/v1/stats/aggregate?site_id=${PLAUSIBLE_SITE}&period=7d&metrics=visitors,pageviews" 2>&1) || {
    echo "stats API unreachable"; return 1; }
  visitors=$(print -r -- "$out" | sed -n 's/.*"visitors":{"value":\([0-9]*\).*/\1/p')
  pageviews=$(print -r -- "$out" | sed -n 's/.*"pageviews":{"value":\([0-9]*\).*/\1/p')
  # An error body parses to empty, which must not read as "0 visitors".
  [[ -n "$visitors" ]] || { echo "unparseable stats response: ${out:0:90}"; return 1; }
  echo "7d: ${visitors} visitors, ${pageviews} pageviews"
}

# --- Claude Code versions --------------------------------------------------
#
# Reports the spread; fails only on ABSENCE. Version equality is a proxy for the
# thing that matters -- does the standard's machinery still work on whatever is
# installed -- and making divergence itself a failure would go red every time a
# release lands, in the window before the monthly update.yml run closes it. An
# alert that is red by design is one nobody reads.
#
# A host with NO claude is different in kind: the hooks, skills and slash
# commands the standard deploys there do nothing at all, silently. vm-431 sat in
# claude_vms in exactly that state until 2026-08-13.
#
# A login zsh, because ~/.local/bin reaches PATH via ~/.zprofile.

# The key is read from vm-225's hermes/.env over SSH rather than the watchdog
# holding a credential of its own: launchd hands this agent almost no
# environment, and one more secret on disk is a worse trade than one more hop.
#
# SSH is an ARRAY, so tests/openrouter-credit-tests.sh substitutes a stub for it
# and drives every branch offline. Parsing and the threshold both live in the
# python here, so there is one parser rather than shell float arithmetic beside
# it disagreeing.
check_openrouter_credit() {
  local json out
  json=$("${SSH[@]}" "$VM225" '
    K=$(grep -m1 "^OPENROUTER_API_KEY" "$HOME/projects/hermes/.env" 2>/dev/null | cut -d= -f2- | tr -d "\"'"'"' ")
    [ -n "$K" ] || exit 1
    curl -sf --max-time 15 https://openrouter.ai/api/v1/credits -H "Authorization: Bearer $K"
  ' 2>/dev/null) || {
    print -r -- "could not read credits (no key in vm-225 hermes/.env, or the endpoint refused it)"
    return 1
  }

  out=$(printf '%s' "$json" | "$PY" -c '
import json, sys
floor = float(sys.argv[1])
try:
    d = json.load(sys.stdin)["data"]
    total = float(d["total_credits"])
    used = float(d["total_usage"])
except Exception:
    print("credits response was not the expected JSON")
    sys.exit(1)
left = total - used
msg = f"${left:.2f} of ${total:.2f} left"
if left < floor:
    print(f"{msg} - below the ${floor:.2f} floor; aios and Hermes both run on this account")
    sys.exit(1)
print(msg)
' "$OR_MIN_CREDIT") || { print -r -- "$out"; return 1; }
  print -r -- "$out"
}

# --- unpushed standard work ------------------------------------------------
#
# GitHub is canonical, and structurally rather than aspirationally: the deploy
# reads a read-only checkout of claude-config and never any machine's live
# ~/.claude, so origin defines the standard by construction. What that
# arrangement cannot see is the other direction -- a machine holding work origin
# never got. This is the check for it, and it runs over a SET of machines,
# because "the authoring machine" was a singleton that on 2026-08-16 named
# bb-laptop while every edit was happening on bb. Preflight reported ALL PASS
# about a machine that had authored nothing in weeks, which is green for the
# wrong reason and worse than red.
#
# ahead vs behind is kept from the deploy's version, and the distinction still
# matters: behind means origin already has everything this machine does, and
# reporting that as "unpushed work" once sent someone to commit on a laptop with
# nothing to commit.
#
# Untracked files count. They are the half no commit-counting check can see, and
# on the day this was written bb held 2098 lines of skills in exactly that state
# -- graphify/ and jmux-control/, on one disk, in no commit.
check_standard_pushed() {
  local host="$1"
  local probe out rc ahead behind dirty exempt head
  # A LITERAL tilde, expanded by whichever shell ends up running the probe.
  # Interpolating $HOME here baked the control node's /Users/leifnaess into the
  # command sent to bb-laptop, whose home is /home/leif — the check then
  # reported "no ~/.claude checkout" about a machine that has one. Caught on the
  # first live run, and tests/authoring-host-tests.sh now pins it.
  local home="${STANDARD_HOME:-~/.claude}"
  local exempt_path="${STANDARD_EXEMPT:-settings.json}"
  local robot_path="${STANDARD_ROBOT:-projects/*/memory/*.md}"

  # One probe, run locally for this machine and over ssh for the others. The
  # local case is not an optimisation: where the control node is also a place
  # work happens, `ssh bb` from bb is a round trip through sshd for nothing, and
  # having a local path is what lets the machine running this watch itself.
  # -uall on every count, so an untracked DIRECTORY is listed as the files
  # inside it. Without it git collapses `skills/graphify/` to one entry, which
  # made "2098 lines on one disk" read as "1 uncommitted path" — and, worse,
  # leaves an entry that is a directory rather than a file, which no
  # :(exclude,glob) on *.md can then cancel. The robot bucket depends on that.
  #
  # :(glob) is stated explicitly rather than left to git's default pathspec
  # matching, where `*` crosses `/` — projects/*/memory/*.md must mean exactly
  # one slug level and one file, or the exemption quietly widens.
  probe="cd $home 2>/dev/null || exit 9
    git fetch --quiet origin 2>/dev/null || exit 8
    printf '%s %s %s %s %s %s' \
      \"\$(git rev-list --count @{u}..HEAD)\" \
      \"\$(git rev-list --count HEAD..@{u})\" \
      \"\$(git status --porcelain -uall -- . ':(exclude)$exempt_path' ':(exclude,glob)$robot_path' | wc -l | tr -d ' ')\" \
      \"\$(git status --porcelain -uall -- '$exempt_path' | wc -l | tr -d ' ')\" \
      \"\$(git status --porcelain -uall -- ':(glob)$robot_path' | wc -l | tr -d ' ')\" \
      \"\$(git rev-parse --short HEAD)\""

  if [[ "$host" == "localhost" ]]; then
    out=$(/bin/sh -c "$probe" 2>/dev/null); rc=$?
  else
    out=$("${SSH[@]}" "$host" "$probe" 2>/dev/null); rc=$?
  fi

  # "I could not look" must never be recorded as "nothing to find" — so none of
  # these is a pass. But they are not one case. 255 is ssh itself: the machine
  # did not answer. For a laptop that is a shut lid or a trip, it can hold
  # nothing anyone could reach, and until 2026-10-11 it was a top-line PROBLEM
  # every morning it stayed off. That one is a NOTE (rc 75, see check): in the
  # report, not in the alarm. A machine that ANSWERS and cannot be read is a
  # fault and stays a failure, and so does anything about localhost, which is
  # running this and cannot be off.
  if (( rc == 255 )) && [[ "$host" != "localhost" ]]; then
    echo "$host did not answer (off, asleep or off the network) -- not checked"
    return 75
  fi
  case "$rc" in
    0) ;;
    9) echo "$host has no ~/.claude checkout"; return 1 ;;
    8) echo "$host cannot reach origin, so nothing was compared"; return 1 ;;
    *) echo "$host could not be read (rc $rc)"; return 1 ;;
  esac

  local robot
  local -a f
  f=(${=out})
  (( ${#f[@]} == 6 )) || { echo "$host returned an unreadable probe: ${out:0:60}"; return 1; }
  ahead="${f[1]}"; behind="${f[2]}"; dirty="${f[3]}"; exempt="${f[4]}"
  robot="${f[5]}"; head="${f[6]}"

  # The robot count rides along on EVERY verdict, pass or fail. It is demoted,
  # not dropped: a machine-written note still lives on one disk until someone
  # commits it, and the only thing being taken away is its ability to raise an
  # alarm about it every single morning.
  local also=""
  (( robot > 0 )) && also=", $robot memory note(s) uncommitted (machine-written)"

  if (( ahead > 0 )); then
    echo "$host has $ahead unpushed commit(s) at $head -- work origin has never seen$also"
    return 1
  fi
  if (( dirty > 0 )); then
    echo "$host has $dirty uncommitted path(s) at $head -- standard work on one disk only$also"
    return 1
  fi

  local note="$host $head"
  (( behind > 0 )) && note="$note, ${behind} behind origin (nothing unpushed; check_standard_current reports it)"
  (( exempt > 0 )) && note="$note, $exempt_path modified locally (per-machine, exempt)"
  note="$note$also"
  echo "$note"
  return 0
}

# Is this author host's OWN ~/.claude as new as origin?
#
# check_standard_pushed above asks the deploy's question -- could a VM get an
# older standard than this machine holds -- and to it behind is harmless. To the
# machine itself it is not: an author host's ~/.claude is a clone, and its hooks
# and house rules are whatever it last pulled. The deploy never reaches it. On
# 2026-10-23 bb and bb-laptop were both 9 commits behind, bb running a guard.py
# ten days old, and both passed every check. A separate fact with a separate fix.
#
# Oracle: a live observation, every run. Writer: a human (the pull), so a FAIL.
# Unreachable is a note (75), as in check_standard_pushed. So is every other
# "could not look": the probe prefix (cd, fetch, @{u}) is the same as
# check_standard_pushed's, which already FAILs on it -- failing here too made
# one fault two problems (CLAUDE.md §3 rule 3). The note names that check.
check_standard_current() {
  local host="$1" probe out rc
  local home="${STANDARD_HOME:-~/.claude}"  # literal tilde: see check_standard_pushed
  probe="cd $home 2>/dev/null || exit 9
    git fetch --quiet origin 2>/dev/null || exit 8
    printf '%s %s' \"\$(git rev-list --count HEAD..@{u})\" \"\$(git rev-parse --short HEAD)\""
  if [[ "$host" == "localhost" ]]; then
    out=$(/bin/sh -c "$probe" 2>/dev/null); rc=$?
  else
    out=$("${SSH[@]}" "$host" "$probe" 2>/dev/null); rc=$?
  fi
  if (( rc == 255 )) && [[ "$host" != "localhost" ]]; then
    echo "$host did not answer (off, asleep or off the network) -- not checked"
    return 75
  fi
  local owner="not checked; 'no unpushed standard on $host' reports it"
  case "$rc" in
    0) ;;
    9) echo "$host has no ~/.claude checkout -- $owner"; return 75 ;;
    8) echo "$host cannot reach origin, so nothing was compared -- $owner"; return 75 ;;
    *) echo "$host could not be read (rc $rc) -- $owner"; return 75 ;;
  esac
  local -a f
  f=(${=out})
  (( ${#f[@]} == 2 )) || { echo "$host returned an unreadable probe: ${out:0:60} -- $owner"; return 75; }
  if (( f[1] > 0 )); then
    local pull="git -C ~/.claude pull --ff-only"
    [[ "$host" == "localhost" ]] || pull="ssh $host '$pull'"
    echo "$host is ${f[1]} commit(s) behind origin at ${f[2]} -- its own hooks and house rules are older than the standard. Fix: $pull"
    return 1
  fi
  echo "$host ${f[2]}, current"
  return 0
}

# The tree the deploy actually reads. Preflight asserts this too, but only when
# someone is deploying; between deploys it can drift for weeks unseen.
#
# Compared against origin/$GOLDEN_BRANCH by name, never `@{u}`: on 2026-11-27
# the checkout sat on a branch with no upstream, `@{u}` failed, the count came
# back empty, and the finding read "[: : integer expression expected" — red, but
# naming nothing. The branch is asserted first, so that case says what it is.
check_golden_checkout() {
  local src="$GOLDEN_SRC" br="${GOLDEN_BRANCH:-master}" head behind dirty
  git -C "$src" rev-parse --git-dir >/dev/null 2>&1 || { echo "no checkout at $src"; return 1; }
  # The refspec is named, so a narrowed remote.origin.fetch cannot leave
  # origin/$br stale and read as current — the deploy's ~/.claude fetch does the same.
  git -C "$src" fetch --quiet origin "+refs/heads/${br}:refs/remotes/origin/${br}" \
    || { echo "cannot reach origin"; return 1; }
  head=$(git -C "$src" symbolic-ref --short -q HEAD)
  [[ -n "$head" ]] || {
    echo "detached HEAD at $(git -C "$src" rev-parse --short HEAD), not $br — the deploy would ship that commit"; return 1; }
  [[ "$head" == "$br" ]] || {
    echo "on branch $head, not $br — the deploy would ship $head. Fix: git -C $src checkout $br"; return 1; }
  behind=$(git -C "$src" rev-list --count "HEAD..origin/$br" 2>/dev/null)
  [[ "$behind" == <-> ]] || { echo "cannot compare HEAD with origin/$br"; return 1; }
  (( behind == 0 )) || { echo "$behind commit(s) behind origin/$br — the deploy would ship an old standard"; return 1; }
  dirty=$(git -C "$src" status --porcelain | wc -l | tr -d ' ')
  (( dirty == 0 )) || { echo "$dirty local change(s) in the read-only checkout"; return 1; }
  echo "$(git -C "$src" rev-parse --short HEAD), clean"
}

# Every expected job by name, whole-name match. It was `>= 4` under the label
# "all 4 cron jobs present" while the store held five, so losing any one passed.
# An extra job is said but is not a fault: adding one is deliberate, losing one
# is the outage (a restart onto the wrong HERMES_HOME orphans them all).
check_hermes_cron_jobs() {
  local listing n
  local -a want have missing extra
  listing=$("${SSH[@]}" "$VM225" \
    'export HERMES_HOME=/home/leif/projects/hermes; ~/.local/bin/hermes cron list 2>/dev/null') \
    || { echo "could not list the gateway's cron jobs on vm-225"; return 1; }
  have=(${(f)"$(print -r -- "$listing" | sed -n 's/^ *Name: *//p' | sed 's/ *$//')"})
  want=("${(@s:,:)HERMES_CRON_JOBS}")
  for n in "${want[@]}"; do (( ${have[(Ie)$n]} )) || missing+=("$n"); done
  for n in "${have[@]}"; do (( ${want[(Ie)$n]} )) || extra+=("$n"); done
  if (( ${#missing} )); then
    echo "missing: ${(j:, :)missing} (${#have} job(s) in the gateway store)"
    return 1
  fi
  if (( ${#extra} )); then
    echo "${#want} of ${#want} present · also: ${(j:, :)extra}"
  else
    echo "${#want} of ${#want} present"
  fi
}

# Is Telegram connected, by the gateway's own account. This asked the unit for its
# interpreter and whether that could import telegram, until a Hermes update on
# 2026-12-12 quoted ExecStart and pointed it at a launcher: two days red over a
# working Telegram. gateway_state.json is the live answer, with two ways to lie:
#   - a restart merges into the old file, so the entry must be written by the
#     process that is running now;
#   - a gateway that stopped writing keeps its last state, so the file's 60 s
#     heartbeat must be fresh. Judged against vm-225's clock, not bb's.
# The heartbeat comes from a housekeeping thread, so it does not prove the loop
# that polls Telegram is alive. Hermes's own loop watchdog covers that: it exits a
# frozen gateway within about 2 minutes, unless gateway.loop_watchdog is false.
# A drop mid-session reads "retrying", not "connected". The file is Hermes's, not
# an interface: a format change is a red that names the file.
check_hermes_telegram() {
  local answer
  answer=$("${SSH[@]}" "$VM225" \
    'echo "$(date +%s) $(systemctl --user show hermes-gateway -p MainPID --value)"
     cat /home/leif/projects/hermes/gateway_state.json') \
    || { echo "could not fetch gateway_state.json from vm-225"; return 1; }
  print -r -- "$answer" | "$PY" -c '
import json, sys
from datetime import datetime, timezone

MAX_AGE_MIN = 10
try:
    head, _, body = sys.stdin.read().partition("\n")
    now, pid = (int(x) for x in head.split())
    state = json.loads(body)
    tg = state["platforms"].get("telegram")
    written = datetime.fromisoformat(state["updated_at"]).astimezone(timezone.utc)
    age = (now - written.timestamp()) / 60
    if tg is not None:
        status, writer = tg["state"], tg["writer_pid"]
        why = tg.get("error_message") or tg.get("error_code")
except (ValueError, KeyError, TypeError, AttributeError) as e:
    print(f"cannot read gateway_state.json: {type(e).__name__}: {e}")
    sys.exit(1)

if pid == 0:
    fault = "hermes-gateway is not running"
elif age > MAX_AGE_MIN:
    fault = f"the gateway stopped updating its state at {written:%Y-%m-%d %H:%M} UTC (it does so every minute)"
elif tg is None:
    fault = "the gateway has no telegram adapter"
elif writer != pid:
    fault = f"the telegram state is from PID {writer}, the gateway is PID {pid}"
elif status != "connected":
    fault = f"telegram is {status}" + (f": {why}" if why else "")
else:
    print(f"connected, gateway PID {pid}")
    sys.exit(0)
print(fault)
sys.exit(1)
'
}

# --- the weekly fleet verify -----------------------------------------------
#
# scripts/vm-verify.sh runs verify.yml every Monday under launchd and leaves one
# line in ~/.vm-verify-status. This reads it, and the reason it reads a FILE
# rather than the agent's exit code is the failure that check cannot see:
# launchd keeps "last exit code = 0" forever, so an agent that stopped firing in
# July still reports success in August. check_agent above already covers "the
# program is gone" and "the last run exited non-zero"; only the file's mtime can
# say "the last run was three weeks ago".
#
# Staleness is judged BEFORE the recorded verdict, deliberately. When both are
# true, "this has not run in three weeks" is the actionable finding and the
# recorded FAIL is three-week-old information — the same ordering argument as
# the dangling-import check in verify.yml.
# --- .22: the trade-flow nightly -------------------------------------------
#
# tradeflow-lake-refresh.timer (23:01 on .22) is the estate's only market-data
# ingestion. It reports the TOTAL and the DELTA, because a total alone cannot
# separate a healthy estate from one whose ingestion died a month ago -- the row
# count reads identically either way, which is this repo's whole bug class.
#
# The verdict does not re-derive a market calendar: an unchanged count is normal
# every weekend and every holiday, and a check that fires on those is a
# permanent false alarm. Whether the nightly ran and passed refresh_lake.py's
# coverage gate is vm-222's contract (user_timers), which names the run and its
# error; this check only says what the lake holds and lost.
#
# Reference numbers: one regular session is 78 five-minute bars x 27 symbols =
# 2106, plus 27 daily bars. Measured on the 2026-08-17 run.

check_tradeflow_bars() {
  local raw min5 daily last prev p5 pd d5 dd

  raw=$("${SSH[@]}" "$VM222" '
    m=$(sudo -u postgres psql -d tradeflow -Atc "SELECT count(*) FROM bars_5min" 2>/dev/null)
    d=$(sudo -u postgres psql -d tradeflow -Atc "SELECT count(*) FROM bars_daily" 2>/dev/null)
    t=$(sudo -u postgres psql -d tradeflow -Atc "SELECT max(timestamp) FROM bars_5min" 2>/dev/null)
    printf "%s|%s|%s\n" "$m" "$d" "$t"
  ' 2>/dev/null) || {
    print -r -- "cannot reach $VM222 or the query failed — no counts read"
    return 1
  }

  min5="${raw%%|*}"; raw="${raw#*|}"
  daily="${raw%%|*}"; raw="${raw#*|}"
  last="${raw%%|*}"

  # Absence must never read as zero. An empty psql result and a genuine count of
  # 0 are different facts, and the .26 exporter spent ten months proving that a
  # caller which cannot tell them apart reports "no data" forever.
  [[ "$min5" == <-> && "$daily" == <-> ]] || {
    print -r -- "unreadable counts from $VM222 (min5='${min5:0:40}' daily='${daily:0:40}')"
    return 1
  }

  # Compare BEFORE recording, and record only on a good read, so one unreachable
  # morning cannot silently rebase the baseline the next delta is measured from.
  if [[ -s "$TRADEFLOW_STATE" ]]; then
    prev=$(head -1 "$TRADEFLOW_STATE")
    p5="${prev%% *}"; pd="${prev##* }"
  fi

  if [[ "${p5:-}" == <-> && "${pd:-}" == <-> ]]; then
    d5=$(( min5 - p5 )); dd=$(( daily - pd ))
    if (( d5 < 0 || dd < 0 )); then
      print -r -- "rows LOST since the last run: bars_5min $p5 -> $min5, bars_daily $pd -> $daily"
      return 1
    fi
  fi

  print -r -- "$min5 $daily" > "$TRADEFLOW_STATE"

  if [[ "${p5:-}" == <-> && "${pd:-}" == <-> ]]; then
    print -r -- "$min5 min5 (+$d5) · $daily daily (+$dd) · last bar ${last:-none}"
  else
    print -r -- "$min5 min5 · $daily daily · last bar ${last:-none} (baseline, no previous run to compare)"
  fi
  return 0
}

# --- the fleet: each host's contract -----------------------------------------
#
# scripts/host_contract.json declares, per VM, the ports that must listen, the
# units that must be active, the timers whose last run must be recent and
# successful, and the containers that must run. host_contract.py builds one
# probe per host, which runs here over ssh, and judges its answer. Live state,
# read every morning, rather than a record of a past run, and every host is
# swept for failed units nobody declared.
#
# Why: on 2026-12-08 IB Gateway on vm-222 had been down since Sunday 07:45 and
# nothing here looked at it. The only vm-222 check read the nightly's last
# Result, and its text, which named no run, carried a new fault as a 3-day-old
# REPEAT of a different one. A failed timer's evidence now names its run, so a
# new failed run is a NEW finding.
#
# The contract is also the host list. It is read from the repo, not from the
# Proxmox inventory, for the reason CLAUDE_HOSTS always was: that needs an API
# token and ansible on PATH, and a watchdog that cannot run is worse than one
# that needs an edit. The edit is now one line of data in one file.

# load_contract_hosts — fill CONTRACT_HOSTS with "name|user@ip", or set
# CONTRACT_ERROR and return 1. Empty is never a valid answer.
load_contract_hosts() {
  local out n o u
  CONTRACT_HOSTS=()
  CONTRACT_ERROR=""
  out=$("$PY" "$HOST_CONTRACT" hosts --contract "$HOST_CONTRACT_FILE" 2>&1) || {
    CONTRACT_ERROR="${out#host_contract: }"
    return 1
  }
  while IFS=$'\t' read -r n o u; do
    [[ -n "$n" ]] && CONTRACT_HOSTS+=("$n|$u@${LAN_PREFIX:-}.$o")
  done <<<"$out"
  (( ${#CONTRACT_HOSTS[@]} > 0 )) || { CONTRACT_ERROR="it names no host"; return 1; }
}

# check_host_contract <name> <user@ip> — one check() per verdict the judge
# prints. Called directly, never in $(...), because check() appends to FAILURES.
# A probe that cannot be built, cannot reach the host or comes back incomplete
# is one failure naming the host: never a host with nothing wrong.
check_host_contract() {
  local name="$1" target="$2" script raw out verdict label evidence first
  script=$("$PY" "$HOST_CONTRACT" probe "$name" --contract "$HOST_CONTRACT_FILE" 2>&1) || {
    check "$name contract" disk_verdict fail "cannot build the probe: ${script#host_contract: }"
    return
  }
  raw=$(print -r -- "$script" | "${SSH[@]}" "$target" bash -s 2>&1)
  out=$(print -r -- "$raw" | "$PY" "$HOST_CONTRACT" judge "$name" --contract "$HOST_CONTRACT_FILE" 2>&1) || {
    first=$(print -r -- "$raw" | head -1)
    check "$name contract" disk_verdict fail "no complete answer from $target (${out#host_contract: }): ${first:0:120}"
    return
  }
  while IFS=$'\t' read -r verdict label evidence; do
    [[ -n "$label" ]] && check "$label" disk_verdict "$verdict" "$evidence"
  done <<<"$out"
}

# check_host_contracts — the section: every host in the contract, or one
# failure saying none was checked.
check_host_contracts() {
  local h
  if (( ${#CONTRACT_HOSTS[@]} == 0 )); then
    check "host contract" disk_verdict fail \
      "no host checked: ${HOST_CONTRACT_FILE:t} did not load (${CONTRACT_ERROR:-no reason given})"
    return
  fi
  for h in "${CONTRACT_HOSTS[@]}"; do
    check_host_contract "${h%%|*}" "${h#*|}"
  done
}

check_fleet_verify() {
  local f="${VERIFY_STATUS}"
  local line state detail age_h age_d

  [[ -s "$f" ]] || {
    echo "no status file at $f — the weekly verify has never completed a run"
    return 1
  }
  line=$(head -1 "$f")
  state="${line%% *}"
  detail="${line#* }"

  # GNU stat then BSD stat, and the verdict is whether the OUTPUT IS A NUMBER,
  # never the exit code. `stat -f %m FILE` on GNU does not fail cleanly: -f means
  # --file-system there, so it treats %m as a missing file, prints an error about
  # it, and still reports on FILE — a non-empty answer from a command that did
  # not do what was asked, which is this repo's whole bug class. Trusting `||`
  # here fed a filesystem description into an arithmetic expression.
  #
  # This script only runs on bb, so the GNU clause is dead in production. It
  # exists so tests/vm-verify-tests.sh can extract this function and run it on a
  # Linux CI runner; the alternative was excluding the suite from `make check`,
  # which means it runs when somebody remembers, and this check is too new for
  # that.
  local mtime
  mtime=$(stat -c %Y "$f" 2>/dev/null)
  [[ "$mtime" == <-> ]] || mtime=$(stat -f %m "$f" 2>/dev/null)
  [[ "$mtime" == <-> ]] || { echo "cannot read the mtime of $f"; return 1; }
  age_h=$(( ( $(date +%s) - mtime ) / 3600 ))
  age_d=$(( age_h / 24 ))

  if (( age_h > VERIFY_MAX_AGE_H )); then
    echo "stale — last run was ${age_d}d ago (recorded $state), the weekly job has stopped firing"
    return 1
  fi

  case "$state" in
    OK)   echo "$detail (${age_h}h ago)"; return 0 ;;
    FAIL) echo "last run FAILED — $detail (${age_h}h ago)"; return 1 ;;
    # Anything else is a truncated or hand-edited file. It must not read as OK:
    # an empty first word would otherwise fall through as "no news is good news",
    # which is the shape of failure this whole watchdog exists to remove.
    *)    echo "unreadable status file: ${line:0:80}"; return 1 ;;
  esac
}

# A FUNCTION, not a curl inline, for the same reason SSH is an array: tests
# override it and drive every upstream branch offline.
claude_upstream_latest() {
  curl -sf --max-time 15 "$CLAUDE_RELEASE_URL" 2>/dev/null | head -1 | tr -d '[:space:]'
}

check_claude_versions() {
  local host out ver
  local -a missing unreachable
  typeset -A seen

  for host in "${CLAUDE_HOSTS[@]}"; do
    out=$("${SSH[@]}" "leif@$host" 'zsh -lc "claude --version" 2>/dev/null' 2>/dev/null) || {
      unreachable+=("$host"); continue; }
    # Via an array, not ${${(f)out}[1]}: subscripting a SCALAR in zsh yields a
    # character, so that returned "2" for every host and the fleet reported as
    # aligned on a version that does not exist.
    local -a lines
    lines=(${(f)out})
    ver="${lines[1]%% *}"
    if [[ -z "$ver" ]]; then
      missing+=("$host")
    else
      seen[$ver]=$(( ${seen[$ver]:-0} + 1 ))
    fi
  done

  # Sorted so the line is stable between runs; an unstable line reads as change.
  local -a parts
  for ver in ${(ko)seen}; do parts+=("$ver x${seen[$ver]}"); done
  local summary="${(j:, :)parts}"

  if (( ${#missing[@]} > 0 )); then
    echo "claude not installed on ${(j:, :)missing}${summary:+ (fleet: $summary)}"
    return 1
  fi
  if (( ${#unreachable[@]} > 0 )); then
    echo "unreachable: ${(j:, :)unreachable}${summary:+ (fleet: $summary)}"
    return 1
  fi
  local -a sorted
  sorted=(${(k)seen})
  local newest oldest
  newest=$(print -l -- $sorted | sort -V | tail -1)
  oldest=$(print -l -- $sorted | sort -V | head -1)

  local nmaj nmin npat omaj omin opat
  IFS=. read -r nmaj nmin npat <<< "$newest"
  IFS=. read -r omaj omin opat <<< "$oldest"

  # A version that does not parse must never read as current. `claude --version`
  # returning a banner, an error, or an empty string would otherwise sort as
  # "oldest" and be silently compared as if it were a number.
  if [[ "$nmaj$nmin$npat$omaj$omin$opat" != <-> ]]; then
    echo "unparseable version in the fleet: $summary"
    return 1
  fi

  # --- how the fleet compares to ITSELF --------------------------------------
  #
  # One version is alignment. More than one is drift, which is tolerated up to
  # CLAUDE_MAX_DRIFT and a failure beyond it — the asymmetry the original check
  # lacked, which let a 14-release spread sit reported-but-ignored until a human
  # read the version strings on 2026-08-18.
  local spread_note
  if (( ${#parts[@]} == 1 )); then
    spread_note="aligned: $summary"
  else
    # Patch numbers reset on a minor bump, so 2.2.1 is not "233 behind" 2.1.234.
    # Comparing across minors would read a NEWER host as catastrophically stale.
    if [[ "$nmaj.$nmin" != "$omaj.$omin" ]]; then
      echo "drift beyond the bound: $summary — $oldest is a different minor from $newest"
      return 1
    fi

    local lag=$(( npat - opat ))
    if (( lag > CLAUDE_MAX_DRIFT )); then
      echo "drift beyond the bound: $summary — oldest is $lag releases behind $newest (max $CLAUDE_MAX_DRIFT)"
      return 1
    fi
    spread_note="drift: $summary (oldest $lag behind $newest, bound $CLAUDE_MAX_DRIFT)"
  fi

  # --- how the fleet compares to the RELEASE ---------------------------------
  #
  # Everything above is relative. A fleet that stops updating together satisfies
  # all of it — spread 0, "aligned" — while falling arbitrarily far behind, and
  # that is the state the estate was actually in on 2026-08-24. Anchored on the
  # OLDEST host, because the question this answers is "are our VMs current", and
  # one hand-updated host must not speak for the seven that are not.
  local upstream umaj umin upat
  upstream=$(claude_upstream_latest)
  if [[ -z "$upstream" ]]; then
    echo "cannot read the release manifest, so 'current' is unproven — $CLAUDE_RELEASE_URL ($spread_note)"
    return 1
  fi
  IFS=. read -r umaj umin upat <<< "$upstream"
  if [[ "$umaj$umin$upat" != <-> ]]; then
    echo "unparseable upstream version '${upstream:0:40}' ($spread_note)"
    return 1
  fi

  local upstream_note
  if [[ "$umaj.$umin" != "$omaj.$omin" ]]; then
    # Across a minor the patch numbers are not comparable. Behind by a whole
    # minor is stale by definition; ahead of the manifest is what a rolled-back
    # channel looks like, and is not a fault.
    if (( umaj > omaj || (umaj == omaj && umin > omin) )); then
      echo "the fleet is a whole minor behind: oldest $oldest, upstream $upstream ($spread_note)"
      return 1
    fi
    upstream_note="ahead of upstream $upstream"
  else
    local behind=$(( upat - opat ))
    if (( behind > CLAUDE_MAX_UPSTREAM_LAG )); then
      echo "the fleet has stopped updating: oldest $oldest is $behind releases behind upstream $upstream (max $CLAUDE_MAX_UPSTREAM_LAG) — $spread_note"
      return 1
    fi
    if (( behind <= 0 )); then
      upstream_note="current with upstream $upstream"
    else
      upstream_note="$behind behind upstream $upstream (bound $CLAUDE_MAX_UPSTREAM_LAG)"
    fi
  fi

  echo "$spread_note — $upstream_note"
  return 0
}

# --- the catch-up run --------------------------------------------------------
#
# launchd runs a missed StartCalendarInterval job when the Mac WAKES, and that
# is the whole reason these are launchd agents and not crontab lines. It does
# not when the Mac was powered OFF: bb was shut down from 2026-10-10 22:59 to
# 2026-10-11 10:16, the 06:40 run never happened, nothing ran it afterwards, and
# the day-old report was still inside Hermes's 30 h staleness bound — so the
# phone said nothing about a watchdog that had not run.
#
# no.justresults.estate-watchdog-catchup fires at load (login after a boot) and
# runs this script with --if-missed. A second agent rather than RunAtLoad on the
# daily one, because `launchctl kickstart` of the daily agent must ALWAYS run —
# it is the closing step of every fix — and one plist cannot tell launchd's two
# triggers apart.
#
# The slot is declared here and in the daily plist; tests/watchdog-catchup-tests.sh
# fails if they disagree, because a catch-up judging the wrong slot either never
# fires or fires on every boot.
SCHEDULE="${WATCHDOG_SCHEDULE:-06:40}"

# last_scheduled_slot <now> — epoch of the most recent SCHEDULE at or before now.
last_scheduled_slot() {
  zmodload zsh/datetime
  local now="$1" day slot
  strftime -s day '%Y-%m-%d' "$now"
  strftime -r -s slot '%Y-%m-%d %H:%M' "$day $SCHEDULE"
  if (( slot > now )); then
    # Yesterday's, found by DATE: twelve hours before today's slot is always
    # yesterday, where subtracting 86400 is an hour out twice a year.
    strftime -s day '%Y-%m-%d' $(( slot - 43200 ))
    strftime -r -s slot '%Y-%m-%d %H:%M' "$day $SCHEDULE"
  fi
  print -r -- "$slot"
}

# missed_scheduled_run <now> <last run, 0 for never> — true when the last slot
# has no run after it. A manual run after the slot counts: the question is
# whether the estate was looked at, not who asked.
missed_scheduled_run() {
  local slot
  slot=$(last_scheduled_slot "$1")
  (( $2 < slot ))
}

# At login the network may not be up yet, and a watchdog that runs then reports
# the whole estate unreachable and cannot push the report either. Bounded: when
# it runs out the caller runs anyway, and by then the failures are real ones.
wait_for_network() {
  local limit="${WATCHDOG_BOOT_WAIT:-300}" waited=0
  until "${SSH[@]}" "$VM225" true >/dev/null 2>&1; do
    (( waited >= limit )) && return 1
    sleep 10
    waited=$(( waited + 10 ))
  done
}

# --- checks ----------------------------------------------------------------

# --- disk fill and backup retention -------------------------------------------
#
# Oracle: a live read, every run (df on each VM; pvesh on pve). Written by the
# workloads and by vzdump, never by this script. Report-only: nothing here
# deletes, because a deleted backup cannot be brought back. Why it exists: on
# 2026-12-07 the backup share held 1.84T for 33 deleted VMIDs, built up over
# seven months, and vm-222's root had reached 93%, neither of them reported.

# check_aios_mirror — the newest dump in bb's aios mirror ($AIOS_MIRROR):
# present, non-empty, under 36 h. A missing directory is its own verdict: the
# mirror may sit on an external volume, and "no dump in the mirror" about an
# unmounted disk would send the reader to vm-229 for a fault that is on bb.
check_aios_mirror() {
  local listing newest mtime age
  [[ -d "$AIOS_MIRROR" ]] || {
    echo "mirror directory missing: $AIOS_MIRROR — is its volume mounted?"
    return 1
  }
  # The trailing slash descends through a symlinked mirror; find would not.
  # find's exit status, not its silence: a directory it may not list (its mode,
  # or macOS privacy refusing this agent an external volume) is not "no dump".
  listing=$(find "$AIOS_MIRROR/" -maxdepth 1 -name "aios-*.dump" 2>&1) || {
    echo "cannot read the mirror directory: $AIOS_MIRROR (${listing##*$'\n'}) — its mode, or macOS privacy for this agent"
    return 1
  }
  newest=$(print -r -- "$listing" | sort | tail -1)
  [[ -n "$newest" ]] || { echo "no dump in the mirror ($AIOS_MIRROR)"; return 1; }
  [[ -s "$newest" ]] || { echo "newest dump is empty: $newest"; return 1; }
  # GNU then BSD, judged on whether the answer is a number: see check_fleet_verify.
  # Dead on bb; it lets the suite run on the Linux CI runner.
  mtime=$(stat -c %Y "$newest" 2>/dev/null)
  [[ "$mtime" == <-> ]] || mtime=$(stat -f %m "$newest" 2>/dev/null)
  [[ "$mtime" == <-> ]] || { echo "cannot read the mtime of $newest"; return 1; }
  age=$(( ( $(date +%s) - mtime ) / 3600 ))
  (( age <= 36 )) || { echo "newest dump is ${age}h old: $newest"; return 1; }
  echo "${newest:t} ${age}h"
}

# check_root_fill <ip> — one VM's root, judged by disk_check.py: 80% a note,
# 90% a FAILURE. An unreachable host fails; it never reads as an empty disk.
check_root_fill() {
  local host="$1" out
  out=$("${SSH[@]}" "leif@$host" 'df -Pk /' 2>&1) || {
    echo "could not read df on $host: ${out:0:80}"; return 1; }
  print -r -- "$out" | "$PY" "$DISK_CHECK" df
}

# disk_verdict <verdict> <evidence> — turn one disk_check.py line back into
# check()'s exit-code contract. Anything but ok or note is a failure.
disk_verdict() {
  print -r -- "$2"
  case "$1" in
    ok) return 0 ;;
    note) return 75 ;;
    *) return 1 ;;
  esac
}

# check_pve_disk — one check() per finding disk_check.py prints: each storage
# pool, then backups of deleted and of excluded guests. Called directly from
# run_checks, never in $(...), because check() appends to FAILURES and a
# subshell would discard them; the loop reads a here-string for the same reason.
check_pve_disk() {
  local raw out verdict label evidence
  raw=$("${SSH[@]}" "$PVE_HOST" "$PVE_DISK_PROBE" 2>/dev/null) || {
    check "pve storage and backups" disk_verdict fail \
      "ssh to $PVE_HOST or pvesh failed (rc $?); run the probe by hand to see why"
    return
  }
  out=$(print -r -- "$raw" | "$PY" "$DISK_CHECK" pve) || {
    check "pve storage and backups" disk_verdict fail "unreadable answer: ${out:0:120}"
    return
  }
  while IFS=$'\t' read -r verdict label evidence; do
    check "$label" disk_verdict "$verdict" "$evidence"
  done <<< "$out"
}

run_checks() {
  print -r -- "## bb — scheduled agents"
  # estate-watchdog watches itself: its exit code now means "ran", so a non-zero
  # here is a genuine malfunction rather than a finding it reported.
  # tests/agent-coverage-tests.sh fails if a plist in scripts/ has no entry
  # here, so a scheduled job cannot be added unwatched. claude-update left this
  # list on 2026-09-25: each VM now updates itself from cron, and the upstream
  # lag bound in check_claude_versions is what watches that.
  for a in claude-insights aios-briefing aios-briefing-catchup aios-status-endpoint \
           vm-update aios-backup-pull estate-watchdog estate-watchdog-catchup vm-verify; do
    check "$a" check_agent "$a"
  done
  check "aios briefing" check_aios_briefing

  check "gh on bb" check_gh_current

  print -r -- ""
  print -r -- "## GitHub — CI gates"
  for r in "${CI_REPOS[@]}"; do
    check "ci: $r" check_ci "$r"
  done

  print -r -- ""
  print -r -- "## fleet — Claude Code"
  check "claude installed everywhere" check_claude_versions
  # The standard itself, not merely the binary. This is the only line in the
  # report that speaks for verify.yml's 37 assertions per host — the house
  # imports, the byte-identical mirror against the golden checkout, the hook end
  # to end, the shell standard, and the control-node ssh account.
  check "weekly fleet verify" check_fleet_verify

  print -r -- ""
  print -r -- "## fleet — disk and backups"
  # Every fleet VM's root, then pve's pools and backups. vm-229's own
  # "disk under 85%" left aios's section for this: one fact, one finding.
  for h in "${CLAUDE_HOSTS[@]}"; do
    check "root fill .${h##*.}" check_root_fill "$h"
  done
  check_pve_disk

  print -r -- ""
  print -r -- "## fleet — each host's contract (scripts/host_contract.json)"
  check_host_contracts

  print -r -- ""
  print -r -- "## vm-222 — trade-flow lake"
  # Totals AND the delta: the number that matters is what last night ADDED, not
  # what exists. Whether the nightly ran and succeeded is the contract's line
  # above (vm-222 tradeflow-lake-refresh), with the run's time and its error.
  check "bars in the lake" check_tradeflow_bars

  print -r -- ""
  print -r -- "## bb — the control node's .env"
  # Oracle: a live read of the file, every run. Written by a human, never by
  # this script. One fact, one finding. Every consumer has a tracked default,
  # so without this line a lost .env is a green run on the defaults.
  check "control-node .env" check_env_file
  # No tracked default can stand in for the prefix: without it every address
  # above is "<nothing>.NN", and this is the line that says why.
  check "LAN prefix" check_lan_prefix

  print -r -- ""
  print -r -- "## the standard — is it all on GitHub?"
  # GitHub is canonical, so the question is never "which machine is right", it
  # is "does any machine hold something GitHub has not got". Asked daily rather
  # than only at deploy time, because that is the rate at which it goes wrong.
  for h in ${(s:,:)STANDARD_HOSTS}; do
    check "no unpushed standard on $h" check_standard_pushed "$h"
    check "standard current on $h" check_standard_current "$h"
  done
  check "golden checkout in sync" check_golden_checkout

  print -r -- ""
  print -r -- "## justresults.no — analytics"
  check "plausible beacon reachable" check_analytics_beacon
  check "site still loads the beacon" check_analytics_wired
  if [[ -r "$PLAUSIBLE_TOKEN_FILE" ]]; then
    check "plausible stats" check_analytics_stats
  else
    # Stated, not skipped silently: an absent number must not look like a zero.
    print -r -- "  info  plausible stats — no API key at $PLAUSIBLE_TOKEN_FILE"
  fi

  print -r -- ""
  print -r -- "## bb — backup mirror"
  check "aios dump mirrored < 36h" check_aios_mirror

  print -r -- ""
  print -r -- "## vm-229 — aios"
  # Its five containers are vm-229's contract (scripts/host_contract.json). NOT
  # aios-caddy: it sits behind `profiles: [caddy]` in docker-compose.yml, so
  # `docker compose up` never starts it and its absence is correct; checking an
  # opt-in service is a permanent false alarm.
  check "aios /health" "${SSH[@]}" "$AIOS_HOST" \
    "test \"\$(curl -s --max-time 10 http://127.0.0.1:$AIOS_PORT/health)\" = '{\"status\":\"ok\"}'"
  check "backup ran and verified" "${SSH[@]}" "$AIOS_HOST" \
    'read -r ts state detail < ~/.aios-backup-status 2>/dev/null || { echo "no status file"; exit 1; }
     [ "$state" = OK ] || { echo "last backup $state: $detail"; exit 1; }
     age=$(( ( $(date +%s) - $(date -d "$ts" +%s) ) / 3600 ))
     [ "$age" -le 36 ] || { echo "last backup was ${age}h ago"; exit 1; }'
  # The only check here that asks whether an answer is CORRECT rather than
  # whether a service is UP. On 2026-08-11 the KH said "your knowledge hub has
  # nothing on this topic" about a corpus holding three matching articles --
  # HTTP 200, job status ok, six reported searches, no error anywhere. Liveness
  # checks cannot see a confident wrong answer; only a known question with a
  # known answer can.
  #
  # Three of three is healthy; below two alarms, which tolerates rank drift as
  # the corpus grows but not a retrieval failure. Verified to catch one: with
  # the query's OR restored to AND -- the exact defect -- it returns 0.
  #
  # Two gaps it does NOT close, deliberately. It cannot tell whether the agent
  # still CHOOSES to call the search tool (the other half of that day's
  # failure); that needs an LLM call and does not belong in a free daily sweep.
  # And it proves the data and index, not the Python path, which the repository
  # unit tests cover.
  check "kh retrieval canary" "${SSH[@]}" "$AIOS_HOST" \
    'n=$(docker exec -i aios-postgres psql -U aios -d aios -qtA -f - \
           < /home/leif/projects/aios/scripts/kh_canary.sql 2>&1) \
       || { echo "canary query failed: $(echo "$n" | head -1)"; exit 1; }
     case "$n" in ""|*[!0-9]*) echo "canary returned non-numeric: $(echo "$n" | head -1)"; exit 1 ;; esac
     [ "$n" -ge 2 ] || { echo "only $n of 3 known articles retrieved -- KH search has regressed"; exit 1; }'
  # The other half. The canary above proves the corpus can be searched; this
  # proves the agent DOES search it. On 2026-08-11 those came apart: asked to
  # "search my personal knowledge hub", AIOS ran 19s, reported six searches,
  # and touched the articles table zero times. A perfect corpus behind an agent
  # that never queries it is worth nothing, and reads like a working system.
  #
  # Asserts index counters either side of one real agent call rather than
  # reading the answer -- the same method that exposed the original defect, and
  # the only one immune to a fluent wrong answer. Costs one model call and ~47s
  # per day, which is why it is a separate script from the free SQL canary.
  check "kh routing canary" "${SSH[@]}" "$AIOS_HOST" \
    "CANARY_AIOS_URL=http://127.0.0.1:$AIOS_PORT/api/agent/query CANARY_METRICS_URL=http://127.0.0.1:$AIOS_PORT/metrics /home/leif/projects/aios/scripts/kh_routing_canary.sh"

  print -r -- ""
  print -r -- "## vm-225 — hermes"
  # hermes-gateway being active is vm-225's contract (scripts/host_contract.json).
  # The regression that took Telegram down: a restart silently repoints this.
  check "gateway HERMES_HOME is the real one" "${SSH[@]}" "$VM225" \
    'grep -q "HERMES_HOME=/home/leif/projects/hermes" ~/.config/systemd/user/hermes-gateway.service'
  check "hermes cron jobs present" check_hermes_cron_jobs
  # The 2026-08-11 outage: a gateway restart moved the process onto
  # hermes-agent-next/venv, which had no python-telegram-bot, so the adapter
  # never loaded. Every job still recorded last_status: ok -- they ran fine, the
  # delivery failed after. Jobs green and the phone silent is the worst shape a
  # failure can take here, because the estate watchdog itself is delivered this
  # way: the alarm and the thing it alarms about share a single point of failure.
  check "telegram connected" check_hermes_telegram
  # Deliveries since THIS gateway process started -- a restart is the remediation
  # boundary, so a fixed-and-restarted gateway stops alarming instead of nagging
  # for a day about an outage that is already over.
  check "no cron delivery errors" "${SSH[@]}" "$VM225" \
    'since=$(systemctl --user show hermes-gateway -p ExecMainStartTimestamp --value)
     n=$(journalctl --user -u hermes-gateway --since "$since" --no-pager 2>/dev/null | grep -c "delivery error")
     [ "$n" -eq 0 ] || { echo "$n delivery error(s) since the gateway started"; exit 1; }'
  # The news digest fetches with a script now, and its silence is legitimate:
  # empty stdout means "nothing new". That makes its worst failure invisible --
  # if Algolia changes its response shape, the parser yields nothing, and weeks
  # of silence read exactly like a slow news season. So assert the SHAPE the
  # parser depends on, not merely that the host answers 200.
  check "news digest sources parse" "${SSH[@]}" "$VM225" \
    'python3 -c "
import json, sys, urllib.parse, urllib.request
u = \"https://hn.algolia.com/api/v1/search?\" + urllib.parse.urlencode(
    {\"query\": \"AI\", \"tags\": \"story\", \"hitsPerPage\": 5})
with urllib.request.urlopen(u, timeout=20) as r:
    hits = json.load(r).get(\"hits\") or []
bad = [h for h in hits if not h.get(\"objectID\") or \"title\" not in h]
if not hits or bad:
    print(\"algolia response shape changed -- the digest will go quiet, not fail\")
    sys.exit(1)
"'
  # Proves the script itself ran, which no job status does: the state file is
  # rewritten on every run INCLUDING a silent one, so a stale file means the
  # script stopped executing rather than finding nothing. 66h, not 30h -- the
  # job is weekdays-only, so Monday morning is legitimately 61h after Friday.
  check "openrouter credit headroom" check_openrouter_credit
  check "news digest state is fresh" "${SSH[@]}" "$VM225" \
    'f=$HOME/.hermes/news-digest-seen.json
     [ -s "$f" ] || { echo "no state file -- the digest has never completed a run"; exit 1; }
     age=$(( ( $(date +%s) - $(stat -c %Y "$f") ) / 3600 ))
     [ "$age" -le 66 ] || { echo "state file is ${age}h old"; exit 1; }
     n=$(python3 -c "import json;print(len(json.load(open(\"$f\"))))" 2>/dev/null) || { echo "state file is unreadable"; exit 1; }
     [ "$n" -gt 0 ] || { echo "state file records no ids"; exit 1; }'
  # The "lesson history collects" and "learning drip keeps its recall" checks
  # lived here until 2026-08-16: they asserted that the Daily learning drip
  # (cron job d77296b45c30 on vm-225) still had its pre-run recall script wired
  # -- script=hermes_lesson_history.py, no_agent false, context_from pointed at
  # itself -- and that the collector actually recalled ten or more past lessons.
  # The drip was retired deliberately; the job and its cron/output directory are
  # both gone, so both checks now fail on a condition that is the intended state.
  # Left as a comment rather than deleted silently: they were added on 2026-08-11
  # for two real silent failures. A collector printing NOTHING makes the scheduler
  # skip the AI call entirely (scheduler.py:2481), so the drip stops existing
  # without failing; and losing the history still prints a valid "no previous
  # lessons" line, so the drip keeps working and quietly restarts the curriculum
  # from lesson 1, repeating months of material. Any future cron job that injects
  # script stdout into its prompt needs this pair back, pointed at its own id.
  #
  # The 51 lessons taught 2026-06-23 through 2026-08-09 are NOT lost with the
  # job: cron/output/d77296b45c30/ survives inside
  # /home/leif/hermes-state-backup-20260811-122657.tgz on vm-225. That tarball is
  # the only copy -- cron/ is untracked by the hermes repo.

  # The "infer (.31)" section lived here until 2026-08-14: two checks that curled
  # Ollama on VM 431 from vm-428 and asserted qwen3:8b was loaded. 431 was
  # decommissioned — aios now routes SUMMARIZE and CONTEXT_SCAN to OpenRouter, and
  # there is no self-hosted inference left to watch. Left as a comment rather than
  # deleted silently: the checks were added on 2026-08-11 for a real failure (the
  # laptop's Ollama slept with the machine and took every summarization path with
  # it), and if local inference ever returns, this is the check it needs.
}

# --- catch-up gate ----------------------------------------------------------
if (( IF_MISSED )); then
  zmodload -F zsh/stat b:zstat
  zmodload zsh/datetime
  catchup_stamp=$(date '+%Y-%m-%d %H:%M')
  last_run=0
  [[ -e "$REPORT" ]] && last_run=$(zstat +mtime "$REPORT")
  if ! missed_scheduled_run "$(date +%s)" "$last_run"; then
    print -r -- "[$catchup_stamp] catch-up: a run at $(strftime '%Y-%m-%d %H:%M' $last_run) covers the $SCHEDULE slot — nothing to do"
    exit 0
  fi
  if (( last_run > 0 )); then
    print -r -- "[$catchup_stamp] catch-up: the $SCHEDULE slot had no run (last: $(strftime '%Y-%m-%d %H:%M' $last_run)) — running now"
  else
    print -r -- "[$catchup_stamp] catch-up: no report has ever been written — running now"
  fi
  wait_for_network ||
    print -r -- "[$catchup_stamp] catch-up: no answer from $VM225 within ${WATCHDOG_BOOT_WAIT:-300}s — running anyway, the failures below are real"
fi

# --- the hosts -------------------------------------------------------------

# A failure here is reported by check_host_contracts, inside the run.
load_contract_hosts
if [[ -n "${WATCHDOG_CLAUDE_HOSTS:-}" ]]; then
  CLAUDE_HOSTS=(${=WATCHDOG_CLAUDE_HOSTS})
else
  for h in "${CONTRACT_HOSTS[@]}"; do CLAUDE_HOSTS+=("${${h#*|}#*@}"); done
fi

# --- report ----------------------------------------------------------------

# NOT body=$(run_checks): command substitution runs in a subshell, so FAILURES
# and CHECKS would be discarded and the summary would read "all clear" over a
# body full of failures. Observed on the first run. Redirecting a function call
# keeps it in this shell.
BODY_TMP=$(mktemp)
run_checks >"$BODY_TMP"
body=$(<"$BODY_TMP")
rm -f "$BODY_TMP"
failed=${#FAILURES[@]}
stamp=$(date '+%Y-%m-%d %H:%M')
now=$(date +%s)

load_findings   # what the previous run was already saying

{
  if (( failed > 0 )); then
    print -r -- "*Estate watchdog — ${failed} PROBLEM(S)*"
    print -r -- "$stamp · ${CHECKS} checks"
    print -r -- ""
    for f in "${FAILURES[@]}"; do
      render_finding "$f" "${FIRST_SEEN[$(finding_key "$f")]:-$now}" "$now"
    done
  else
    print -r -- "*Estate watchdog — all clear*"
    print -r -- "$stamp · ${CHECKS} checks, 0 problems"
  fi
  print -r -- ""
  print -r -- '```'
  print -r -- "$body"
  print -r -- '```'
} >"$REPORT"

# After the report is written, and only after a complete run. See save_findings.
save_findings "$now"

# ALWAYS push, even on a clean day. The decision of whether to speak belongs to
# the Hermes side, because absence must mean exactly one thing: the report did
# not arrive. If this script deleted the report on quiet days, "nothing to
# report" and "bb is dead" would be the same signal on the phone -- the very
# ambiguity this watchdog exists to remove.
if scp -o BatchMode=yes -o ConnectTimeout=20 "$REPORT" \
     "${VM225}:.hermes/estate-watchdog.md" >/dev/null 2>&1; then
  print -r -- "[$stamp] ${CHECKS} checks, ${failed} failure(s), report pushed"
  # Exit 0 even when checks failed. The exit code answers "did the watchdog
  # run", not "is the estate healthy" -- findings travel in the report. Exiting
  # non-zero on a finding would make this agent's own launchd record read as
  # broken, so the watchdog could never watch itself.
  exit 0
else
  print -r -- "[$stamp] WARN: ${CHECKS} checks, ${failed} failure(s), but the push to vm-225 failed"
  /usr/bin/osascript -e "display notification \"scp to vm-225 failed\" with title \"Estate watchdog\"" 2>/dev/null
  exit 1
fi
