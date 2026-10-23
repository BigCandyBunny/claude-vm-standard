#!/usr/bin/env zsh
# Tests for "does any machine hold standard work that GitHub does not have".
#
# The question this replaces was "is the authoring machine clean", a singleton
# hardcoded in two files. On 2026-08-16 it was pointed at bb-laptop while every
# edit was happening on bb, so preflight reported ALL PASS about a machine that
# had authored nothing in weeks — green for the wrong reason, which is worse
# than red.
#
# GitHub is canonical. That is not a slogan here: the deploy reads a read-only
# checkout of claude-config and never any machine's live ~/.claude, so origin
# defines the standard by construction. These checks exist for the one thing
# that arrangement cannot see — work sitting on a disk that origin never got.
# It is a SET of machines, not a name, and the set is declared in three files
# that must agree.
#
# check_standard_pushed is extracted from the watchdog with sed rather than
# copied, so the tests cannot drift from what runs — same technique as
# openrouter-credit-tests.sh. Local checkouts are driven against real temp git
# repos; remote ones through a stubbed SSH array. No fleet, no network.
#
# Run: ansible/tests/authoring-host-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/../scripts/estate-watchdog.sh"
PREFLIGHT="$HERE/../scripts/preflight.sh"
DEPLOY="$HERE/../deploy-claude-standard.yml"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

eval "$(sed -n '/^check_standard_pushed() {/,/^}/p' "$WATCHDOG")"
typeset -f check_standard_pushed >/dev/null || {
  print -r -- "could not extract check_standard_pushed from $WATCHDOG"; exit 1; }

STANDARD_EXEMPT="${STANDARD_EXEMPT:-settings.json}"
STANDARD_ROBOT="${STANDARD_ROBOT:-projects/*/memory/*.md}"

# A real git repo with an "origin" it can fetch from, because the check runs
# `git fetch` and counts against @{u}. A fake would only test the fake.
build_repo() {
  rm -rf "$TMP/origin.git" "$TMP/work"
  git init -q --bare "$TMP/origin.git"
  git init -q "$TMP/work"
  git -C "$TMP/work" config user.email t@t; git -C "$TMP/work" config user.name t
  printf 'the standard\n' >"$TMP/work/CLAUDE.md"
  printf '{}\n'           >"$TMP/work/settings.json"
  git -C "$TMP/work" add -A
  git -C "$TMP/work" commit -qm "base"
  git -C "$TMP/work" remote add origin "$TMP/origin.git"
  git -C "$TMP/work" push -q -u origin HEAD:master 2>/dev/null
}

STANDARD_HOME="$TMP/work"

print -r -- "Tests for unpushed standard work"
print -r -- ""

# --- 1. clean and in sync --------------------------------------------------
build_repo
out=$(check_standard_pushed localhost); rc=$?
if (( rc == 0 )); then
  ok "a clean checkout in sync with origin passes ($out)"
else
  bad "clean checkout" "rc=$rc out=$out"
fi

# --- 2. the hazard: commits origin has never seen --------------------------
build_repo
printf 'a local rule\n' >>"$TMP/work/CLAUDE.md"
git -C "$TMP/work" commit -qam "local only"
out=$(check_standard_pushed localhost); rc=$?
if (( rc != 0 )) && [[ "$out" == *unpushed* ]]; then
  ok "an unpushed commit fails ($out)"
else
  bad "ahead of origin" "rc=$rc out=$out"
fi

# --- 3. untracked work — the case that has never been checked --------------
# graphify/ and jmux-control/ sat on bb like this: 2098 lines, on one disk, in
# no commit, and invisible to a check that only counted commits.
build_repo
mkdir -p "$TMP/work/skills/graphify"
printf 'a whole skill\n' >"$TMP/work/skills/graphify/SKILL.md"
out=$(check_standard_pushed localhost); rc=$?
if (( rc != 0 )) && [[ "$out" == *uncommitted* ]]; then
  ok "untracked files fail — a commit count alone would miss them ($out)"
else
  bad "untracked work" "rc=$rc out=$out"
fi

# --- 4. the per-machine file is exempt -------------------------------------
# settings.json carries permissions.defaultMode and effortLevel, which are
# per-machine choices by the same rule that keeps `permissions` out of the
# deploy (verify.yml asserts it is null on every VM). It is therefore dirty on
# bb permanently and by design. Counting it would make this check red for ever,
# and house/enforcement.md is explicit that a guard which cries wolf gets muted.
build_repo
printf '{"effortLevel":"high"}\n' >"$TMP/work/settings.json"
out=$(check_standard_pushed localhost); rc=$?
if (( rc == 0 )) && [[ "$out" == *settings.json* ]]; then
  ok "a modified settings.json passes and is named as local ($out)"
