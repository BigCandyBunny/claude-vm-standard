#!/bin/zsh
# Preflight — prove every credential this estate needs BEFORE the work starts.
#
# Claude Code's Bash tool is non-TTY, so a missing credential does not announce
# itself: an interactive login HANGS until the tool times out, and the timeout
# reads as "that command did not work" rather than "I cannot authenticate here".
# `guard.py interactive` refuses the login attempt; this is the other half —
# finding out a turn EARLIER, so the answer is a fix command in Leif's own
# terminal instead of a wasted round trip.
#
# Every check is non-interactive by construction. Nothing here ever prompts.
#
# Usage:
#   preflight.sh              # all groups
#   preflight.sh fleet github # only the named groups
#   Groups: proxmox fleet github deploy
#
# Exit status: 0 only if every check passed. Any FAIL exits 1 — a preflight that
# reports failures and exits 0 is the silent-success bug it exists to prevent.
#
# Author: Leif Naess

set -u

REPO_ROOT="${0:A:h}/.."
# The control node's .env, before any default below is taken. Order of
# precedence: PREFLIGHT_* (the tests) > .env > the tracked default.
. "${0:A:h}/load-env.sh"
load_env
GOLDEN_SRC="${PREFLIGHT_GOLDEN_SRC:-${GOLDEN_SRC:-$HOME/Claude-Workspace/sources/claude-config}}"
# The machines whose ~/.claude may hold standard work GitHub has not got — NOT
# "the canonical machine". GitHub is canonical; the deploy reads a read-only
# checkout of claude-config and never a live ~/.claude, so origin defines the
# standard by construction. This list is the places a change can hide before it
# gets there, and it is a list because the singleton was wrong: on 2026-08-16 it
# named bb-laptop while every edit was happening on bb, and preflight passed
# about a machine that had authored nothing in weeks.
#
# `localhost` means this machine, checked with plain git rather than ssh.
# Declared identically in deploy-claude-standard.yml and estate-watchdog.sh;
# tests/authoring-host-tests.sh fails if the three disagree.
AUTHOR_HOSTS="${PREFLIGHT_AUTHOR_HOSTS:-${GOLDEN_AUTHOR_HOSTS:-bb-laptop,localhost}}"
# Per-machine and therefore permanently dirty; see the watchdog for the full
# reasoning. Counting it would make preflight red for ever.
AUTHOR_EXEMPT="${PREFLIGHT_AUTHOR_EXEMPT:-settings.json}"
# A LITERAL tilde by default, expanded by whichever shell runs the probe — the
# homes differ across this estate (/Users/leifnaess here, /home/leif on the
# Linux hosts), and interpolating this one made the watchdog report "no checkout"
# about a machine that has one. Overridable so tests/preflight-negative-tests.sh
# can point it at a fixture, the same way PREFLIGHT_GOLDEN_SRC already does:
# without that, "a healthy run passes" could only be asserted against the live
# estate, and a test that depends on the estate being healthy is a test that
# goes red for reasons that are not its subject.
AUTHOR_HOME="${PREFLIGHT_AUTHOR_HOME:-~/.claude}"
MIN_HOSTS="${PREFLIGHT_MIN_HOSTS:-${FLEET_MIN_HOSTS:-5}}"
# The watchdog's host list. The proxmox group compares it with the inventory.
HOST_CONTRACT_FILE="${PREFLIGHT_HOST_CONTRACT_FILE:-${0:A:h}/host_contract.json}"
# Here, not in the function: inside a zsh function $0 is the function's name.
HOST_CONTRACT_PY="${0:A:h}/host_contract.py"

typeset -a SSH
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10)

typeset -a ROWS FAILURES WARNINGS
typeset -i CHECKS=0

# row <status> <label> <detail>
#
# The detail is flattened to one line: `gh auth status` and the host list are
# multi-line, and a table row that wraps stops being a table.
row() {
  local detail="${3//$'\n'/ }"
  ROWS+=("$(printf '%-6s %-38s %s' "$1" "$2" "${detail:0:58}")")
}

# check <label> <command...> — the command's exit status is the verdict, and its
# output is the detail. A crash is a FAIL, never a pass; see house/verification.md.
check() {
  local label="$1"; shift
  CHECKS=$((CHECKS + 1))
  local out
  if out=$("$@" 2>&1); then
    row "PASS" "$label" "$out"
  else
    FAILURES+=("$label")
    row "FAIL" "$label" "$out"
  fi
}

