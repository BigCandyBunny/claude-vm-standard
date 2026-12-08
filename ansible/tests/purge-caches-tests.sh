#!/usr/bin/env zsh
# Tests for files/purge-caches.sh, the monthly cache purge update.yml runs.
#
# uv, apt-get and journalctl are stubs on PATH, and the apt archive is a temp
# directory, so every branch runs offline and on macOS as well as on the CI
# runner. What matters: the line says what was freed, nothing freed is an empty
# line (not a change), and a purge that failed is said, by name, with a
# non-zero exit, after the others still ran.
#
# Run: ansible/tests/purge-caches-tests.sh
set -uo pipefail

SCRIPT="${0:A:h}/../files/purge-caches.sh"
PASS=0
FAIL=0
ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/archives/partial"

# stub <name> <stdout> <rc> — a fake binary that records its arguments.
stub() {
  print -r -- "#!/bin/sh
echo \"\$*\" >> '$T/$1.args'
printf '%s\n' '$2'
exit $3" > "$T/bin/$1"
  chmod +x "$T/bin/$1"
}
# apt-get clean empties the archive, as the real one does.
print -r -- "#!/bin/sh
echo \"\$*\" >> '$T/apt-get.args'
rm -f '$T/archives/'*.deb
exit \${APT_RC:-0}" > "$T/bin/apt-get"
chmod +x "$T/bin/apt-get"

export PATH="$T/bin:/usr/bin:/bin"
export APT_ARCHIVES="$T/archives"
# The uv pass runs in the user's login shell on a VM (vm-428's UV_CACHE_DIR is
# set there). Here a plain sh, so bb's own profile cannot change PATH under us.
export PURGE_LOGIN_SHELL="sh -c"

run() { OUT=$("$SCRIPT" "$@" 2>&1); RC=$?; }

print -r -- "Tests for purge-caches.sh"
print -r -- ""

# --- uv ------------------------------------------------------------------------
stub uv 'Pruning cache at: /home/leif/.cache/uv
Removed 1234 files (4.2GiB)' 0
run uv
[[ $RC == 0 && "$OUT" == "uv 4.2GiB" ]] && ok "uv reports what it freed ($OUT)" || bad "uv freed" "rc=$RC out=$OUT"
[[ "$(cat "$T/uv.args")" == "cache prune" ]] && ok "uv runs 'cache prune', nothing stronger" || bad "uv args" "$(cat "$T/uv.args")"

stub uv 'Pruning cache at: /home/leif/.cache/uv
No unused entries found' 0
run uv
[[ $RC == 0 && -z "$OUT" ]] && ok "nothing to prune is an empty line" || bad "uv nothing" "rc=$RC out=$OUT"

stub uv 'error: failed to acquire the cache lock' 2
run uv
[[ $RC != 0 && "$OUT" == *"uv FAILED"*"cache lock"* ]] && ok "a failed prune is said, by name ($OUT)" || bad "uv failure" "rc=$RC out=$OUT"

# Once uv has exited, the watcher's sleep is killed before the watcher itself.
# A watcher that outlives its sleep can still mark a timeout that never
# happened, and the failed prune above then reads "skipped" with rc 0. That
# flaked the push gate once (2026-12-08). A pkill slow to return holds the
# window open, so the race is lost every run instead of now and then.
real_pkill=$(PATH=/usr/bin:/bin command -v pkill)
print -r -- "#!/bin/sh
$real_pkill \"\$@\"; sleep 1" > "$T/bin/pkill"; chmod +x "$T/bin/pkill"
run uv
[[ $RC != 0 && "$OUT" == *"uv FAILED"*"cache lock"* ]] && ok "a failed prune stays a failure when the watcher is slow to die ($OUT)" || bad "uv race" "rc=$RC out=$OUT"
rm -f "$T/bin/pkill"