else
  bad "exempt path" "rc=$rc out=$out"
fi

# --- 5. exempt does not mean blind ----------------------------------------
# The exemption is one path, not a mood. Real work alongside it still fails.
build_repo
printf '{"effortLevel":"high"}\n' >"$TMP/work/settings.json"
printf 'a local rule\n' >>"$TMP/work/CLAUDE.md"
out=$(check_standard_pushed localhost); rc=$?
if (( rc != 0 )) && [[ "$out" == *uncommitted* ]]; then
  ok "the exemption does not cover a real edit beside it ($out)"
else
  bad "exempt plus real work" "rc=$rc out=$out"
fi

# --- 5b. a path a MACHINE wrote is a note, not a failure -------------------
# Claude Code's auto-memory appends to projects/<slug>/memory/*.md during
# ordinary sessions. On 2026-08-25 one such file — catalyze-pr-workflow.md —
# made this check a top-line PROBLEM about work no human had done, on a morning
# whose other two problems were also the watchdog restating its own history.
# A guard that reports its own estate's robots is crying wolf by construction.
#
# It stays VISIBLE, though: the point is to stop it raising an alarm, not to
# stop it being counted, or memory notes would sit on one disk unremarked.
build_repo
mkdir -p "$TMP/work/projects/-mnt-projects-catalyze-ai/memory"
printf 'a note claude wrote itself\n' \
  >"$TMP/work/projects/-mnt-projects-catalyze-ai/memory/catalyze-pr-workflow.md"
out=$(check_standard_pushed localhost); rc=$?
if (( rc == 0 )) && [[ "$out" == *machine-written* ]]; then
  ok "a machine-written memory note passes, and is still counted ($out)"
else
  bad "robot path" "rc=$rc out=$out"
fi

# --- 5c. the robot bucket is one directory shape, not a blanket -----------
# `git ls-files projects/` in ~/.claude is 81 files and every one of them is
# projects/*/memory/*.md, because .gitignore:89-97 admits nothing else. So the
# exclusion must be exactly that shape: a .jsonl transcript smuggled in under
# memory/, or anything at projects/<slug>/ itself, is not a memory note and
# must not inherit the exemption.
build_repo
mkdir -p "$TMP/work/projects/-x/memory"
printf 'not a note\n' >"$TMP/work/projects/-x/rogue.md"
out=$(check_standard_pushed localhost); rc=$?
if (( rc != 0 )) && [[ "$out" == *uncommitted* ]]; then
  ok "a file outside memory/ is not exempt ($out)"
else
  bad "robot pathspec too broad" "rc=$rc out=$out"
fi

build_repo
mkdir -p "$TMP/work/projects/-x/memory"
printf '{}\n' >"$TMP/work/projects/-x/memory/transcript.jsonl"
out=$(check_standard_pushed localhost); rc=$?
if (( rc != 0 )) && [[ "$out" == *uncommitted* ]]; then
  ok "a non-.md file under memory/ is not exempt ($out)"
else
  bad "robot pathspec too broad" "rc=$rc out=$out"
fi

# --- 5d. a robot path does not mask a human one ---------------------------
# The same rule as the settings.json exemption: it is one path shape, not a
# mood. Real authored work sitting beside a memory note must still fail, and
# the note must still be reported alongside it.
build_repo
mkdir -p "$TMP/work/projects/-x/memory" "$TMP/work/skills/graphify"
printf 'a note\n'     >"$TMP/work/projects/-x/memory/note.md"
printf 'a real skill\n' >"$TMP/work/skills/graphify/SKILL.md"
out=$(check_standard_pushed localhost); rc=$?
if (( rc != 0 )) && [[ "$out" == *uncommitted* ]]; then
  ok "authored work beside a memory note still fails ($out)"
else
  bad "robot plus real work" "rc=$rc out=$out"
fi

# --- 6. behind is not a failure -------------------------------------------
# Kept from the original check, and the reasoning is unchanged: behind means
# origin already has everything this machine does. Saying "unpushed work" there
# sent someone to commit on a laptop with nothing to commit.
build_repo
git -C "$TMP/work" commit -q --allow-empty -m "upstream work"
git -C "$TMP/work" push -q origin HEAD:master
git -C "$TMP/work" reset -q --hard HEAD~1
out=$(check_standard_pushed localhost); rc=$?
if (( rc == 0 )) && [[ "$out" == *behind* ]]; then
  ok "behind origin passes, and says so ($out)"
else
  bad "behind origin" "rc=$rc out=$out"
fi

