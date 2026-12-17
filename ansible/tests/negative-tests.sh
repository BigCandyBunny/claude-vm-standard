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
# Coverage reaches the end of the first play. It stopped at the toolchain check
# while bb's login zsh lacked ruff/pyright; on 2026-10-23 an intact fixture
# passed verify outright, and case 17 now asserts that it does. If bb loses the
# toolchain, case 17 fails and says so, rather than every later case quietly
# failing for the wrong reason.
#
# Usage: ansible/tests/negative-tests.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
# Overridable so a change to the standard can be tested against a checkout that
# holds it before the control node has pulled — same idea as PREFLIGHT_GOLDEN_SRC.
GOLDEN="${NEGATIVE_GOLDEN_SRC:-${HOME}/Claude-Workspace/sources/claude-config}"
FIXTURE="$(mktemp -d)/claude"
PASS=0
FAIL=0

cleanup() { rm -rf "$(dirname "$FIXTURE")"; }
trap cleanup EXIT

# Build a fixture that would pass every check up to the toolchain probe.
build_fixture() {
  rm -rf "$FIXTURE"
  mkdir -p "$FIXTURE"/{house,hooks,skills,agents,commands,me}
  cp "$GOLDEN/CLAUDE.md"           "$FIXTURE/CLAUDE.md"
  cp "$GOLDEN/hooks/guard.py"      "$FIXTURE/hooks/guard.py"
  cp "$GOLDEN/statusline-command.sh" "$FIXTURE/statusline-command.sh" 2>/dev/null \
    || touch "$FIXTURE/statusline-command.sh"
  cp "$GOLDEN"/house/*.md          "$FIXTURE/house/"
  cp "$GOLDEN"/agents/*.md         "$FIXTURE/agents/"
  for s in adversary ci-standard code-challenge sdd-start storm-research; do
    cp -R "$GOLDEN/skills/$s" "$FIXTURE/skills/$s"
  done
  cp "$GOLDEN"/commands/*.md       "$FIXTURE/commands/"
  cp "$GOLDEN"/me/*.md             "$FIXTURE/me/"
  cp files/settings.standard.json "$FIXTURE/settings.json"
}

# run_case <name> <expected substring in failure> ; fixture already broken
run_case() {
  local name="$1" expect="$2" out rc
  out=$(ansible-playbook verify.yml \
          -e verify_hosts=localhost \
          -e verify_isolation_hosts=none \
          -e "claude_home=$FIXTURE" \
          -e "golden_src=$GOLDEN" \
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
run_case "dangling house import is caught" "imports files that do not exist"

# 2b. A dangling import outside house/. Tier 0 imports @~/.claude/me/profile.md
#     (2026-12-17); a check that resolved only house/ imports passed it unseen.
build_fixture
printf '\n@~/.claude/me/nonexistent.md\n' >>"$FIXTURE/CLAUDE.md"
run_case "dangling import outside house/ is caught" "imports files that do not exist"

# 2d. A name the old character class could not read: [a-z0-9_/-] stopped at the
#     uppercase letter and the dot, so this import was never checked at all.
build_fixture
printf '\n@~/.claude/me/CV-v1.2.md\n' >>"$FIXTURE/CLAUDE.md"
run_case "dangling import with uppercase and dots is caught" "imports files that do not exist"

# 2c. The profile's long form is not imported, so no import check can see it go.
build_fixture
rm -f "$FIXTURE/me/background.md"
run_case "missing profile long form is caught" "Missing from"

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

# 9-10. The model and the effort level. Neither was asserted until 2026-10-10,
#    when three sources named three models: the deploy forced one value and
#    nothing ever read it back, so a host edited by hand after a deploy ran a
#    different model from the fleet and verify called it healthy.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["model"] = "claude-opus-5"
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a host on another model is caught" "runs model"

build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["effortLevel"] = "high"
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a host on another effort level is caught" "effortLevel on"

# 10a-c. The env block. Agents name aliases (`model: sonnet`) and an alias
#    resolves per binary version, so on a self-updating fleet the `model` assert
#    above is green on two hosts that run different subagent models. The pins make
#    an alias mean one thing; these are the three ways a host can escape them.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["env"]["ANTHROPIC_DEFAULT_SONNET_MODEL"] = "claude-sonnet-5"
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a host with another alias pin is caught" "differs from the standard's env"

build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["env"]["CLAUDE_CODE_SUBAGENT_MODEL"] = "claude-haiku-5-5"
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a subagent model override in settings is caught" "overrides the standard's models"

# Outside settings.json altogether: an export in ~/.zshenv or ~/.zprofile. A
# real login file, reached through ZDOTDIR — not a variable set for the run.
build_fixture
ZDOT="$(dirname "$FIXTURE")/zdot"
mkdir -p "$ZDOT"
printf 'export ANTHROPIC_DEFAULT_OPUS_MODEL=claude-opus-5\n' >"$ZDOT/.zshenv"
ZDOTDIR="$ZDOT" \
  run_case "a model exported by the login shell is caught" "exported by the login shell"

# And the converse, which the first cut got wrong on 2026-10-11: Claude Code
# hands settings.json's env to every child, so a verify run from inside a
# session INHERITS the pins. That is the standard working, not a login file
# exporting anything — and reported as one it masked every check after it.
# The fixture is broken in a check that runs AFTER this one (the hook timeout,
# case 11); verify must get that far and fail there.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
for group in s["hooks"]["PreToolUse"]:
    for h in group["hooks"]:
        h.pop("timeout", None)
json.dump(s, open(p, "w"), indent=2)
PY
ANTHROPIC_DEFAULT_OPUS_MODEL=claude-opus-5-5 \
  run_case "a pin inherited from the caller is not a login-file export" "shorter timeout"

# 11. The ci hook without its timeout. guard.py ci runs the repo's gate for up to
#    900 s; under Claude Code's shorter default the hook is killed first and the
#    push is blocked blaming the gate. "ci is wired" (case 8) is true of that host.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
for group in s["hooks"]["PreToolUse"]:
    for h in group["hooks"]:
        h.pop("timeout", None)
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a hook that lost its timeout is caught" "shorter timeout"

# 12. A hook wired to a script that is not there. Measured on vm-222 on
#    2026-10-10: SessionStart -> hooks/herdr-agent-state.sh, no such file, and the
#    superset check on guard modes is blind to it by design.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["hooks"]["SessionStart"] = [
    {"hooks": [{"type": "command", "command": "sh ~/.claude/hooks/herdr-agent-state.sh"}]}
]
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a hook wired to a missing script is caught" "scripts that do not exist"

# 12b-c. The same fault, spelled the two other ways a hook can name the file.
#    A check that only knew `~/` would pass both and say "all hook scripts exist".
for spelling in '$HOME/.claude' "$HOME/.claude"; do
  build_fixture
  python3 - "$FIXTURE/settings.json" "$spelling" <<'PY'
import json, sys
p, base = sys.argv[1:3]
s = json.load(open(p))
s["hooks"]["SessionStart"] = [
    {"hooks": [{"type": "command", "command": f"sh {base}/hooks/herdr-agent-state.sh"}]}
]
json.dump(s, open(p, "w"), indent=2)
PY
  run_case "…and when it is spelled $spelling" "scripts that do not exist"
done

# 12d. A hook entry with no command (a prompt hook) must not turn the report into
#    a Jinja error: the dangling script beside it still has to be named.
build_fixture
python3 - "$FIXTURE/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["hooks"]["SessionStart"] = [
    {"hooks": [{"type": "prompt", "prompt": "hello"},
               {"type": "command", "command": "sh ~/.claude/hooks/herdr-agent-state.sh"}]}
]
json.dump(s, open(p, "w"), indent=2)
PY
run_case "a commandless hook does not hide a missing script" "scripts that do not exist"

# 13. The two settings files. settings.standard.json is what the VMs get and
#    claude-config/settings.json is what the control node runs; nothing tied them
#    together, which is how the model came to have three values. Every key BOTH
#    name must be equal. Not a verify.yml case — it compares two files.
if out=$(python3 - files/settings.standard.json "$GOLDEN/settings.json" <<'PY'
import json, sys

def differ(a, b, path=""):
    if isinstance(a, dict) and isinstance(b, dict):
        return [d for k in sorted(a.keys() & b.keys()) for d in differ(a[k], b[k], f"{path}.{k}")]
    return [] if a == b else [f"{path.lstrip('.')}: {json.dumps(a)} != {json.dumps(b)}"]

standard, golden = (json.load(open(p)) for p in sys.argv[1:3])
shared = standard.keys() & golden.keys()
if not shared:
    sys.exit("the two files share no key: nothing was compared")
found = differ(standard, golden)
print("\n".join(found))
sys.exit(1 if found else 0)
PY
); then
  printf 'PASS  settings.standard.json agrees with %s/settings.json\n' "$GOLDEN"
  PASS=$((PASS + 1))
else
  printf 'FAIL  settings.standard.json disagrees with %s/settings.json\n' "$GOLDEN"
  printf '      %s\n' "$out"
  FAIL=$((FAIL + 1))
fi

# 14. A ~/.claude that is a git clone. vm-222's became one on 2026-10-15, three
#    claude-config PRs were committed from it on 2026-10-22, and every check
#    passed: it was not an author host, so nothing looked. A VM is a mirror.
build_fixture
mkdir "$FIXTURE/.git"
run_case "a ~/.claude that is a git clone is caught" "is a git clone"

# 15-16. guard.py must REFUSE, not merely run. "guard.py runs clean" (rc 0 on
#    `context`) passes a guard that refuses nothing. Both copies are stubbed, so
#    the mirror checksum agrees and the fixture fails here for the stated reason.
stub_guard() {  # stub_guard <exit code> -> GOLDEN points at a copy with that guard
  STUB_GOLDEN="$(dirname "$FIXTURE")/golden"
  rm -rf "$STUB_GOLDEN"; mkdir -p "$STUB_GOLDEN"
  (cd "$REAL_GOLDEN" && tar --exclude=.git -cf - .) | (cd "$STUB_GOLDEN" && tar -xf -)
  printf 'import sys\nsys.exit(%s)\n' "$1" > "$STUB_GOLDEN/hooks/guard.py"
  GOLDEN="$STUB_GOLDEN"
}
REAL_GOLDEN="$GOLDEN"
stub_guard 0; build_fixture
run_case "a guard that never refuses is caught" "did not refuse"
stub_guard 2; build_fixture
run_case "a guard that refuses everything is caught" "refused it after a red"
# A crash is loud, and must also be diagnosable: its stderr reaches the report.
stub_guard '"guard crashed: boom"'; build_fixture
run_case "a crashing guard's own error is in the report" "guard crashed: boom"

# The standard mode, the same two halves: a mirror must refuse an edit to the
# standard, an author host must not. Only that mode is stubbed, by rewriting the
# entry point, so the tdd smoke above still passes on the real guard.
stub_standard() {  # stub_standard <exit code for the standard mode>
  stub_guard 0
  cp "$REAL_GOLDEN/hooks/guard.py" "$STUB_GOLDEN/hooks/guard.py"
  python3 - "$STUB_GOLDEN/hooks/guard.py" "$1" <<'PY'
import sys
path, code = sys.argv[1:]
s = open(path).read()
entry = "raise SystemExit(main(sys.argv))"
assert s.count(entry) == 1, "guard.py's entry point moved"
s = s.replace(entry, f"raise SystemExit({code} if sys.argv[1:2] == ['standard'] else main(sys.argv))")
open(path, "w").write(s)
PY
}
stub_standard 0; build_fixture
run_case "a standard mode that never refuses is caught" "did not refuse an edit to the standard"
stub_standard 2; build_fixture
run_case "a standard mode that refuses an author host is caught" "refused an author host"
GOLDEN="$REAL_GOLDEN"

# 17. The baseline: an intact fixture passes verify outright. Without it every
#    case above could pass because some check fails on ANY fixture.
build_fixture
if ansible-playbook verify.yml -e verify_hosts=localhost -e verify_isolation_hosts=none -e "claude_home=$FIXTURE" \
     -e "golden_src=$GOLDEN" -i localhost, -c local >/dev/null 2>&1; then
  printf 'PASS  an intact fixture passes verify end to end\n'; PASS=$((PASS + 1))
else
  printf 'FAIL  an intact fixture failed verify -- every case above is suspect\n'; FAIL=$((FAIL + 1))
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
