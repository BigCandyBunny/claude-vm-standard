#!/bin/bash
# Negative tests for verify.yml's devtools play (yazi, lazygit, LazyVim).
#
# Each case breaks exactly ONE thing in a throwaway fixture and asserts that
# verify.yml fails FOR THE STATED REASON, on the same terms as
# shell-negative-tests.sh: "it failed" alone would pass for the wrong reason the
# first time an unrelated task broke.
#
# Coverage boundary: the cases reach the checks that are pure filesystem work —
# the byte-identical compare of the LazyVim standard, lazyvim.json parsing, and
# the lock-versus-installed compare. The version probes and the dependency
# probes need a Linux VM with the binaries on it and are exercised by running
# `ansible-playbook verify.yml --tags devtools` against the fleet. They sit AFTER
# the file checks in the play for exactly this reason.
#
# Run: ansible/tests/devtools-negative-tests.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

FIXTURE="$(mktemp -d)/home"
PASS=0
FAIL=0

cleanup() { rm -rf "$(dirname "$FIXTURE")"; }
trap cleanup EXIT

# A fixture that would pass every check this suite can reach: the standard
# copied whole, and one checkout under lazy/ per key in the lock, each with a
# detached .git/HEAD at the locked commit (which is how lazy.nvim leaves them).
build_fixture() {
  rm -rf "$FIXTURE"
  mkdir -p "$FIXTURE/.config/nvim" "$FIXTURE/.local/share/nvim/lazy"
  (cd files/nvim-standard && tar cf - .) | tar xf - -C "$FIXTURE/.config/nvim"
  python3 - "$FIXTURE/.config/nvim/lazy-lock.json" "$FIXTURE/.local/share/nvim/lazy" <<'PY'
import json, os, sys
for name, entry in json.load(open(sys.argv[1])).items():
    git = os.path.join(sys.argv[2], name, ".git")
    os.makedirs(git, exist_ok=True)
    open(os.path.join(git, "HEAD"), "w").write(entry["commit"] + "\n")
PY
}

# run_case <name> <expected substring in failure> ; fixture already broken
run_case() {
  local name="$1" expect="$2" out rc
  out=$(ansible-playbook verify.yml --tags devtools \
          -e verify_devtools_hosts=localhost \
          -e "devtools_home=$FIXTURE" \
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

echo "Negative tests for verify.yml --tags devtools"
echo

# 0. The fixture itself must pass every check it can reach, or the cases below
#    would fail on the fixture rather than on what each one breaks. The play's
#    version probes cannot pass on the control node, so the pass criterion is
#    "the first failure is the nvim pin", which is the first check past the
#    filesystem ones.
build_fixture
out=$(ansible-playbook verify.yml --tags devtools \
        -e verify_devtools_hosts=localhost -e "devtools_home=$FIXTURE" \
        -i localhost, -c local 2>&1)
if grep -qF "plugins at their locked commit" <<<"$out" \
   && grep -qF ".neoconf.json matches" <<<"$out" \
   && grep -qF "lazyvim.json parses" <<<"$out"; then
  printf 'PASS  a good fixture passes every filesystem check\n'
  PASS=$((PASS + 1))
else
  printf 'FAIL  a good fixture does not pass the filesystem checks\n      got: %s\n' \
    "$(grep -m2 '"msg"' <<<"$out" | tr -s ' ')"
  FAIL=$((FAIL + 1))
fi

# 1. A local edit to the config — the drift the standard exists to make visible.
build_fixture
echo '-- a local edit' >> "$FIXTURE/.config/nvim/init.lua"
run_case "edited init.lua" "differs from the standard"

# 2. A host that ran `:Lazy update` and moved off the fleet's plugin set.
build_fixture
python3 - "$FIXTURE/.config/nvim/lazy-lock.json" <<'PY'
import json, sys
lock = json.load(open(sys.argv[1]))
first = next(iter(lock))
lock[first]["commit"] = "0000000000000000000000000000000000000000"
json.dump(lock, open(sys.argv[1], "w"), indent=2)
PY
run_case "lock moved by :Lazy update" "differs from the standard"

# 3. A host that never got the standard at all.
build_fixture
rm -rf "$FIXTURE/.config/nvim"
run_case "no ~/.config/nvim" "missing or"

# 4. lazyvim.json corrupt — nvim exited badly mid-write.
build_fixture
printf 'not json' > "$FIXTURE/.config/nvim/lazyvim.json"
run_case "corrupt lazyvim.json" "missing or is not valid JSON"

# 5. The standard landed but the restore never ran: config present, no plugins.
build_fixture
rm -rf "$FIXTURE/.local/share/nvim/lazy"
run_case "config without a plugin tree" "not at the locked commit"

# 6. One plugin gone — the case a "does lazy/ exist" check would call healthy.
build_fixture
rm -rf "$FIXTURE/.local/share/nvim/lazy/LazyVim"
run_case "one locked plugin missing" "LazyVim: missing"

# 6b. A plugin that is present but off the lock — what the first restore on an
#     empty tree did to gitsigns.nvim on vm-420, and what a hand `git pull` does.
build_fixture
printf 'cccccccccccccccccccccccccccccccccccccccc\n' > "$FIXTURE/.local/share/nvim/lazy/gitsigns.nvim/.git/HEAD"
run_case "one plugin off its locked commit" "gitsigns.nvim: at cccccccccccc"

# 7. The pinned versions live in two files; this is what makes that safe.
echo
for var in yazi_version lazygit_version nvim_version tree_sitter_version nvim_root nvim_bin; do
  prov=$(grep -E "^\s+$var:" provision-devtools.yml | head -1 | tr -d ' "' | cut -d: -f2)
  veri=$(grep -E "^\s+$var:" verify.yml | head -1 | tr -d ' "' | cut -d: -f2)
  if [ -z "$prov" ] || [ -z "$veri" ]; then
    printf 'FAIL  %s is not declared in both playbooks\n' "$var"
    FAIL=$((FAIL + 1))
  elif [ "$prov" != "$veri" ]; then
    printf 'FAIL  %s disagrees: provision-devtools.yml=%s verify.yml=%s\n' "$var" "$prov" "$veri"
    FAIL=$((FAIL + 1))
  else
    printf 'PASS  %s agrees across both playbooks (%s)\n' "$var" "$prov"
    PASS=$((PASS + 1))
  fi
done

# 8. The standard is a capture of a real config, and the lock is the pin. An
#    empty or missing lock would let every host resolve its own plugin versions
#    and still pass the byte compare against itself.
n=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' files/nvim-standard/lazy-lock.json 2>/dev/null)
if [ "${n:-0}" -ge 20 ]; then
  printf 'PASS  files/nvim-standard/lazy-lock.json pins %s plugins\n' "$n"
  PASS=$((PASS + 1))
else
  printf 'FAIL  files/nvim-standard/lazy-lock.json pins %s plugins; the capture is wrong\n' "${n:-0}"
  FAIL=$((FAIL + 1))
fi

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
