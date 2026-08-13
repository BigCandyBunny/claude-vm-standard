#!/bin/zsh
# Tests for the watchdog's justresults.no analytics checks.
#
# The point of these checks is not the visitor number — it is that the number
# can be trusted. A beacon that stops loading leaves Plausible healthy and
# collecting nothing, and the dashboard then reads zero, which is
# indistinguishable from a quiet week. So what is tested hardest here is the
# failure direction: does each check actually go red when its thing is broken.
#
# Functions are EXTRACTED from estate-watchdog.sh rather than copied, so these
# cannot drift from the code they test.
#
# Usage: ansible/tests/analytics-watchdog-tests.sh
set -uo pipefail

WATCHDOG="$(dirname "$0")/../scripts/estate-watchdog.sh"
PASS=0
FAIL=0

# Real defaults, then overridden per-case to exercise the failure paths.
PLAUSIBLE_URL="${WATCHDOG_PLAUSIBLE_URL:-https://analytics.justresults.no}"
PLAUSIBLE_SITE="${WATCHDOG_PLAUSIBLE_SITE:-justresults.no}"
PLAUSIBLE_BEACON="${WATCHDOG_PLAUSIBLE_BEACON:-/js/script.tagged-events.outbound-links.js}"
PLAUSIBLE_TOKEN_FILE="${WATCHDOG_PLAUSIBLE_TOKEN_FILE:-$HOME/.config/plausible-token}"

for fn in check_analytics_beacon check_analytics_wired check_analytics_stats; do
  eval "$(sed -n "/^${fn}() {/,/^}/p" "$WATCHDOG")"
  typeset -f "$fn" >/dev/null || { print -r -- "could not extract $fn"; exit 1; }
done

ok()  { print -r -- "  ok    $1"; PASS=$((PASS + 1)); }
bad() { print -r -- "  FAIL  $1 — $2"; FAIL=$((FAIL + 1)); }

# --- 1. the live beacon is reachable --------------------------------------
out=$(check_analytics_beacon 2>&1); rc=$?
if (( rc == 0 )); then ok "live beacon reachable ($out)"
else bad "live beacon reachable" "rc=$rc out=$out"; fi

# --- 2. an unreachable analytics host FAILS -------------------------------
# The direction that matters. A check that cannot go red is decoration.
out=$(PLAUSIBLE_URL="https://analytics.invalid-$$.example" check_analytics_beacon 2>&1); rc=$?
if (( rc == 1 )); then ok "an unreachable analytics host fails"
else bad "an unreachable analytics host fails" "rc=$rc out=$out"; fi

# --- 3. a 404 beacon path FAILS -------------------------------------------
# What a Plausible upgrade that renames the script variant would look like.
out=$(PLAUSIBLE_BEACON="/js/no-such-script-$$.js" check_analytics_beacon 2>&1); rc=$?
if (( rc == 1 )) && [[ "$out" == *404* ]]; then ok "a missing beacon path fails ($out)"
else bad "a missing beacon path fails" "rc=$rc out=$out"; fi

# --- 4. the live site still references the beacon -------------------------
out=$(check_analytics_wired 2>&1); rc=$?
if (( rc == 0 )); then ok "site still loads the beacon ($out)"
else bad "site still loads the beacon" "rc=$rc out=$out"; fi

# --- 5. a site NOT loading the beacon FAILS -------------------------------
# The silent killer: Plausible is fine, the page just stopped calling it.
# example.com stands in for a deploy that dropped the script tag.
out=$(PLAUSIBLE_SITE="example.com" check_analytics_wired 2>&1); rc=$?
if (( rc == 1 )); then ok "a page without the beacon fails"
else bad "a page without the beacon fails" "rc=$rc out=$out"; fi

# --- 6. stats: only meaningful with a key ---------------------------------
if [[ -r "$PLAUSIBLE_TOKEN_FILE" ]]; then
  out=$(check_analytics_stats 2>&1); rc=$?
  if (( rc == 0 )) && [[ "$out" == *visitors* ]]; then ok "stats returned ($out)"
  else bad "stats returned" "rc=$rc out=$out"; fi

  # Both file shapes must work. The file was written as PLAUSIBLE_TOKEN=... —
  # the natural .env habit — and a KEY= prefix smuggled into the Authorization
  # header comes back as a 401, indistinguishable from a genuinely bad token.
  real=$(sed -E -e "s/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=//" -e "s/[[:space:]]+$//" \
           "$PLAUSIBLE_TOKEN_FILE" | head -1)
  tmp=$(mktemp); print -r -- "$real" >"$tmp"
  out=$(PLAUSIBLE_TOKEN_FILE="$tmp" check_analytics_stats 2>&1); rc=$?
  rm -f "$tmp"
  if (( rc == 0 )) && [[ "$out" == *visitors* ]]; then
    ok "a bare-token file works as well as KEY=value"
  else
    bad "a bare-token file works" "rc=$rc out=$out"
  fi

  # A bad token must FAIL, never parse to zero.
  tmp=$(mktemp); print -r -- "not-a-real-token" >"$tmp"
  out=$(PLAUSIBLE_TOKEN_FILE="$tmp" check_analytics_stats 2>&1); rc=$?
  rm -f "$tmp"
  if (( rc == 1 )); then ok "a rejected token fails rather than reading as 0 visitors"
  else bad "a rejected token fails" "rc=$rc out=$out"; fi
else
  print -r -- "  skip  stats cases — no API key at $PLAUSIBLE_TOKEN_FILE"
fi

print -r -- ""
print -r -- "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
