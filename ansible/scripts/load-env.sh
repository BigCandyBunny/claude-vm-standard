# The control node's .env — sourced, never executed, by bash and zsh alike.
#
#   . "<scripts>/load-env.sh" && load_env
#
# .env sits at the repo root, is gitignored, and exists on bb only. It holds
# what is a fact about THIS machine or was declared in more than one script:
# where the golden checkout is, who authors the standard, the host floor, the
# Proxmox endpoint. .env.example is the tracked list of its keys. What defines
# the standard for the fleet is not in it and must not be — that is
# files/settings.standard.json, which is reviewed, deployed and read back.
#
# Why a file at all: launchd hands a job no environment, so a value exported in
# a login shell reaches `ansible-playbook` typed by hand and none of the five
# scheduled agents. Sourcing one file from every wrapper is what makes the two
# agree.
#
# Two halves, deliberately unequal. load_env is QUIET about a missing file:
# every consumer keeps a tracked default, and a watchdog that cannot start
# because a convenience file is gone is the worse failure. check_env_file is
# the LOUD half — preflight and the estate watchdog both call it — because
# "fell back to the defaults" is otherwise indistinguishable from "read .env".
#
# Precedence in every consumer: its own override (PREFLIGHT_*, WATCHDOG_*,
# VM_VERIFY_* — what the tests steer by) > .env > the tracked default.
#
# Author: Leif Naess

# Resolved when sourced: inside a function zsh's %x names the function's file
# only by accident of FUNCTION_ARGZERO, and bash has no such doubt. eval keeps
# the zsh spelling away from bash's parser.
if [ -n "${ZSH_VERSION:-}" ]; then
  eval '_load_env_dir=${${(%):-%x}:A:h}'
else
  _load_env_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
fi
_load_env_root=$(cd "$_load_env_dir/../.." && pwd -P)

# CLAUDE_VM_ENV_FILE is for the tests, which point it at a fixture.
env_file_path() {
  printf '%s\n' "${CLAUDE_VM_ENV_FILE:-$_load_env_root/.env}"
}

env_example_path() {
  printf '%s\n' "$_load_env_root/.env.example"
}

# The LAN prefix (first three octets) is NOT a .env key: proxmox-estate reads
# the same file, beside ~/.config/pve-token, and one fact lives in one place.
# The repo is public and the prefix is not, so no consumer has a tracked
# default for it. CLAUDE_VM_LAN_PREFIX_FILE is for the tests.
lan_prefix_file() {
  printf '%s\n' "${CLAUDE_VM_LAN_PREFIX_FILE:-$HOME/.config/lan-prefix}"
}

load_env() {
  _load_env_file=$(env_file_path)
  if [ -r "$_load_env_file" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$_load_env_file"
    set +a
  fi
  # A LAN_PREFIX already in the environment wins; quiet like the .env half.
  if [ -z "${LAN_PREFIX:-}" ] && [ -r "$(lan_prefix_file)" ]; then
    LAN_PREFIX=$(tr -d ' \t\r\n' <"$(lan_prefix_file)")
    export LAN_PREFIX
  fi
  return 0
}

# check_lan_prefix — the loud half for the prefix. It does not print the value:
# a verdict needs the source and the fix, not the secret, and preflight output
# is pasted into chats.
check_lan_prefix() {
  _clp_file=$(lan_prefix_file)
  _clp_value="${LAN_PREFIX:-}"
  _clp_from="LAN_PREFIX"
  # load_env exports the file's content as LAN_PREFIX: blame the file then,
  # because that is where the fix goes.
  if [ -n "$_clp_value" ] && [ -r "$_clp_file" ] && \
     [ "$_clp_value" = "$(tr -d ' \t\r\n' <"$_clp_file")" ]; then
    _clp_from="$_clp_file"
  fi
  if [ -z "$_clp_value" ]; then
    _clp_from="$_clp_file"
    [ -r "$_clp_file" ] || { echo "missing: $_clp_file — no address can be built. Write the first three octets to it"; return 1; }
    _clp_value=$(tr -d ' \t\r\n' <"$_clp_file")
  fi
  if ! printf '%s\n' "$_clp_value" | grep -Eqx '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}'; then
    echo "unusable prefix in $_clp_from — it must be exactly three octets ($_clp_file)"
    return 1
  fi
  echo "three octets, from $_clp_from"
}

_env_keys() {
  sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' "$1" | sort -u
}

# check_env_file [env] [example] — one line of verdict, non-zero on any gap.
check_env_file() {
  _cef_env="${1:-$(env_file_path)}"
  _cef_example="${2:-$(env_example_path)}"
  [ -r "$_cef_example" ] || { echo "no example to compare with at $_cef_example"; return 1; }
  [ -r "$_cef_env" ] || {
    echo "missing: $_cef_env — every consumer is running on its tracked default. cp $_cef_example $_cef_env"
    return 1
  }
  _cef_want=$(_env_keys "$_cef_example")
  # Two keyless files compare equal; that is not agreement.
  [ -n "$_cef_want" ] || { echo "$_cef_example declares no key — nothing was compared"; return 1; }
  _cef_have=$(_env_keys "$_cef_env")
  _cef_lacks=$(printf '%s\n' "$_cef_want" | grep -vxF -e "$_cef_have" | tr '\n' ' ')
  _cef_extra=$(printf '%s\n' "$_cef_have" | grep -vxF -e "$_cef_want" | tr '\n' ' ')
  if [ -n "${_cef_lacks% }" ] || [ -n "${_cef_extra% }" ]; then
    echo "$_cef_env disagrees with .env.example${_cef_lacks:+ — lacks: ${_cef_lacks% }}${_cef_extra:+ — not in the example: ${_cef_extra% }}"
    return 1
  fi
  echo "$(printf '%s\n' "$_cef_want" | wc -l | tr -d ' ') keys, as .env.example declares"
}
