#!/bin/bash
# Negative tests for verify.yml's shell play.
#
# Each case breaks exactly ONE thing in a throwaway fixture and asserts that
# verify.yml both fails and fails FOR THE STATED REASON. A test that only checks
# "it failed" would pass for the wrong reason the first time an unrelated task
# broke — which is the whole bug class this repo exists to catch.
#
# Coverage boundary, stated rather than implied: cases here reach the checks that
# are pure filesystem work — the starship-init count, the two byte-identical
# compares, micro's settings, and the control-node ssh account (`ssh -G` resolves
# a config without touching the network, so it runs anywhere). The remaining
# asserts in that play (login shell is zsh, an interactive zsh loads silently,
# starship and micro versions) need a real Linux VM and are exercised by running
# `ansible-playbook verify.yml --tags shell` against the fleet. They are NOT
# covered here — which is also why the ssh cases sit before them in the play.
#
# Run: ansible/tests/shell-negative-tests.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

# verify.yml builds control_node_host from lan_prefix (group_vars/all.yml),
# which reads LAN_PREFIX first: the fixture runs under 192.0.2 (RFC 5737).
export LAN_PREFIX=192.0.2
FIXTURE="$(mktemp -d)/home"
PASS=0
FAIL=0

# The control-node cases run verify against a DIFFERENT expected user than the
# real one, and that is not a shortcut. This suite runs on the MacMini as
# leifnaess, so `ssh -G` with no config at all already prints `user leifnaess` —
# a fixture missing the block entirely would satisfy an assert against the real
# value and pass while broken. A sentinel no default can produce is the only way
# these cases can fail for the right reason. The real value is pinned instead by
# the cross-playbook agreement check at the bottom of this file.
SENTINEL="fixture-control-user"

cleanup() { rm -rf "$(dirname "$FIXTURE")"; }
trap cleanup EXIT

# A fixture that would pass every check this suite can reach.
build_fixture() {
  rm -rf "$FIXTURE"
  mkdir -p "$FIXTURE/.config/micro" "$FIXTURE/.ssh"
  cp files/zshrc.standard          "$FIXTURE/.zshrc"
  cp files/starship.standard.toml  "$FIXTURE/.config/starship.toml"
  cp files/micro-settings.standard.json "$FIXTURE/.config/micro/settings.json"
  # What provision-shell.yml writes, with the sentinel account.
  cat > "$FIXTURE/.ssh/config" <<EOF
# BEGIN ANSIBLE MANAGED BLOCK: control node account
Match final host 192.0.2.15,bb,bb.jrc,bb.justresults.no
  User $SENTINEL
# END ANSIBLE MANAGED BLOCK: control node account
EOF
  chmod 600 "$FIXTURE/.ssh/config"
}

# run_case <name> <expected substring in failure> ; fixture already broken
run_case() {
  local name="$1" expect="$2" out rc
  out=$(ansible-playbook verify.yml --tags shell \
          -e verify_shell_hosts=localhost \
          -e "shell_home=$FIXTURE" \
          -e "control_node_user=$SENTINEL" \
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

echo "Negative tests for verify.yml --tags shell"
echo

# 1. The defect the standard was written to remove: the reference host ran
#    `starship init` twice on every interactive shell.
#
#    This case is FIRST on purpose, and the order is the point. A .zshrc with a
#    duplicated init line is also byte-different from the standard, so if the
#    checksum assert ran before the init count, this fixture would fail on
#    "differs from the standard" and the sharper diagnosis would never be
#    reached. Reordering the play would make this case fail — that is intended.
build_fixture
echo 'eval "$(starship init zsh)"' >> "$FIXTURE/.zshrc"
run_case "duplicated starship init is caught as such" "initialises starship"

# 2. Generic drift in .zshrc.
build_fixture
echo '# a local edit' >> "$FIXTURE/.zshrc"
run_case "edited .zshrc" "differs from the standard shell file"

# 3. A host that never got the prompt config.
build_fixture
rm -f "$FIXTURE/.config/starship.toml"
run_case "missing starship.toml" "missing or"

# 4. A locally customised prompt (the .22 / .26 drift of 2026-08-14).
build_fixture
echo 'scan_timeout = 1' >> "$FIXTURE/.config/starship.toml"
run_case "customised starship.toml" "differs from the standard shell file"

# 5. micro's settings absent.
build_fixture
rm -f "$FIXTURE/.config/micro/settings.json"
run_case "missing micro settings" "missing or is not valid JSON"

# 6. micro exited badly and left a corrupt settings file.
build_fixture
printf 'not json' > "$FIXTURE/.config/micro/settings.json"
run_case "corrupt micro settings" "missing or is not valid JSON"

# 7. A host that never got the control-node block. Left alone, `ssh 192.0.2.15`
#    from a VM offers `leif`, which bb does not have.
build_fixture
rm -rf "$FIXTURE/.ssh"
run_case "no ssh config at all" "would not log in to the control node"

# 8. A config that exists and says nothing about the control node — the case a
#    "does the file exist" check would call healthy.
build_fixture
printf 'Host somewhere\n  User nobody\n' > "$FIXTURE/.ssh/config"
run_case "ssh config without the block" "would not log in to the control node"

# 9. The first-obtained-value trap, and the reason the block is written at BOF: a
#    local Host block ABOVE it parses fine, changes nothing, and reads as if the
#    managed block applied. Only an outcome check sees this.
build_fixture
printf 'Host 192.0.2.15\n  User leif\n\n%s' "$(cat "$FIXTURE/.ssh/config")" \
  > "$FIXTURE/.ssh/config.new" && mv "$FIXTURE/.ssh/config.new" "$FIXTURE/.ssh/config"
run_case "a local Host block outranks the managed one" "would not log in to the control node"

# 10. The simplification that looks equivalent and is not: `Host 192.0.2.15`
#     covers the literal address and nothing else, so `ssh bb` and every alias
#     whose HostName is the control node still offer the wrong account. This case
#     is what stops the block being "tidied" into a Host entry.
build_fixture
printf 'Host 192.0.2.15\n  User %s\n' "$SENTINEL" > "$FIXTURE/.ssh/config"
run_case "Host block instead of Match final misses the aliases" "bb.justresults.no"

# 11. The pinned versions live in two files. This is the check that makes that
#    duplication safe: if the two ever disagree, the fleet converges on one
#    version and gets verified against another, and every host fails for a
#    reason that looks like drift but is not.
echo
for var in starship_version micro_version control_node_host control_node_user control_node_aliases; do
  prov=$(grep -E "^\s+$var:" provision-shell.yml | head -1 | tr -d ' "' | cut -d: -f2)
  veri=$(grep -E "^\s+$var:" verify.yml | head -1 | tr -d ' "' | cut -d: -f2)
  if [ -z "$prov" ] || [ -z "$veri" ]; then
    printf 'FAIL  %s is not declared in both playbooks\n' "$var"
    FAIL=$((FAIL + 1))
  elif [ "$prov" != "$veri" ]; then
    printf 'FAIL  %s disagrees: provision-shell.yml=%s verify.yml=%s\n' "$var" "$prov" "$veri"
    FAIL=$((FAIL + 1))
  else
    printf 'PASS  %s agrees across both playbooks (%s)\n' "$var" "$prov"
    PASS=$((PASS + 1))
  fi
done

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
