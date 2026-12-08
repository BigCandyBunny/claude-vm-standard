#!/usr/bin/env bash
# Negative tests for preflight.sh.
#
# A preflight that cannot fail is decoration — worse than nothing, because it
# reads like evidence. Each case below breaks exactly one precondition and
# asserts preflight.sh catches it, exits non-zero, and says why.
#
# These run preflight.sh itself, steered through its environment overrides
# (PREFLIGHT_GOLDEN_SRC / PREFLIGHT_AUTHOR_HOST / PREFLIGHT_MIN_HOSTS), not a
# copy of its logic — so the tests cannot drift from the script they test.
#
# Case 3 is the one that found a real bug on 2026-08-11: `golden checkout clean`
# was written as `test -z "$(git status --porcelain)"`, which PASSES on a
# missing repo because git fails, stdout is empty, and empty reads as clean.
# True by construction — house/verification.md §2. Keep this case.
#
# Only the offline groups run here (deploy, proxmox). The `fleet` and `github`
# groups need the live estate and real credentials; asserting them would make
# this suite fail on a laptop with no tunnel, which is how a test suite gets
# muted. Their failure paths are the same `check()` helper these cases exercise.
#
# The passing cases are driven against FIXTURES — a temp golden checkout with
# its own bare origin, and a temp ~/.claude reached through PREFLIGHT_AUTHOR_HOME.
# That is what lets this suite live in `make check` and run on a CI runner with
# no fleet, no credentials and no ssh. Until 2026-08-16 it was wired into no
# target at all and ran nowhere; the day it was wired in, two of its eight cases
# were already broken — one by a rename it had never noticed, and one that
# asserted "a healthy estate passes" against the LIVE estate, which had a real
# finding in it at the time. A test that depends on the estate being healthy
# goes red for reasons that are not its subject.
#
# Usage: ansible/tests/preflight-negative-tests.sh
set -uo pipefail

# bb has a real .env at the repo root and exports its keys from ~/.zshenv. A
# fixture run must see neither, or it passes or fails on the control node's
# values instead of its own.
export CLAUDE_VM_ENV_FILE=/dev/null
unset GOLDEN_AUTHOR_HOSTS FLEET_MIN_HOSTS GOLDEN_SRC

cd "$(dirname "$0")/.." || exit 1
PREFLIGHT="./scripts/preflight.sh"
PASS=0
FAIL=0

if [ ! -x "$PREFLIGHT" ]; then
  printf 'FAIL  preflight.sh is not executable at %s\n' "$PREFLIGHT"
  exit 1
fi

# run_case <name> <expected substring> <expected rc> <groups> -- <env...>
#
# Asserts BOTH the exit status and the reason. Exit status alone would pass a
# script that failed for an unrelated cause, which is how a negative test starts
# lying about what it proves.
#
# `groups` is not optional, and that is deliberate: the first cut of this suite
# omitted it, so all eight cases ran every group and SSHed the whole fleet eight
# times over. A suite that slow, and that dependent on the estate being up, is
# one somebody stops running.
run_case() {
  local name="$1" expect="$2" want_rc="$3" groups="$4"; shift 4
  [ "${1:-}" = "--" ] && shift
  local out rc
  # shellcheck disable=SC2086  # $groups is a deliberate word-split list
  out=$(env "$@" "$PREFLIGHT" $groups 2>&1)
  rc=$?

  if [ "$rc" -ne "$want_rc" ]; then
    printf 'FAIL  %s\n      expected rc=%s, got rc=%s\n' "$name" "$want_rc" "$rc"
    FAIL=$((FAIL + 1))
    return
  fi
  if ! printf '%s' "$out" | grep -qF "$expect"; then
    printf 'FAIL  %s\n      rc was right but the reason was missing: %s\n' "$name" "$expect"
    FAIL=$((FAIL + 1))
    return
  fi
  printf 'ok    %s\n' "$name"
  PASS=$((PASS + 1))
}

# 1 — a missing golden checkout is caught, and exits non-zero.
run_case "missing golden checkout fails" \
  "FAIL   golden checkout present" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 2 — and it is reported as a FAILED count, not a quiet row.
run_case "missing checkout reports a failure count" \
  "FAILED:" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 3 — THE REGRESSION. `clean` must not pass on a repo that is not there.
run_case "clean check does not pass a missing repo" \
  "FAIL   golden checkout clean" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 4 — nor may `current`, for the same reason.
run_case "current check does not pass a missing repo" \
  "FAIL   golden checkout current" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# 6 — the inventory floor fires on count, not on the command succeeding. This is
