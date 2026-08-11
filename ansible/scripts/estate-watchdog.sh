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

VM428="${WATCHDOG_VM428:-leif@192.0.2.28}"
VM225="${WATCHDOG_VM225:-leif@192.0.2.25}"
INFER="${WATCHDOG_INFER:-192.0.2.31}"
REPORT="${WATCHDOG_REPORT:-$HOME/.estate-watchdog-report.md}"
HEARTBEAT_DOW="${WATCHDOG_HEARTBEAT_DOW:-1}"   # 1 = Monday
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
  local out
  if out=$("$@" 2>&1); then
    print -r -- "  ok    $label"
  else
    FAILURES+=("$label — ${out:-(no output)}")
    print -r -- "  FAIL  $label — ${out:-(no output)}"
  fi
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
    *) echo "last exit code $rc"; return 1 ;;
  esac
}

# --- checks ----------------------------------------------------------------

run_checks() {
  print -r -- "## bb — scheduled agents"
  # estate-watchdog watches itself: its exit code now means "ran", so a non-zero
  # here is a genuine malfunction rather than a finding it reported.
  for a in claude-insights aios-briefing aios-status-endpoint vm-update \
           aios-backup-pull estate-watchdog; do
    check "$a" check_agent "$a"
  done

  print -r -- ""
  print -r -- "## bb — backup mirror"
  check "aios dump mirrored < 36h" bash -c '
    newest=$(find "$HOME/backups/aios-vm428" -maxdepth 1 -name "aios-*.dump" 2>/dev/null | sort | tail -1)
    [ -n "$newest" ] || { echo "no dump in the mirror"; exit 1; }
    [ -s "$newest" ] || { echo "newest dump is empty"; exit 1; }
    age=$(( ( $(date +%s) - $(stat -f %m "$newest") ) / 3600 ))
    [ "$age" -le 36 ] || { echo "newest dump is ${age}h old"; exit 1; }
    echo "$(basename "$newest") ${age}h"'

  print -r -- ""
  print -r -- "## vm-428 — aios"
  # NOT aios-caddy: it sits behind `profiles: [caddy]` in docker-compose.yml,
  # so `docker compose up` never starts it and its absence is correct. The
  # container that used to linger here was a stale object from a one-off
  # --profile run on 2026-04-08 that failed to bind 443 (tailscaled already
  # holds it on the tailnet address) and never ran again. Checking an opt-in
  # service is a permanent false alarm, which is how real alerts get ignored.
  for c in aios-app aios-postgres aios-redis aios-celery-worker aios-celery-beat; do
    check "$c running" "${SSH[@]}" "$VM428" \
      "test \"\$(docker inspect -f '{{.State.Running}}' $c 2>/dev/null)\" = true || { docker inspect -f '{{.State.Status}}: {{.State.Error}}' $c 2>/dev/null | head -c 120; exit 1; }"
  done
  check "aios /health" "${SSH[@]}" "$VM428" \
    'test "$(curl -s --max-time 10 http://127.0.0.1:8000/health)" = "{\"status\":\"ok\"}"'
  check "backup ran and verified" "${SSH[@]}" "$VM428" \
    'read -r ts state detail < ~/.aios-backup-status 2>/dev/null || { echo "no status file"; exit 1; }
     [ "$state" = OK ] || { echo "last backup $state: $detail"; exit 1; }
     age=$(( ( $(date +%s) - $(date -d "$ts" +%s) ) / 3600 ))
     [ "$age" -le 36 ] || { echo "last backup was ${age}h ago"; exit 1; }'
  check "disk under 85%" "${SSH[@]}" "$VM428" \
    'u=$(df -P / | awk "NR==2{print \$5}" | tr -d "%"); [ "$u" -lt 85 ] || { echo "root at ${u}%"; exit 1; }'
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
  check "kh retrieval canary" "${SSH[@]}" "$VM428" \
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
  check "kh routing canary" "${SSH[@]}" "$VM428" \
    '/home/leif/projects/aios/scripts/kh_routing_canary.sh'

  print -r -- ""
  print -r -- "## vm-225 — hermes"
  check "gateway active" "${SSH[@]}" "$VM225" 'systemctl --user is-active hermes-gateway >/dev/null'
  # The regression that took Telegram down: a restart silently repoints this.
  check "gateway HERMES_HOME is the real one" "${SSH[@]}" "$VM225" \
    'grep -q "HERMES_HOME=/home/leif/projects/hermes" ~/.config/systemd/user/hermes-gateway.service'
  check "all 4 cron jobs present" "${SSH[@]}" "$VM225" \
    'export HERMES_HOME=/home/leif/projects/hermes
     n=$(~/.local/bin/hermes cron list 2>/dev/null | grep -c "Name:")
     [ "$n" -ge 4 ] || { echo "only $n job(s) in the gateway store"; exit 1; }'
  # The 2026-08-11 outage: a gateway restart moved the process onto
  # hermes-agent-next/venv, which had no python-telegram-bot, so the adapter
  # never loaded. Every job still recorded last_status: ok -- they ran fine, the
  # delivery failed after. Jobs green and the phone silent is the worst shape a
  # failure can take here, because the estate watchdog itself is delivered this
  # way: the alarm and the thing it alarms about share a single point of failure.
  # Asserting the interpreter can import telegram is the cheap direct check;
  # the log line catches the case where the import works but the adapter still
  # failed to construct (bad token, network).
  check "telegram adapter loaded" "${SSH[@]}" "$VM225" \
    'py=$(sed -n "s/^ExecStart=\([^ ]*\).*/\1/p" ~/.config/systemd/user/hermes-gateway.service)
     [ -x "$py" ] || { echo "cannot resolve gateway interpreter from the unit"; exit 1; }
     "$py" -c "import telegram" 2>/dev/null || { echo "gateway python cannot import telegram"; exit 1; }
     since=$(systemctl --user show hermes-gateway -p ExecMainStartTimestamp --value)
     journalctl --user -u hermes-gateway --since "$since" --no-pager 2>/dev/null \
       | grep -q "adapter creation failed" && { echo "gateway came up with no telegram adapter"; exit 1; }
     exit 0'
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
  check "news digest state is fresh" "${SSH[@]}" "$VM225" \
    'f=$HOME/.hermes/news-digest-seen.json
     [ -s "$f" ] || { echo "no state file -- the digest has never completed a run"; exit 1; }
     age=$(( ( $(date +%s) - $(stat -c %Y "$f") ) / 3600 ))
     [ "$age" -le 66 ] || { echo "state file is ${age}h old"; exit 1; }
     n=$(python3 -c "import json;print(len(json.load(open(\"$f\"))))" 2>/dev/null) || { echo "state file is unreadable"; exit 1; }
     [ "$n" -gt 0 ] || { echo "state file records no ids"; exit 1; }'
  # The learning drip's recall is a pre-run script whose stdout is injected into
  # the prompt. Two ways that fails without anything looking wrong:
  #   printing NOTHING makes the scheduler skip the AI call entirely
  #     (scheduler.py:2481) -- the drip does not fail, it just stops existing.
  #   losing the history (moved output dir, renamed job) still prints a valid
  #     "no previous lessons" line, so the drip keeps working and quietly
  #     restarts the curriculum from lesson 1, repeating months of material.
  # Run it exactly as Hermes does -- the gateway's own interpreter, since a .py
  # cron script runs under sys.executable and its shebang is ignored.
  check "lesson history collects" "${SSH[@]}" "$VM225" \
    'py=$(sed -n "s/^ExecStart=\([^ ]*\).*/\1/p" ~/.config/systemd/user/hermes-gateway.service)
     out=$(HERMES_HOME=/home/leif/projects/hermes "$py" /home/leif/projects/hermes/scripts/hermes_lesson_history.py 2>&1) \
       || { echo "collector failed: $(echo "$out" | head -1)"; exit 1; }
     [ -n "$out" ] || { echo "collector printed nothing -- the drip will be skipped entirely"; exit 1; }
     n=$(printf "%s" "$out" | sed -n "s/^Lessons already taught (\([0-9]*\) of.*/\1/p")
     [ -n "$n" ] && [ "$n" -ge 10 ] || { echo "only ${n:-0} lesson(s) recalled -- curriculum memory lost"; exit 1; }'
  # A `hermes cron edit` only changes what it is passed, so recall is dropped by
  # omission rather than by error. Asserting the wiring catches the edit; the
  # check above catches the data.
  check "learning drip keeps its recall" "${SSH[@]}" "$VM225" \
    'python3 -c "
import json, sys
jobs = [x for x in json.load(open(\"/home/leif/projects/hermes/cron/jobs.json\"))[\"jobs\"]
        if x[\"id\"] == \"d77296b45c30\"]
if not jobs:
    print(\"the learning drip job is gone\"); sys.exit(1)
j = jobs[0]; problems = []
if j.get(\"script\") != \"hermes_lesson_history.py\":
    problems.append(\"script=%r\" % j.get(\"script\"))
if j.get(\"no_agent\"):
    problems.append(\"no_agent=True -- script output would be DELIVERED, not injected\")
if j.get(\"context_from\") != [\"d77296b45c30\"]:
    problems.append(\"context_from=%r\" % j.get(\"context_from\"))
if problems:
    print(\"; \".join(problems)); sys.exit(1)
"'

  print -r -- ""
  print -r -- "## infer (.31) — the aios LLM dependency"
  # Moved off the laptop on 2026-08-11. The old check pointed at .16, whose
  # Ollama slept with the machine; every aios summarization path went with it.
  # VM 431 is always-on, so a failure here is now a real fault rather than the
  # laptop being shut — which is the whole point of having moved it.
  check "ollama reachable from vm-428" "${SSH[@]}" "$VM428" \
    'curl -sf --max-time 10 http://'"$INFER"':11434/api/tags >/dev/null'
  # Reachability is not enough: an Ollama with no model answers /api/tags with an
  # empty list and looks healthy while every summarization fails. Assert the model.
  check "qwen3:8b present on infer" "${SSH[@]}" "$VM428" \
    'curl -sf --max-time 10 http://'"$INFER"':11434/api/tags | grep -q "qwen3:8b"'
}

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

{
  if (( failed > 0 )); then
    print -r -- "*Estate watchdog — ${failed} PROBLEM(S)*"
    print -r -- "$stamp · ${CHECKS} checks"
    print -r -- ""
    for f in "${FAILURES[@]}"; do print -r -- "• $f"; done
  else
    print -r -- "*Estate watchdog — all clear*"
    print -r -- "$stamp · ${CHECKS} checks, 0 problems"
  fi
  print -r -- ""
  print -r -- '```'
  print -r -- "$body"
  print -r -- '```'
} >"$REPORT"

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
