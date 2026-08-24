#!/usr/bin/env zsh
# Tests for the weekly Claude Code update wrapper (scripts/claude-update.sh).
#
# The failure this wrapper exists to prevent: Ansible counts "no hosts matched"
# as SUCCESS, so an expired Proxmox token produces a clean PLAY RECAP and exit 0
# having updated nothing. For an updater that is the same lie the verifier
# guards against -- it reports a converged fleet having touched no host.
#
# ansible-inventory and ansible-playbook are stubbed on PATH, so this suite needs
# no fleet and no network, which is why it belongs in `make check`.
#
# Run: ansible/tests/claude-update-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WRAPPER="$HERE/../scripts/claude-update.sh"
PASS=0
FAIL=0
ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

BIN="$TMP/bin"; mkdir -p "$BIN" "$TMP/ansible"
export PATH="$BIN:$PATH"
export CLAUDE_UPDATE_ANSIBLE_DIR="$TMP/ansible"
export CLAUDE_UPDATE_LOG="$TMP/claude-update.log"

# stub_inventory <n>  — emit n graph lines, the shape the wrapper counts
stub_inventory() {
  { print -r -- '#!/bin/sh'
    print -r -- 'echo "@claude_vms:"'
    for i in $(seq 1 $1); do print -r -- "echo '  |--vm-42$i'"; done
  } > "$BIN/ansible-inventory"; chmod +x "$BIN/ansible-inventory"
}

# stub_playbook <rc> <recap-body>
stub_playbook() {
  { print -r -- '#!/bin/sh'
    print -r -- 'echo "PLAY RECAP *****"'
    print -r -- "cat <<'EOR'"
    print -r -- "$2"
    print -r -- "EOR"
    print -r -- "exit $1"
  } > "$BIN/ansible-playbook"; chmod +x "$BIN/ansible-playbook"
}

CLEAN='vm-222 : ok=4 changed=1 unreachable=0 failed=0
vm-420 : ok=4 changed=0 unreachable=0 failed=0'

print -r -- "Tests for claude-update.sh"
print -r -- ""

# --- 1. the empty-inventory lie -------------------------------------------
stub_inventory 0; stub_playbook 0 "$CLEAN"
"$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc != 0 )) && grep -q "refusing to run" "$CLAUDE_UPDATE_LOG"; then
  ok "an empty inventory refuses to run rather than reporting success"
else
  bad "empty inventory" "rc=$rc"
fi

# --- 2. below the floor, but not zero -------------------------------------
# The dangerous case is a PARTIAL inventory: 3 hosts looks like a fleet and
# updates a quarter of it while reporting a clean run.
stub_inventory 3; stub_playbook 0 "$CLEAN"
"$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc != 0 )); then
  ok "a partial inventory below the floor refuses too"
else
  bad "partial inventory" "rc=$rc"
fi

# --- 3. a healthy run ------------------------------------------------------
stub_inventory 8; stub_playbook 0 "$CLEAN"
"$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc == 0 )) && grep -q "0 failed" "$CLAUDE_UPDATE_LOG"; then
  ok "a clean run over 8 hosts exits 0 and records the count"
else
  bad "healthy run" "rc=$rc"
fi

# --- 4. a failed host is named --------------------------------------------
stub_inventory 8; stub_playbook 2 'vm-222 : ok=4 changed=1 unreachable=0 failed=1
vm-420 : ok=4 changed=0 unreachable=0 failed=0'
"$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc != 0 )) && grep -q "failed: vm-222" "$CLAUDE_UPDATE_LOG"; then
  ok "a host that failed to update is named in the log"
else
  bad "failed host" "rc=$rc log=$(tail -2 "$CLAUDE_UPDATE_LOG")"
fi

# --- 5. unreachable counts as failure -------------------------------------
# An unreachable host's version is UNKNOWN, which for this job is the same as
# unupdated. Letting it pass would be the absence-reads-as-success bug again.
stub_inventory 8; stub_playbook 0 'vm-222 : ok=0 changed=0 unreachable=1 failed=0
vm-420 : ok=4 changed=0 unreachable=0 failed=0'
"$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc != 0 )); then
  ok "an unreachable host fails the run rather than passing quietly"
else
  bad "unreachable" "rc=$rc"
fi

# --- 6. non-zero with no recap says so ------------------------------------
stub_inventory 8; stub_playbook 4 ''
"$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc != 0 )) && grep -q "did not reach any host" "$CLAUDE_UPDATE_LOG"; then
  ok "a play that reached no host says that, not '0 hosts failed'"
else
  bad "no recap" "rc=$rc"
fi

# --- 7. a missing ansible dir is fatal ------------------------------------
CLAUDE_UPDATE_ANSIBLE_DIR="$TMP/nope" "$WRAPPER" >/dev/null 2>&1; rc=$?
if (( rc != 0 )) && grep -q "nothing was updated" "$CLAUDE_UPDATE_LOG"; then
  ok "a missing ansible dir is fatal and says nothing was updated"
else
  bad "missing dir" "rc=$rc"
fi

# --- 8. launchd's PATH still resolves ansible ------------------------------
# The wrapper's own header says launchd hands a job
# PATH=/usr/bin:/bin:/usr/sbin:/sbin and that /opt/homebrew/bin is therefore
# not on it -- and then it called `ansible-inventory` bare anyway. The first
# genuine launchd firing, 2026-08-24 04:30, died on "command not found" having
# updated nothing, and the fleet sat 7 releases behind for a week.
#
# The stub records the PATH it was INVOKED with, so this asserts the wrapper
# augmented it rather than asserting the augmentation line exists in the source.
{ print -r -- '#!/bin/sh'
  print -r -- "printf '%s' \"\$PATH\" > $TMP/inv-path"
  print -r -- 'echo "@claude_vms:"'
  for i in $(seq 1 8); do print -r -- "echo '  |--vm-42$i'"; done
} > "$BIN/ansible-inventory"; chmod +x "$BIN/ansible-inventory"
stub_playbook 0 "$CLEAN"
rm -f "$TMP/inv-path"
PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" "$WRAPPER" >/dev/null 2>&1
if [[ -s "$TMP/inv-path" ]] && grep -q "/opt/homebrew/bin" "$TMP/inv-path"; then
  ok "under launchd's PATH the wrapper still finds ansible in /opt/homebrew/bin"
else
  bad "launchd PATH" "ansible-inventory saw PATH=$(cat "$TMP/inv-path" 2>/dev/null || print -r -- '<never ran>')"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