#     the empty-inventory hazard: `no hosts matched` exits 0 and patches nothing.
run_case "inventory floor fires on host count" \
  "below floor of 99" 1 proxmox \
  -- PREFLIGHT_MIN_HOSTS=99

# 7 — a fix hint is printed for the failure, so the FAIL is actionable in Leif's
#     own terminal rather than an invitation to try an interactive login.
run_case "a failure prints a fix command" \
  "Fix in your own terminal" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC=/nonexistent-preflight-fixture

# --- fixtures for the passing cases ----------------------------------------
#
# A golden checkout that is present, clean and current, and an author checkout
# to match — both real git repos with a real bare origin, because a fake origin
# would only prove the fake. `git fetch` against a local path needs no network.
FIXTURES=$(mktemp -d)
trap 'rm -rf "$FIXTURES"' EXIT

make_repo() {  # make_repo <name>
  git init -q --bare "$FIXTURES/$1.git"
  git init -q "$FIXTURES/$1"
  git -C "$FIXTURES/$1" config user.email t@t
  git -C "$FIXTURES/$1" config user.name t
  printf 'the standard\n' >"$FIXTURES/$1/CLAUDE.md"
  printf '{}\n'           >"$FIXTURES/$1/settings.json"
  git -C "$FIXTURES/$1" add -A
  git -C "$FIXTURES/$1" commit -qm base
  git -C "$FIXTURES/$1" remote add origin "$FIXTURES/$1.git"
  git -C "$FIXTURES/$1" push -q -u origin HEAD:master
}
make_repo golden
make_repo author

# The control node's rsync, as fixtures: the deploy's removals are only reported
# if rsync applies --out-format to deletions. GNU rsync does
# (`<<CHANGED>>*deleting   extra`, captured on vm-222's 3.2.7); macOS's
# openrsync prints a bare `*deleting extra` (captured on bb, 2026-10-23), which
# ansible.posix.synchronize cannot count. Every passing case gets the GNU shape,
# so this suite judges preflight, not whichever rsync the runner has.
stub_rsync() {  # stub_rsync <name> <body>
  printf '#!/bin/sh\n%s\n' "$2" >"$FIXTURES/$1"; chmod +x "$FIXTURES/$1"
}
stub_rsync rsync-gnu       "echo '<<CHANGED>>*deleting   extra'"
stub_rsync rsync-openrsync "echo '*deleting extra'"
stub_rsync rsync-broken    "exit 3"
# The prefix on one line and the bare deletion on another must not add up to a
# pass (adversary, 2026-10-23): judged line by line.
stub_rsync rsync-crossline "echo '<<CHANGED>>cd+++++++++ ./'; echo '*deleting extra'"
export PREFLIGHT_RSYNC="$FIXTURES/rsync-gnu"

# 8 — and a healthy set of preconditions still passes, so the cases above prove
#     the checks fire rather than that the script is simply broken.
run_case "a healthy deploy group passes" \
  "ALL PASS" 0 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"

# 9 — the case that only started existing when the singleton became a list:
#     work sitting on a machine origin has never seen. Untracked, because that is
#     the half a commit count cannot see — and the half that was true on bb,
#     which held 2098 lines of skills in no commit at all.
mkdir -p "$FIXTURES/author/skills/graphify"
printf 'a whole skill\n' >"$FIXTURES/author/skills/graphify/SKILL.md"
run_case "untracked work on an author machine fails" \
  "FAIL   no unpushed standard here" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"
rm -rf "$FIXTURES/author/skills"

# 10 — and settings.json is exempt, on every machine. It holds per-machine
#      choices the deploy deliberately never ships, so it is dirty forever by
#      design, and counting it would make preflight permanently red — which is
#      how a guard gets muted. The exemption is one path, not a mood: case 9
#      proves real work beside it still fails.
printf '{"effortLevel":"high"}\n' >"$FIXTURES/author/settings.json"
run_case "a locally modified settings.json still passes" \
  "ALL PASS" 0 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"

# 11 — an unreachable authoring host is a WARN, not a FAIL (2026-09-25). A
#      closed laptop (bb-laptop, .16) held every deploy red for days while it
#      could hold nothing: the deploy playbook already warns and continues on an
#      unreachable author host, and the daily watchdog still fails on it, so the
#      machine stays covered. What preflight must not do is let a reachable
#      host with unpushed work through -- cases 9 and 12 hold that.
run_case "unreachable authoring host warns and does not block" \
  "WARN   authoring host reachable (no-such-host.invalid)" 0 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=no-such-host.invalid,localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"

# 12 — the warning must not swallow a real finding on another author host.
mkdir -p "$FIXTURES/author/skills/graphify"
printf 'a whole skill\n' >"$FIXTURES/author/skills/graphify/SKILL.md"
run_case "a warned host does not hide unpushed work elsewhere" \
  "FAIL   no unpushed standard here" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=no-such-host.invalid,localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author"