# A uv process holding the cache makes the real `uv cache prune` wait for ever
# (verified with uv 0.12.3 on 2026-12-07), which would stall the serial patch
# run at this host. The stub waits the same way; the bound must end it.
print -r -- "#!/bin/sh
exec sleep 31" > "$T/bin/uv"; chmod +x "$T/bin/uv"
start=$SECONDS
PURGE_UV_TIMEOUT=2 run uv
took=$(( SECONDS - start ))
if [[ $RC == 0 && "$OUT" == "uv skipped: cache in use"* ]] && (( took < 10 )); then
  ok "a cache in use is skipped after the bound, not waited on ($OUT, ${took}s)"
else
  bad "uv bound" "rc=$RC out=$OUT took=${took}s"
fi
if pgrep -f "^sleep 31$" >/dev/null; then
  bad "uv bound" "the waiting uv was left running"; pkill -f "^sleep 31$"
else
  ok "the waiting uv is killed, not orphaned"
fi
PURGE_LOGIN_SHELL="no-such-shell -c" run uv
[[ $RC != 0 && "$OUT" == "uv FAILED"* ]] && ok "a missing login shell is a failure, not 'no uv' ($OUT)" || bad "no shell" "rc=$RC out=$OUT"

rm -f "$T/bin/uv"
run uv
[[ $RC == 0 && -z "$OUT" ]] && ok "a host without uv is not a failure" || bad "uv absent" "rc=$RC out=$OUT"

# dash's `command -v` exits 127 for a missing command, where zsh and bash exit
# 1. CI's /bin/sh is dash, and read the 127 as "no login shell" (2026-12-07).
# This shell answers as dash does, so the case also runs on macOS.
print -r -- '#!/bin/sh
sh -c "$2"; r=$?; [ "$r" = 1 ] && exit 127; exit "$r"' > "$T/bin/dashlike"; chmod +x "$T/bin/dashlike"
PURGE_LOGIN_SHELL="dashlike -c" run uv
[[ $RC == 0 && -z "$OUT" ]] && ok "no uv under a dash-like shell is not a failure either" || bad "uv absent, dash" "rc=$RC out=$OUT"

# --- apt and the journal -----------------------------------------------------
head -c 3145728 /dev/zero > "$T/archives/big.deb"
stub journalctl 'Vacuuming done, freed 0B of archived journals from /var/log/journal.
Vacuuming done, freed 612.0M of archived journals from /var/log/journal/9d3d.
Vacuuming done, freed 0B of archived journals from /run/log/journal.' 0
run system 500M
[[ $RC == 0 && "$OUT" == "apt 3M, journal 612.0M" ]] && ok "apt and journal report what they freed ($OUT)" || bad "system freed" "rc=$RC out=$OUT"
[[ "$(cat "$T/journalctl.args")" == "--vacuum-size=500M" ]] && ok "the journal is vacuumed to the size given" || bad "journal args" "$(cat "$T/journalctl.args")"
[[ "$(cat "$T/apt-get.args")" == "clean" ]] && ok "apt-get runs 'clean'" || bad "apt args" "$(cat "$T/apt-get.args")"

stub journalctl 'Vacuuming done, freed 0B of archived journals from /var/log/journal.' 0
run system 500M
[[ $RC == 0 && -z "$OUT" ]] && ok "nothing to clear is an empty line" || bad "system nothing" "rc=$RC out=$OUT"

head -c 3145728 /dev/zero > "$T/archives/big.deb"
stub journalctl 'Failed to open /var/log/journal: Permission denied' 1
run system 500M
[[ $RC != 0 && "$OUT" == "apt 3M, journal FAILED"* ]] && ok "a failed vacuum is said, and apt still ran ($OUT)" || bad "journal failure" "rc=$RC out=$OUT"

run bogus
[[ $RC == 2 ]] && ok "an unknown mode is refused" || bad "bad mode" "rc=$RC out=$OUT"
run system
[[ $RC == 2 ]] && ok "system without a journal size is refused" || bad "no size" "rc=$RC out=$OUT"

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
