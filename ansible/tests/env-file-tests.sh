#!/usr/bin/env zsh
# Tests for the control node's .env and the one loader that reads it.
#
# .env is gitignored and exists on bb only, which makes it the easiest file in
# the repo to lose without noticing: every consumer falls back to its tracked
# default, the run is green, and the file that was supposed to say where the
# golden checkout is or who authors the standard is simply not consulted. So
# the loader is quiet about a missing file — a launchd job must still run — and
# check_env_file is the part that is loud. These pin both halves, and that the
# three scripts and two playbooks read the SAME names.
#
# Fixtures only: a temp .env reached through CLAUDE_VM_ENV_FILE. No fleet.
#
# Run: ansible/tests/env-file-tests.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ANSIBLE="$HERE/.."
REPO="$(cd "$ANSIBLE/.." && pwd)"
LOADER="$ANSIBLE/scripts/load-env.sh"
EXAMPLE="$REPO/.env.example"
PASS=0
FAIL=0

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d)
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# Every case reads a fixture prefix, never bb's real ~/.config/lan-prefix: a
# CI runner has none, and a test must not pass or fail by machine. Cases that
# need another file override this per call.
printf '192.0.2\n' >"$TMP/fixture-prefix"
export CLAUDE_VM_LAN_PREFIX_FILE="$TMP/fixture-prefix"

# bb exports these from ~/.zshenv; a fixture run must not inherit them.
unset GOLDEN_AUTHOR_HOSTS FLEET_MIN_HOSTS GOLDEN_SRC LAN_PREFIX

print -r -- "Tests for the control-node .env"
print -r -- ""

[[ -r "$LOADER" ]]  || { print -r -- "no loader at $LOADER"; exit 1; }
[[ -r "$EXAMPLE" ]] || { print -r -- "no .env.example at $EXAMPLE"; exit 1; }

# --- 1. the loader, under both shells that source it -----------------------
# The launchd wrappers are bash, preflight and the watchdog are zsh. The value
# must reach a CHILD process: ansible and the inventory script are children.
printf 'FLEET_MIN_HOSTS=42\nGOLDEN_AUTHOR_HOSTS="a,b"\n' >"$TMP/env"
for sh in bash zsh; do
  got=$(CLAUDE_VM_ENV_FILE="$TMP/env" $sh -c \
    ". '$LOADER' && load_env && sh -c 'printf %s \"\$FLEET_MIN_HOSTS/\$GOLDEN_AUTHOR_HOSTS\"'" 2>&1)
  if [[ "$got" == "42/a,b" ]]; then
    ok "$sh: load_env exports the file's keys to child processes"
  else
    bad "$sh load" "expected 42/a,b, got '$got'"
  fi

  got=$(env -u CLAUDE_VM_ENV_FILE $sh -c ". '$LOADER' && env_file_path" 2>&1)
  if [[ "$got" == "$REPO/.env" ]]; then
    ok "$sh: the default path is the repo root's .env"
  else
    bad "$sh default path" "expected $REPO/.env, got '$got'"
  fi

  # A missing file must not stop a scheduled job; check_env_file is what is loud.
  got=$(CLAUDE_VM_ENV_FILE="$TMP/absent" $sh -c \
    ". '$LOADER' && load_env; printf 'rc=%s min=%s' \$? \"\${FLEET_MIN_HOSTS:-unset}\"" 2>&1)
  if [[ "$got" == "rc=0 min=unset" ]]; then
    ok "$sh: a missing .env loads nothing and does not fail the caller"
  else
    bad "$sh missing" "got '$got'"
  fi
done

# --- 2. check_env_file: the loud half --------------------------------------
source "$LOADER"

cp "$EXAMPLE" "$TMP/full"
if out=$(check_env_file "$TMP/full" "$EXAMPLE" 2>&1); then
  ok "a .env with the example's keys passes — $out"
else
  bad "matching file" "$out"
fi

out=$(check_env_file "$TMP/absent" "$EXAMPLE" 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"missing"* ]]; then
  ok "a missing .env fails, and says so"