rm -rf "$FIXTURES/author/skills"

# 13 — an rsync that deletes without saying so. On 2026-10-23 the deploy's
#      check run reported the skills mirror `ok` on vm-222 while 15 skill dirs
#      and synced/ were about to be deleted, and a removal-only deploy reports
#      changed=0. The deletions happen; the report is what lies.
run_case "an rsync that cannot report a removal fails" \
  "FAIL   rsync reports removals" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author" \
     PREFLIGHT_RSYNC="$FIXTURES/rsync-openrsync"

# 14 — an rsync that cannot run has not answered, so it cannot pass either.
run_case "an rsync that errors fails" \
  "FAIL   rsync reports removals" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author" \
     PREFLIGHT_RSYNC="$FIXTURES/rsync-broken"
run_case "a missing rsync fails" \
  "FAIL   rsync reports removals" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author" \
     PREFLIGHT_RSYNC=/nonexistent-rsync

run_case "a prefix on another line is not a reported removal" \
  "FAIL   rsync reports removals" 1 deploy \
  -- PREFLIGHT_GOLDEN_SRC="$FIXTURES/golden" \
     PREFLIGHT_AUTHOR_HOSTS=localhost \
     PREFLIGHT_AUTHOR_HOME="$FIXTURES/author" \
     PREFLIGHT_RSYNC="$FIXTURES/rsync-crossline"

# 15 — preflight must ask the rsync the deploy RUNS. synchronize resolves
#      `ansible_rsync_path`, else `rsync` on the PATH of ansible-playbook; a
#      PATH with /usr/bin first (vm-verify.sh, monthly-update.sh build one)
#      selects openrsync. So the deploy pins the binary and preflight's default
#      is that same path -- one value, two files, asserted here.
dep_rsync=$(sed -n 's/^ *ansible_rsync_path: *\([^ #]*\).*/\1/p' deploy-claude-standard.yml | head -1)
pre_rsync=$(sed -n 's/.*PREFLIGHT_RSYNC:-\([^}]*\)}.*/\1/p' scripts/preflight.sh | head -1)
if [ -n "$dep_rsync" ] && [ "$dep_rsync" = "$pre_rsync" ]; then
  printf 'ok    the deploy pins rsync, and preflight probes the same binary (%s)\n' "$dep_rsync"
  PASS=$((PASS + 1))
else
  printf 'FAIL  deploy ansible_rsync_path=%s, preflight default=%s\n' "${dep_rsync:-?}" "${pre_rsync:-?}"
  FAIL=$((FAIL + 1))
fi

# The watchdog's host list is host_contract.json; the deploy's is the Proxmox
# inventory. Two lists of one fleet drift unless something compares them, so
# preflight does. PREFLIGHT_FLEET_HOSTS stands in for the inventory here.
contract=$(mktemp)
cat > "$contract" <<'JSON'
{"hosts": {"vm-222": {"octet": 22, "user": "leif", "ports": [4002]},
           "vm-428": {"octet": 28, "user": "leif", "reason": "dev host"}}}
JSON
# The proxmox group also wants ~/.config/pve-token, which bb has and a CI runner
# does not, so the passing case brings its own home.
tokenhome=$(mktemp -d)
mkdir -p "$tokenhome/.config" && : > "$tokenhome/.config/pve-token"
run_case "a contract that matches the inventory passes" \
  "PASS   contract matches inventory" 0 proxmox \
  -- HOME="$tokenhome" PREFLIGHT_MIN_HOSTS=1 PREFLIGHT_HOST_CONTRACT_FILE="$contract" \
     PREFLIGHT_FLEET_HOSTS="vm-222=192.0.2.22 vm-428=192.0.2.28"
run_case "a host the contract lacks fails preflight, by name" \
  "vm-230: in the inventory, not in the" 1 proxmox \
  -- PREFLIGHT_MIN_HOSTS=1 PREFLIGHT_HOST_CONTRACT_FILE="$contract" \
     PREFLIGHT_FLEET_HOSTS="vm-222=192.0.2.22 vm-428=192.0.2.28 vm-230=192.0.2.30"
run_case "an unreadable contract fails preflight" \
  "FAIL   contract matches inventory" 1 proxmox \
  -- PREFLIGHT_MIN_HOSTS=1 PREFLIGHT_HOST_CONTRACT_FILE=/nonexistent-contract.json \
     PREFLIGHT_FLEET_HOSTS="vm-222=192.0.2.22 vm-428=192.0.2.28"
rm -rf "$contract" "$tokenhome"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