# fleet_hosts — "vm-420=<lan>.20 ..." for every host in claude_vms.
#
# One definition, two callers. The first cut inlined this twice and the copies
# would have drifted; worse, both were silenced by `2>/dev/null`, so a
# SyntaxError in the parser reported as "0 hosts — token or API down" and sent
# me to re-issue a Proxmox token that was never the problem. Errors are visible
# now, and the empty case is the caller's to judge.
#
# NOTE: only double quotes below. This is embedded in a single-quoted shell
# string, so an escaped quote reaches Python as a literal backslash.
fleet_hosts() {
  # The tests' stand-in for the inventory; never set on a real run.
  if [[ -n "${PREFLIGHT_FLEET_HOSTS:-}" ]]; then
    print -r -- "$PREFLIGHT_FLEET_HOSTS"; return
  fi
  (cd "$REPO_ROOT" && ansible-inventory --list 2>/dev/null) \
    | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
except Exception as exc:
    print("inventory parse failed: %s" % exc, file=sys.stderr)
    raise SystemExit(0)
hv = d.get("_meta", {}).get("hostvars", {})
for h in d.get("claude_vms", {}).get("hosts", []):
    print(h + "=" + str(hv.get(h, {}).get("ansible_host", "?")))'
}

# contract_matches_inventory <hosts> — the watchdog watches the hosts in
# host_contract.json, the deploy the hosts in the inventory. Two lists of one
# fleet drift, and the watchdog would then stop watching a host nobody removed.
contract_matches_inventory() {
  print -r -- "$1" | python3 "$HOST_CONTRACT_PY" inventory \
    --contract "$HOST_CONTRACT_FILE"
}