else
  bad "missing file" "rc=$rc out='$out'"
fi

grep -v '^GOLDEN_SRC=' "$EXAMPLE" >"$TMP/short"
out=$(check_env_file "$TMP/short" "$EXAMPLE" 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"GOLDEN_SRC"* ]]; then
  ok "a key the example has and .env lacks fails, naming it"
else
  bad "short file" "rc=$rc out='$out'"
fi

{ cat "$EXAMPLE"; print -r -- 'NOBODY_READS_THIS=1'; } >"$TMP/long"
out=$(check_env_file "$TMP/long" "$EXAMPLE" 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"NOBODY_READS_THIS"* ]]; then
  ok "a key .env has and the example lacks fails, naming it"
else
  bad "long file" "rc=$rc out='$out'"
fi

# Two empty key sets are equal. That must not be a pass.
printf '# nothing\n' >"$TMP/empty"
out=$(check_env_file "$TMP/empty" "$TMP/empty" 2>&1); rc=$?
if (( rc != 0 )); then
  ok "an example that declares no key cannot pass vacuously"
else
  bad "vacuous pass" "two keyless files compared equal: '$out'"
fi

# --- 3. every declared key is read by something ----------------------------
# A key in .env.example that no script or playbook reads is a setting that
# changes nothing — the PREFLIGHT_AUTHOR_HOST shape, renamed and never noticed.
typeset -a keys orphans
keys=(${(f)"$(sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' "$EXAMPLE")"})
if (( ${#keys[@]} == 0 )); then
  bad "example keys" ".env.example declares none — this suite would pass vacuously"
else
  for k in "${keys[@]}"; do
    grep -lq -- "$k" "$ANSIBLE"/scripts/*.sh(N) "$ANSIBLE"/*.yml(N) \
      "$ANSIBLE"/inventory/*.py(N) 2>/dev/null || orphans+=("$k")
  done
  if (( ${#orphans[@]} == 0 )); then
    ok "all ${#keys[@]} keys in .env.example are read by a script or playbook"
  else
    bad "orphan keys" "declared but read nowhere: ${(j:, :)orphans}"
  fi
fi

# --- 4. the consumers source the loader, and agree on the floor ------------
for s in preflight.sh estate-watchdog.sh vm-verify.sh monthly-update.sh; do
  if grep -q 'load-env\.sh' "$ANSIBLE/scripts/$s" && grep -q '^load_env' "$ANSIBLE/scripts/$s"; then
    ok "$s sources the loader"
  else
    bad "$s" "does not source load-env.sh and call load_env"
  fi
done

if grep -qE '^ *check "LAN prefix" check_lan_prefix$' "$ANSIBLE/scripts/estate-watchdog.sh"; then
  ok "the watchdog reports the LAN prefix"
else
  bad "watchdog prefix" "estate-watchdog.sh has no check \"LAN prefix\" line"
fi

typeset -a floors
for s in preflight.sh vm-verify.sh monthly-update.sh; do
  floors+=("$(sed -n 's/^MIN_HOSTS=.*FLEET_MIN_HOSTS:-\([0-9]*\)}.*/\1/p' "$ANSIBLE/scripts/$s" | head -1)")
done
if [[ -n "${floors[1]}" && "${floors[1]}" == "${floors[2]}" && "${floors[2]}" == "${floors[3]}" ]]; then
  ok "preflight, vm-verify and monthly-update share one floor (FLEET_MIN_HOSTS, default ${floors[1]})"
else
  bad "host floor" "preflight=${floors[1]:-?} vm-verify=${floors[2]:-?} monthly-update=${floors[3]:-?}"
fi

for p in deploy-claude-standard.yml verify.yml; do
  if grep -q "^    golden_src: .*lookup('env', 'GOLDEN_SRC')" "$ANSIBLE/$p"; then
    ok "$p reads GOLDEN_SRC"
  else
    bad "$p" "golden_src does not read GOLDEN_SRC"
  fi
done

# --- 5. precedence, through the real preflight -----------------------------
# script-specific override > .env > tracked default. `proxmox` resolves the
# inventory; no estate has 9000 hosts, so the floor is what the row reports.
printf 'FLEET_MIN_HOSTS=9001\n' >"$TMP/env"
out=$(CLAUDE_VM_ENV_FILE="$TMP/env" "$ANSIBLE/scripts/preflight.sh" proxmox 2>&1)
if [[ "$out" == *"below floor of 9001"* ]]; then
  ok "preflight takes its floor from .env"
else
  bad ".env floor" "$(print -r -- "$out" | grep -m1 inventory)"
fi
out=$(CLAUDE_VM_ENV_FILE="$TMP/env" PREFLIGHT_MIN_HOSTS=9002 "$ANSIBLE/scripts/preflight.sh" proxmox 2>&1)
if [[ "$out" == *"below floor of 9002"* ]]; then
  ok "a script-specific override beats .env"
else
  bad "override" "$(print -r -- "$out" | grep -m1 inventory)"
fi

# --- 6. preflight's own row -------------------------------------------------
out=$(CLAUDE_VM_ENV_FILE="$TMP/full" "$ANSIBLE/scripts/preflight.sh" env 2>&1); rc=$?
if (( rc == 0 )) && [[ "$out" == *"PASS"*".env"* ]]; then
  ok "preflight passes a complete .env"
else
  bad "preflight env PASS" "rc=$rc $(print -r -- "$out" | grep -m1 '\.env')"
fi
out=$(CLAUDE_VM_ENV_FILE="$TMP/absent" "$ANSIBLE/scripts/preflight.sh" env 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"FAIL"*".env"* ]]; then
  ok "preflight fails on a missing .env"
else
  bad "preflight env FAIL" "rc=$rc $(print -r -- "$out" | grep -m1 '\.env')"
fi

# --- 6b. the LAN prefix: a file beside pve-token, never a tracked default ---
# The repo is public; the prefix is not. load_env exports it from the file so
# the inventory and every script default see it, and check_lan_prefix is the
# loud half: with no prefix there is no fallback, so preflight must say why the
# addresses are wrong before anything else does. It never prints the value.
printf '198.51.100\n' >"$TMP/prefix"
for sh in bash zsh; do
  got=$(CLAUDE_VM_ENV_FILE="$TMP/absent" CLAUDE_VM_LAN_PREFIX_FILE="$TMP/prefix" $sh -c \
    ". '$LOADER' && load_env && sh -c 'printf %s \"\$LAN_PREFIX\"'" 2>&1)
  if [[ "$got" == "198.51.100" ]]; then
    ok "$sh: load_env exports LAN_PREFIX from the file, with or without .env"
  else
    bad "$sh prefix load" "expected 198.51.100, got '$got'"
  fi
  got=$(LAN_PREFIX=192.0.2 CLAUDE_VM_ENV_FILE="$TMP/absent" CLAUDE_VM_LAN_PREFIX_FILE="$TMP/prefix" $sh -c \
    ". '$LOADER' && load_env && printf %s \"\$LAN_PREFIX\"" 2>&1)
  if [[ "$got" == "192.0.2" ]]; then
    ok "$sh: a LAN_PREFIX already set wins over the file (the tests steer by it)"
  else
    bad "$sh prefix precedence" "expected 192.0.2, got '$got'"
  fi
done

if out=$(LAN_PREFIX= CLAUDE_VM_LAN_PREFIX_FILE="$TMP/prefix" check_lan_prefix 2>&1) \
   && [[ "$out" != *"198.51.100"* ]]; then
  ok "check_lan_prefix passes a three-octet file, without printing it — $out"
else
  bad "prefix PASS" "rc=$? out='$out'"
fi
for case in absent empty malformed; do
  case $case in
    absent)    f="$TMP/no-prefix" ;;
    empty)     f="$TMP/prefix-empty";  printf '\n' >"$f" ;;
    malformed) f="$TMP/prefix-bad";    printf '192.0.2.0\n' >"$f" ;;
  esac
  out=$(LAN_PREFIX= CLAUDE_VM_LAN_PREFIX_FILE="$f" check_lan_prefix 2>&1); rc=$?
  if (( rc != 0 )) && [[ "$out" == *"$f"* ]]; then
    ok "check_lan_prefix fails on an $case file, naming it"
  else
    bad "prefix $case" "rc=$rc out='$out'"
  fi