# --- 7. a machine that is OFF is a note; one that answers and cannot be read
#        is still a failure ------------------------------------------------
# Until 2026-10-11 every unanswered probe was a FAIL, on the reasoning that "I
# could not look" must never be recorded as "nothing to find". That stays true —
# the verdict below is not a pass — but a laptop shut down for a trip was a
# top-line PROBLEM every morning it stayed in the bag, about a machine that
# could hold nothing anyone could reach. ssh's own 255 is the only thing
# demoted: the host did not answer at all. A host that answers and has no
# checkout (9), or cannot fetch (8), is a fault and stays one.
typeset -a SSH
ssh_stub() { return 255 }
SSH=(ssh_stub)
out=$(check_standard_pushed some-host); rc=$?
if (( rc == 75 )) && [[ "$out" == *"not checked"* && "$out" == *some-host* ]]; then
  ok "a machine that does not answer is a note, and says it was not checked ($out)"
else
  bad "host off" "expected rc=75 and 'not checked', got rc=$rc out=$out"
fi

ssh_stub() { return 9 }
out=$(check_standard_pushed some-host); rc=$?
if (( rc == 1 )) && [[ "$out" == *"no ~/.claude checkout"* ]]; then
  ok "a machine that answers but has no checkout still fails ($out)"
else
  bad "no checkout" "expected rc=1, got rc=$rc out=$out"
fi

ssh_stub() { return 8 }
out=$(check_standard_pushed some-host); rc=$?
if (( rc == 1 )) && [[ "$out" == *"cannot reach origin"* ]]; then
  ok "a machine that answers but cannot fetch still fails ($out)"
else
  bad "fetch failed" "expected rc=1, got rc=$rc out=$out"
fi

# The control node cannot be off: it is running this. No note for localhost.
out=$(STANDARD_HOME="$TMP/no-such-dir" check_standard_pushed localhost); rc=$?
if (( rc == 1 )); then
  ok "localhost without a checkout fails, never a note ($out)"
else
  bad "localhost" "expected rc=1, got rc=$rc out=$out"
fi