want() {
  (( $# )) || return 0
  [[ -z "${GROUPS_ARG}" ]] && return 0
  [[ " ${GROUPS_ARG} " == *" $1 "* ]]
}

GROUPS_ARG="${*:-}"

# --- env: the control node's own .env -------------------------------------
#
# Every value above has a tracked default, so a .env that is gone changes
# nothing visible: the run is green on the defaults and the file that names
# the authoring hosts is simply not read. This row is where that is said.
if want env; then
  check "control-node .env" check_env_file
  check "LAN prefix" check_lan_prefix
fi

# --- proxmox: the inventory itself ----------------------------------------
#
# No API token means an EMPTY fleet, and Ansible counts "no hosts matched" as
# success — the hazard that made monthly-update.sh refuse to run below 5 hosts.
# So the check is on the host COUNT, never merely on the command succeeding.
if want proxmox; then
  check "proxmox token present" test -r "$HOME/.config/pve-token"

  hosts=$(fleet_hosts)
  count=$(print -r -- "$hosts" | wc -w | tr -d ' ')

  CHECKS=$((CHECKS + 1))
  if (( count >= MIN_HOSTS )); then
    row "PASS" "inventory resolves ($count hosts)" "${hosts:0:60}"
    # Only on a resolved inventory: an empty one is the row above's finding.
    check "contract matches inventory" contract_matches_inventory "$hosts"
  else
    FAILURES+=("inventory resolves")
    row "FAIL" "inventory resolves ($count hosts)" "below floor of $MIN_HOSTS — token or API down"
  fi
fi

# --- fleet: ssh to every claude_vms host ----------------------------------
#
# Echoes the exact IP per the fleet-targeting rule, so the table doubles as the
# confirmation that the right machines are in scope.
if want fleet; then
  [[ -z "${hosts:-}" ]] && hosts=$(fleet_hosts)

  for entry in ${=hosts}; do
    check "ssh ${entry%%=*} (${entry#*=})" "${SSH[@]}" "leif@${entry#*=}" true
  done
fi

# --- github: the two independent credentials ------------------------------
#
# `gh auth status` proves the API token; it says NOTHING about the SSH key that
# `git push` actually uses. They fail independently, so both are checked.
if want github; then
  check "gh api token" gh auth status
  check "github ssh key (git remote)" git -C "$GOLDEN_SRC" ls-remote --exit-code origin HEAD
fi

# --- deploy: the preconditions deploy-claude-standard.yml will assert ------
#
# Same assertions the playbook makes, run cheaply up front so a doomed deploy is
# known now rather than after the fleet is half-touched.
if want deploy; then
  check "golden checkout present" test -r "$GOLDEN_SRC/CLAUDE.md"
  # `test -z "$(git status --porcelain)"` PASSES on a missing repo: git fails,
  # stdout is empty, and empty reads as clean. Caught by the negative test on
  # 2026-08-11. Git's exit status has to be honoured before its output means
  # anything — see house/verification.md §2.
  check "golden checkout clean" bash -c \
    "o=\$(git -C '$GOLDEN_SRC' status --porcelain) || exit 1; test -z \"\$o\""
  check "golden checkout current" bash -c \
    "git -C '$GOLDEN_SRC' fetch -q origin && \
     test \"\$(git -C '$GOLDEN_SRC' rev-parse HEAD)\" = \"\$(git -C '$GOLDEN_SRC' rev-parse @{u})\""
  # The deploy's mirrors (`delete: true`) only REPORT a removal if rsync applies
  # --out-format to deletions, which is what ansible.posix.synchronize counts.
  # macOS's openrsync does not: on 2026-10-23 the check run said `ok` for
  # vm-222's skills while 15 skill dirs were about to go, so a removal-only
  # deploy reads changed=0. Asked of the binary the deploy pins
  # (`ansible_rsync_path` in deploy-claude-standard.yml; the default below is
  # the same path, and preflight-negative-tests.sh fails if they differ), by
  # making it delete one file in a dry run. Judged line by line, so a prefix on
  # one line and a bare deletion on another cannot add up to a pass.
  check "rsync reports removals" bash -c '
    s=$(mktemp -d); d=$(mktemp -d); trap "rm -rf \"$s\" \"$d\"" EXIT
    touch "$d/extra"
    out=$("$0" -r --dry-run --delete-after --out-format="<<CHANGED>>%i %n%L" "$s/" "$d/" 2>&1) || exit 1
    grep -qE "^<<CHANGED>>\*deleting +extra$" <<<"$out" && exit 0
    echo "$0 deletes without reporting it: $out"; exit 1' "${PREFLIGHT_RSYNC:-/opt/homebrew/bin/rsync}"
  # Only the AHEAD direction can hurt: the VMs would get an older standard than
  # the machine that authored it. Behind is harmless — origin already has more.
  # Untracked files count, which is the half a commit-count misses: on the day
  # this became a list, bb held 2098 lines of skills in no commit at all.
  author_probe='cd '"$AUTHOR_HOME"' && git fetch -q origin &&
    test "$(git rev-list --count @{u}..HEAD)" -eq 0 -a \
         "$(git status --porcelain -- . ":(exclude)'"$AUTHOR_EXEMPT"'" | wc -l | tr -d " ")" -eq 0'

  for h in ${(s:,:)AUTHOR_HOSTS}; do
    if [[ "$h" == "localhost" ]]; then
      # This machine, without a round trip through its own sshd — which is what
      # lets the control node be checked at all when work happens on it too.
      check "no unpushed standard here (localhost)" /bin/sh -c "$author_probe"
    else
      # Unreachable is a WARN, not a FAIL (2026-09-25): a closed laptop held
      # every deploy red for days. The deploy warns and continues on it too,
      # and the daily watchdog records it as a note (a FAIL until 2026-10-11).
      # Reachable-and-dirty is still a FAIL.
      CHECKS=$((CHECKS + 1))
      if out=$("${SSH[@]}" "$h" true 2>&1); then
        row "PASS" "authoring host reachable ($h)" "$out"
        check "no unpushed standard on $h" "${SSH[@]}" "$h" "$author_probe"
      else
        WARNINGS+=("$h")
        row "WARN" "authoring host reachable ($h)" "not checked: $out"
      fi
    fi
  done
fi

# --- the table ------------------------------------------------------------
print -r -- ""
print -r -- "PREFLIGHT  ($CHECKS checks)"
print -r -- "------------------------------------------------------------------"
for r in "${ROWS[@]}"; do print -r -- "$r"; done
print -r -- "------------------------------------------------------------------"

if (( ${#FAILURES} )); then
  print -r -- "FAILED: ${#FAILURES} of $CHECKS"
  print -r -- ""
  print -r -- "Fix in your own terminal, then re-run — do not let the agent try these:"
  for f in "${FAILURES[@]}"; do
    case "$f" in
      "gh api token")        print -r -- "  gh auth login" ;;
      "control-node .env")   print -r -- "  cp -n $(env_example_path) $(env_file_path)   # then make the two key lists agree" ;;
      "LAN prefix")          print -r -- "  printf '<first three octets>\\n' > $(lan_prefix_file) && chmod 600 $(lan_prefix_file)" ;;
      "proxmox token present") print -r -- "  # restore ~/.config/pve-token (Proxmox API token)" ;;
      "contract matches inventory") print -r -- "  # make ansible/scripts/host_contract.json name the hosts: ansible-inventory --graph claude_vms" ;;
      "inventory resolves")  print -r -- "  export PROXMOX_VE_API_TOKEN=... # or restore ~/.config/pve-token" ;;
      "github ssh key"*)     print -r -- "  ssh-add ~/.ssh/id_ed25519 && ssh -T git@github.com" ;;
      "golden checkout clean") print -r -- "  git -C $GOLDEN_SRC status" ;;
      "golden checkout current") print -r -- "  git -C $GOLDEN_SRC pull --ff-only" ;;
      "rsync reports removals") print -r -- "  brew install rsync   # GNU rsync at /opt/homebrew/bin/rsync, the path the deploy pins" ;;
      "no unpushed standard here"*) print -r -- "  git -C ~/.claude status   # commit and push, or it exists nowhere else" ;;
      "no unpushed standard on "*)  print -r -- "  ssh ${f##* on } 'cd ~/.claude && git status'" ;;
      ssh\ *)                print -r -- "  ssh-add ~/.ssh/id_ed25519   # then: $f" ;;
      *)                     print -r -- "  # $f" ;;
    esac
  done
  exit 1
fi

if (( ${#WARNINGS} )); then
  print -r -- "PASS with ${#WARNINGS} warning(s) — not checked: ${(j:, :)WARNINGS}. Safe to proceed."
  exit 0
fi
print -r -- "ALL PASS — safe to proceed."
exit 0