done

# load_env exports a bad file's content as LAN_PREFIX; the verdict must still
# blame the file, which is where the fix goes.
out=$(LAN_PREFIX= CLAUDE_VM_ENV_FILE="$TMP/absent" CLAUDE_VM_LAN_PREFIX_FILE="$TMP/prefix-bad" zsh -c \
  ". '$LOADER' && load_env && check_lan_prefix" 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"$TMP/prefix-bad"* ]]; then
  ok "a bad prefix loaded from the file is blamed on the file"
else
  bad "prefix source" "rc=$rc out='$out'"
fi

# The playbooks' lookup must refuse what check_lan_prefix refuses: a value
# that is present but not three octets would otherwise template "10.1.2.3.15".
for v in "10.1.2.3" "  " "192.0.2."; do
  out=$(cd "$ANSIBLE" && LAN_PREFIX="$v" CLAUDE_VM_LAN_PREFIX_FILE="$TMP/no-prefix" \
    ansible localhost -i localhost, -c local --playbook-dir "$ANSIBLE" \
    -m ansible.builtin.debug -a 'msg={{ lan_prefix }}.15' 2>&1); rc=$?
  if (( rc != 0 )) && [[ "$out" == *"three octets"* ]]; then
    ok "group_vars refuses LAN_PREFIX='$v'"
  else
    bad "group_vars '$v'" "rc=$rc $(print -r -- "$out" | grep -m1 -E 'msg|ERROR')"
  fi