# And the runner: 75 is printed as a note, counted as a check, and kept out of
# FAILURES — which is what the report's header and the Hermes digest read.
eval "$(sed -n '/^check() {/,/^}/p' "$WATCHDOG")"
typeset -a FAILURES; typeset -i CHECKS=0
note_cmd() { echo "laptop is off"; return 75 }
fail_cmd() { echo "broken"; return 1 }
line=$(check "a host" note_cmd)
check "a host" note_cmd >/dev/null
if [[ "$line" == "  note  a host — laptop is off" ]] && (( ${#FAILURES[@]} == 0 && CHECKS == 1 )); then
  ok "the runner prints rc 75 as a note and records no failure"
else
  bad "runner note" "line='$line' failures=${#FAILURES[@]} checks=$CHECKS"
fi
check "a host" fail_cmd >/dev/null
if (( ${#FAILURES[@]} == 1 )); then
  ok "the runner still records every other non-zero as a failure"
else
  bad "runner fail" "failures=${#FAILURES[@]}"
fi

# --- 8. the probe must carry no local path --------------------------------
# The first live run reported "bb-laptop has no ~/.claude checkout" about a
# machine that has one: the probe interpolated the CONTROL NODE's $HOME, so
# `cd /Users/leifnaess/.claude` was sent to a host whose home is /home/leif.
# The homes differ across this estate (macOS vs Ubuntu), so the path has to be
# expanded by the shell that runs it, not by the one that builds it.
probe_src=$(sed -n '/^check_standard_pushed() {/,/^}/p' "$WATCHDOG")
if [[ "$probe_src" == *'${STANDARD_HOME:-~/.claude}'* && "$probe_src" != *'STANDARD_HOME:-$HOME'* ]]; then
  ok "the probe sends a literal ~/.claude, not this machine's home"
else
  bad "probe path" "the probe bakes in a local \$HOME — it will misreport any host whose home differs"
fi

# --- 9. one list, three files ---------------------------------------------
# The declaration lives in the playbook, the preflight and the watchdog. Two of
# them disagreeing is precisely the bug this suite was written after: a check
# that guards a machine nobody edits reports green for ever.
print -r -- ""
# Each reads GOLDEN_AUTHOR_HOSTS (the control node's .env) and falls back to a
# literal. The name is part of the pattern: a consumer that stopped reading it
# extracts nothing and fails here, rather than agreeing by default while .env
# says something else to the other two.
dep=$(sed -n "s/^ *golden_author_hosts: .*lookup('env', 'GOLDEN_AUTHOR_HOSTS') | default('\([^']*\)'.*/\1/p" "$DEPLOY" | head -1)
pre=$(sed -n 's/^AUTHOR_HOSTS=.*PREFLIGHT_AUTHOR_HOSTS:-${GOLDEN_AUTHOR_HOSTS:-\([^}]*\)}.*/\1/p' "$PREFLIGHT" | head -1)
wat=$(sed -n 's/^STANDARD_HOSTS=.*WATCHDOG_STANDARD_HOSTS:-${GOLDEN_AUTHOR_HOSTS:-\([^}]*\)}.*/\1/p' "$WATCHDOG" | head -1)
if [[ -n "$dep" && "$dep" == "$pre" && "$pre" == "$wat" ]]; then
  ok "playbook, preflight and watchdog agree on the machine list ($dep)"
else
  bad "host list agreement" "deploy=${dep:-?} preflight=${pre:-?} watchdog=${wat:-?}"
fi

# --- 10. an author host's OWN ~/.claude must be current --------------------
# Behind is harmless to the deploy (case 6) and it is not harmless to the host:
# its hooks and house rules are whatever it last pulled. On 2026-10-23 bb and
# bb-laptop were both 9 commits behind, bb running a guard.py ten days old, and
# nothing said so -- the unpushed check had judged both machines and passed them.
# A separate fact with a separate fix, so a separate check.
print -r -- ""
eval "$(sed -n '/^check_standard_current() {/,/^}/p' "$WATCHDOG")"
if ! typeset -f check_standard_current >/dev/null; then
  bad "check_standard_current" "could not extract it from $WATCHDOG"
else
  build_repo
  out=$(check_standard_current localhost); rc=$?
  if (( rc == 0 )) && [[ "$out" == *current* ]]; then
    ok "a checkout level with origin is current ($out)"
  else
    bad "current" "rc=$rc out=$out"
  fi

  build_repo
  git -C "$TMP/work" commit -q --allow-empty -m "upstream work"
  git -C "$TMP/work" push -q origin HEAD:master
  git -C "$TMP/work" reset -q --hard HEAD~1
  out=$(check_standard_current localhost); rc=$?
  if (( rc == 1 )) && [[ "$out" == *"1 commit(s) behind"* && "$out" == *"pull --ff-only"* ]]; then
    ok "a checkout behind origin fails, and prints the pull ($out)"
  else
    bad "behind" "expected rc=1, '1 commit(s) behind' and the pull, got rc=$rc out=$out"
  fi

  # Ahead is the unpushed check's finding, not this one's: one fact, one finding.
  build_repo
  printf 'a local rule\n' >>"$TMP/work/CLAUDE.md"
  git -C "$TMP/work" commit -qam "local only"
  out=$(check_standard_current localhost); rc=$?
  if (( rc == 0 )); then
    ok "a checkout ahead of origin is not this check's finding ($out)"
  else
    bad "ahead" "expected rc=0, got rc=$rc out=$out"
  fi

  ssh_stub() { return 255 }
  out=$(check_standard_current some-host); rc=$?
  if (( rc == 75 )) && [[ "$out" == *"not checked"* ]]; then
    ok "a machine that does not answer is a note ($out)"
  else
    bad "host off" "expected rc=75, got rc=$rc out=$out"
  fi
  # A probe that could not look is check_standard_pushed's FAIL, on the same
  # probe prefix. Failing here too made one fault two problems (adversary,
  # 2026-10-23; CLAUDE.md §3 rule 3). So it is a note naming the owner -- never
  # a pass, never "current".
  ssh_stub() { return 8 }
  out=$(check_standard_current some-host); rc=$?
  if (( rc == 75 )) && [[ "$out" == *"cannot reach origin"* && "$out" == *"no unpushed standard on some-host"* && "$out" != *current* ]]; then
    ok "cannot fetch: a note that names the check owning the failure ($out)"
  else
    bad "fetch failed" "expected rc=75 naming the owner, got rc=$rc out=$out"
  fi
  out=$(STANDARD_HOME="$TMP/no-such-dir" check_standard_current localhost); rc=$?
  if (( rc == 75 )) && [[ "$out" == *"no ~/.claude checkout"* && "$out" == *"no unpushed standard on localhost"* ]]; then
    ok "no checkout: a note, the failure is the unpushed check's ($out)"
  else
    bad "no checkout" "expected rc=75 naming the owner, got rc=$rc out=$out"
  fi
  # ...and the owner really does fail on the same input, or the note hides it.
  out=$(STANDARD_HOME="$TMP/no-such-dir" check_standard_pushed localhost); rc=$?
  if (( rc == 1 )); then
    ok "the owning check still fails on it ($out)"
  else
    bad "owner" "check_standard_pushed passed a missing checkout: rc=$rc out=$out"
  fi

  # The watchdog must actually ask it, for every author host.
  if grep -q 'check "standard current on \$h" check_standard_current "\$h"' "$WATCHDOG"; then
    ok "the watchdog runs it for every author host"
  else
    bad "wiring" "estate-watchdog.sh never calls check_standard_current per host"
  fi
fi

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
