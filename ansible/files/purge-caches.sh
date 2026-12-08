#!/bin/sh
# purge-caches.sh — the monthly cache purge, run on each VM by update.yml.
#
#   purge-caches.sh uv              as the login user: uv cache prune
#   purge-caches.sh system <size>   as root: apt-get clean, journal vacuumed to <size>
#
# Prints ONE line saying what was freed ("uv 4.2GiB", "apt 3M, journal 612.0M"),
# or nothing when nothing was, so update.yml can report the size and stay
# changed=0 on a quiet month. A purge that fails is named in that line
# ("journal FAILED: ...") and the exit is 1, after the other purges have run.
#
# Measured 2026-12-07, which is why each is here: uv caches of 13G on vm-222
# and 8.8G on vm-428, journals up to 1.1G, apt archives up to 569M. All three
# are safe to drop: uv refetches what a lockfile needs, apt what it installs,
# and the journal keeps the newest <size>. `uv cache prune` removes only unused
# entries, never `uv cache clean`.
#
# Author: Leif Naess
set -u

ARCHIVES="${APT_ARCHIVES:-/var/cache/apt/archives}"
# The uv pass runs in the user's login shell, because that is where PATH reaches
# ~/.local/bin and where vm-428 sets UV_CACHE_DIR=/mnt/fast10/uv-cache. A plain
# sh would prune an empty ~/.cache/uv and report nothing to do.
LOGIN_SHELL="${PURGE_LOGIN_SHELL:-zsh -lc}"
# `uv cache prune` WAITS, without limit, while any other uv process holds the
# cache ("Cache is currently in-use, waiting for other uv processes to
# finish"). update.yml runs serial: 1 with no timeout, so an unbounded wait here
# would stall the patch run at this host and leave every later host unpatched.
# Past the bound the prune is skipped and said so; never --force, which can
# delete an environment a running process is using.
UV_TIMEOUT="${PURGE_UV_TIMEOUT:-300}"

freed=""
rc=0
add() { freed="${freed:+$freed, }$1"; }

case "${1:-}" in
  uv)
    # The shell first, by name: a missing zsh must be a failure, not "no uv".
    # Not by the exit code of the lookup below, which differs by shell (dash
    # exits 127 for a missing command, zsh and bash 1).
    command -v "${LOGIN_SHELL%% *}" >/dev/null 2>&1 || {
      echo "uv FAILED: the login shell ($LOGIN_SHELL) did not run"; exit 1; }
    $LOGIN_SHELL 'command -v uv' >/dev/null 2>&1 || exit 0   # no uv on this host
    log=$(mktemp)
    # `exec`, so $pid is uv itself and the kill reaches it, not a shell around it.
    $LOGIN_SHELL 'exec uv cache prune' >"$log" 2>&1 &
    pid=$!
    # `kill -0` first: once uv has exited and been waited for, the sleep below
    # is killed before the watcher is, and a watcher that outlives it must not
    # mark a timeout that never happened (that read a failed prune as skipped).
    ( sleep "$UV_TIMEOUT"; kill -0 "$pid" || exit 0
      touch "$log.timeout"; kill "$pid" ) >/dev/null 2>&1 &
    watcher=$!
    # The braces swallow only the shell's own "Terminated" job notices, which
    # would otherwise land in the line update.yml reports; uv's output is in $log.
    {
      wait "$pid"
      prc=$?
      pkill -P "$watcher"
      kill "$watcher"
      wait "$watcher"
    } 2>/dev/null
    out=$(cat "$log")
    if [ -e "$log.timeout" ]; then
      add "uv skipped: cache in use after ${UV_TIMEOUT}s (another uv process holds it)"
    elif [ "$prc" -eq 0 ]; then
      size=$(printf '%s\n' "$out" | sed -n 's/^Removed .*(\(.*\))$/\1/p')
      [ -n "$size" ] && add "uv $size"
    else
      add "uv FAILED: $(printf '%s\n' "$out" | tail -n 1)"; rc=1
    fi
    rm -f "$log" "$log.timeout"
    ;;
  system)
    [ -n "${2:-}" ] || { echo "usage: $0 system <journal size>" >&2; exit 2; }
    before=$(du -sk "$ARCHIVES" 2>/dev/null | cut -f1)
    if apt-get clean; then
      after=$(du -sk "$ARCHIVES" 2>/dev/null | cut -f1)
      mb=$(( (${before:-0} - ${after:-0}) / 1024 ))
      [ "$mb" -gt 0 ] && add "apt ${mb}M"
    else
      add "apt FAILED: apt-get clean exited non-zero"; rc=1
    fi
    if out=$(journalctl --vacuum-size="$2" 2>&1); then
      size=$(printf '%s\n' "$out" | sed -n 's/.*freed \([^ ]*\) of.*/\1/p' | grep -v '^0B$' | paste -sd+ -)
      [ -n "$size" ] && add "journal $size"
    else
      add "journal FAILED: $(printf '%s\n' "$out" | tail -n 1)"; rc=1
    fi
    ;;
  *)
    echo "usage: $0 uv | system <journal size>" >&2
    exit 2
    ;;
esac

[ -n "$freed" ] && printf '%s\n' "$freed"
exit "$rc"