done
out=$(cd "$ANSIBLE" && LAN_PREFIX=192.0.2 ansible localhost -i localhost, -c local \
  --playbook-dir "$ANSIBLE" -m ansible.builtin.debug -a 'msg={{ lan_prefix }}.15' 2>&1)
if [[ "$out" == *'"msg": "192.0.2.15"'* ]]; then
  ok "group_vars builds <prefix>.15 from a good LAN_PREFIX"
else
  bad "group_vars good" "$(print -r -- "$out" | grep -m1 msg)"
fi

out=$(CLAUDE_VM_ENV_FILE="$TMP/full" CLAUDE_VM_LAN_PREFIX_FILE="$TMP/no-prefix" LAN_PREFIX= \
  "$ANSIBLE/scripts/preflight.sh" env 2>&1); rc=$?
if (( rc != 0 )) && [[ "$out" == *"FAIL"*"LAN prefix"* ]]; then
  ok "preflight fails on a missing LAN prefix"
else
  bad "preflight prefix FAIL" "rc=$rc $(print -r -- "$out" | grep -m1 -i 'prefix')"
fi

# No tracked file outside docs/ names a 192.168 address. The prefix is the
# one thing this public repo must not carry, and a script default is how it
# came back last time. docs/ is history; the publication rewrite clears it.
# git grep: rc 1 is "no match", anything else is "could not look".
leaks=$(git -C "$REPO" grep -nE '192\.168\.[0-9]{1,3}' -- . ':!docs' 2>&1); rc=$?
if (( rc == 1 )); then
  ok "no tracked file outside docs/ carries a 192.168 address"
elif (( rc == 0 )); then
  bad "address leak" "$(print -r -- "$leaks" | cut -d: -f1,2 | head -5 | tr '\n' ' ')"
else
  bad "address leak" "git grep could not run (rc=$rc) — nothing was checked: $leaks"
fi

# --- 7. it stays out of git -------------------------------------------------
if grep -qx '\.env' "$REPO/.gitignore"; then
  ok ".env is gitignored"
else
  bad ".gitignore" "does not list .env — the control node's file would be committed"
fi

print -r -- ""
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
