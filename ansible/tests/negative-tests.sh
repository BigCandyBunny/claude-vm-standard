#!/usr/bin/env bash
# Negative tests for verify.yml.
#
# A verify playbook that cannot fail is worthless, so each case below breaks
# exactly one thing in a throwaway fixture and asserts verify.yml catches it —
# and catches it for the stated reason, not incidentally.
#
# These run verify.yml itself against the fixture (via verify_hosts=localhost
# and claude_home=<fixture>), not a copy of its assertions, so the tests cannot
# drift from the playbook they are testing.
#
# Coverage stops at the toolchain check: verify.yml fails fast, and asserting
# ruff/pyright in a login zsh cannot pass on the control node, which is neither
# an authoring machine nor a VM. Cases 1-5 all run before that point.
#
# Usage: ansible/tests/negative-tests.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
GOLDEN="${HOME}/Claude-Workspace/sources/claude-config"
FIXTURE="$(mktemp -d)/claude"
PASS=0
FAIL=0

cleanup() { rm -rf "$(dirname "$FIXTURE")"; }
trap cleanup EXIT

# Build a fixture that would pass every check up to the toolchain probe.
build_fixture() {
  rm -rf "$FIXTURE"
  mkdir -p "$FIXTURE"/{house,hooks,skills,agents,commands}
  cp "$GOLDEN/CLAUDE.md"           "$FIXTURE/CLAUDE.md"
  cp "$GOLDEN/hooks/guard.py"      "$FIXTURE/hooks/guard.py"
  cp "$GOLDEN/statusline-command.sh" "$FIXTURE/statusline-command.sh" 2>/dev/null \
    || touch "$FIXTURE/statusline-command.sh"
  cp "$GOLDEN"/house/*.md          "$FIXTURE/house/"
  cp "$GOLDEN"/agents/*.md         "$FIXTURE/agents/"
  for s in adversary code-challenge sdd-start storm-research; do
    cp -R "$GOLDEN/skills/$s" "$FIXTURE/skills/$s"
  done
  cp "$GOLDEN"/commands/*.md       "$FIXTURE/commands/"
  cp files/settings.standard.json "$FIXTURE/settings.json"
}

# run_case <name> <expected substring in failure> ; fixture already broken
run_case() {
  local name="$1" expect="$2" out rc
  out=$(ansible-playbook verify.yml \
          -e verify_hosts=localhost \
          -e "claude_home=$FIXTURE" \
          -i localhost, -c local 2>&1)
  rc=$?

  if [ $rc -eq 0 ]; then
    printf 'FAIL  %s\n      verify.yml passed a broken fixture\n' "$name"
    FAIL=$((FAIL + 1))
    return
  fi
  if ! grep -qF "$expect" <<<"$out"; then
    printf 'FAIL  %s\n      failed, but not for the stated reason\n' "$name"
    printf '      expected to see: %s\n' "$expect"
    printf '      got: %s\n' "$(grep -m2 '"msg"' <<<"$out" | tr -s ' ')"
    FAIL=$((FAIL + 1))
    return
  fi
  printf 'PASS  %s\n' "$name"
  PASS=$((PASS + 1))
}

echo "Negative tests for verify.yml"
echo

# 1. A missing house module. The original silent failure: a project CLAUDE.md
#    imports @~/.claude/house/python.md and gets nothing, with no error.
build_fixture
rm -f "$FIXTURE/house/python.md"
run_case "missing house module is caught" "Missing from"

# 2. A dangling import: house/ is fully populated, but CLAUDE.md names a module
#    that was never deployed. File-presence checks alone would not see this.
build_fixture
printf '\n@~/.claude/house/nonexistent.md\n' >>"$FIXTURE/CLAUDE.md"
run_case "dangling house import is caught" "imports house modules that do not exist"

# 3. A missing slash command. /sprint is user-global as of 2026-08-13, and the
#    SDD workflow every adopting repo's CLAUDE.md describes is unrunnable without
#    it. Absent, it is silent: the command is simply not offered.
build_fixture
rm -f "$FIXTURE/commands/sprint.md"
run_case "missing slash command is caught" "Missing from"

# 5. permissions must never be deployed (migration decision D2).
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["permissions"] = {"defaultMode": "auto"}
json.dump(s, open(p, "w"), indent=2)
PY
run_case "non-null permissions is caught" "expected null"

# 4. The hook reading an env var instead of stdin — defect 1 of the six found on
#    2026-07-31, which had made the autoformat a no-op since it was written.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["hooks"]["PostToolUse"][0]["hooks"][0]["command"] = \
    'case "$CLAUDE_TOOL_FILE_PATH" in *.py) ruff format "$CLAUDE_TOOL_FILE_PATH";; esac'
json.dump(s, open(p, "w"), indent=2)
PY
run_case "hook reading \$CLAUDE_TOOL_* is caught" "does not read"

# 6. A settings.json that lost the standard's keys in a bad merge.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
del s["statusLine"]
json.dump(s, open(p, "w"), indent=2)
PY
run_case "settings.json missing standard keys is caught" "missing standard keys"

# 7. A file that is present but STALE. The gap found on 2026-08-05: four hosts
#    carried the previous Tier 0 CLAUDE.md and verify reported them fully
#    healthy, because nothing compared content to the golden checkout. Edit a
#    house module rather than CLAUDE.md — an edited CLAUDE.md would trip the
#    dangling-import check first and prove nothing about this one.
build_fixture
printf '\n<!-- stale: deployed before the last change -->\n' >>"$FIXTURE/house/python.md"
run_case "a present-but-stale file is caught" "differ from"

# 8. A host wired with FEWER guard modes than the standard. The 2026-08-24 gap:
#    `guard.py ci` ran on two machines for eight days, seven hosts had never run
#    a repo's declared gate, and every check above passed on them -- "PreToolUse
#    is defined" is true of a host with one hook in it.
build_fixture
python3 - "$FIXTURE/settings.json" <<'DROP_CI'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
for group in s["hooks"]["PreToolUse"]:
    group["hooks"] = [
        h for h in group["hooks"] if not h["command"].endswith("guard.py ci")
    ]
json.dump(s, open(p, "w"), indent=2)
DROP_CI
run_case "a guard mode the standard wires but the host does not is caught" "does not wire"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
