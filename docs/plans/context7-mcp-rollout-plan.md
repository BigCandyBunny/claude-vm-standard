# Rollout plan — Context7 MCP on every Claude VM

Registers the hosted Context7 MCP server (`https://mcp.context7.com/mcp`, HTTP transport, no API
key) at **user scope** on the nine `claude_vms`, and makes `verify.yml` prove it stays there. Branch
`feat/context7-mcp`. **Run on 2026-11-15; the result is under *Outcome* at the end.**

## Why it is a play task, not a file

User-scope MCP servers live in `~/.claude.json` (`mcpServers`), not in `~/.claude/settings.json`.
`~/.claude.json` is per-machine state that Claude Code rewrites constantly, so it is neither in
`claude-config` nor something `merge_settings.py` should touch. The deploy registers the server
through the CLI, the same way it already installs `pyright-lsp`: probe (`claude mcp get context7`,
rc 1 when absent, rc 0 when present — measured on bb), then `claude mcp add` only when absent. A
second run reports `changed=0`.

Context7 is read-only, so the `guard.py` matchers (`Write|Edit|MultiEdit|NotebookEdit`, `Bash`)
need no `mcp__.*` extension for it.

## Scope

Measured 2026-11-15 from bb (`ansible/scripts/preflight.sh`, 21 checks, ALL PASS; the rest by
`ansible claude_vms -m shell -a "zsh -lc 'claude --version; claude mcp get context7; curl … initialize'"`):

| Host | IP | Claude Code | context7 now | endpoint reachable |
| --- | --- | --- | --- | --- |
| vm-420 | 192.0.2.20 | 2.1.325 | absent (rc=1) | http=200 |
| vm-421 | 192.0.2.21 | 2.1.325 | absent | 200 |
| vm-222 | 192.0.2.22 | 2.1.325 | absent | 200 |
| vm-423 | 192.0.2.23 | 2.1.325 | absent | 200 |
| vm-224 | 192.0.2.24 | 2.1.325 | absent | 200 |
| vm-225 | 192.0.2.25 | 2.1.325 | absent | 200 |
| vm-428 | 192.0.2.28 | 2.1.325 | absent | 200 |
| vm-229 | 192.0.2.29 | 2.1.325 | absent | 200 |
| vm-230 | 192.0.2.30 | 2.1.325 | absent | 200 |

Outside the playbook: bb (192.0.2.15) — **already registered** 2026-11-15 by hand, `claude mcp get
context7` → `✔ Connected`. bb-laptop (192.0.2.16) — not checked; `~/.claude.json` is not in
`claude-config`, so it needs the same one-line add by hand.

The only file the deploy changes on a VM is `~/.claude.json`, through the CLI.

## The code (phase 0, test-first)

1. **Red** — new `ansible/tests/test_deploy_mcp.py`, in `make check`:
   - deploy play `vars.mcp_servers` is exactly `[{name: context7, url: https://mcp.context7.com/mcp}]`;
   - `verify.yml` `vars.mcp_servers` equals the deploy's (one list, two declarations that must agree —
     the same shape as `test_verify_forbids_exactly_the_env_overrides_the_deploy_prunes`);
   - the deploy has a `claude mcp get` probe with `changed_when: false`, `check_mode: false`, and an
     add task carrying `--scope user --transport http`, skipped in check mode and when the probe rc is 0;
   - `verify.yml` has an assert on each server's `claude mcp get` output naming its URL.
2. **Green** — the two deploy tasks after `Install pyright-lsp`, looped over `mcp_servers`; the
   verify probe + assert; `mcp_servers` in both plays' `vars`.
3. README and `CLAUDE.md` §2 list the new suite and the MCP registration (`house/git.md` README sync).
4. `make check` rc=0; adversary review (required by `[review]` for `ansible/*.yml`).

## Phases

| # | Phase | Hosts | Command | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Land the code | none | the above on `feat/context7-mcp`, PR, CI green, squash-merge, `git pull --ff-only` on bb | `make check` rc=0 on `main` | revert the merge |
| 1 | Preflight | all | `ansible/scripts/preflight.sh` | ALL PASS table | — |
| 2 | Canary, dry | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420 --check --diff` | the add task is skipped (check mode), nothing else changes | nothing written |
| 3 | Canary, real | vm-420 | `ansible-playbook deploy-claude-standard.yml --limit vm-420` | `ansible-playbook verify.yml --limit vm-420` green incl. the new assert; `ssh vm-420 "zsh -lc 'claude mcp get context7'"` → `✔ Connected` | `ansible vm-420 -m shell -a "zsh -lc 'claude mcp remove context7 -s user'"` |
| 4 | Fleet | the other 8 | `ansible-playbook deploy-claude-standard.yml` | `ansible-playbook verify.yml` green on 9; a second deploy reports `changed=0` | the same `mcp remove`, on `claude_vms` |
| 5 | Close the loop | bb | `make check-all`; `launchctl kickstart -k gui/$(id -u)/no.justresults.vm-verify` | `~/.vm-verify-status` is `OK`, mtime today | — |
| 6 | Laptop | bb-laptop | `ssh bb-laptop "zsh -lc 'claude mcp add --scope user --transport http context7 https://mcp.context7.com/mcp'"` | `ssh bb-laptop "zsh -lc 'claude mcp get context7'"` → `✔ Connected` | `claude mcp remove context7 -s user` there |

## Decisions

- **Verify asserts registration and URL, not `✔ Connected`.** Connection depends on Upstash; asserting
  it would let a third-party outage turn the Monday verify and the watchdog red over nothing on the
  estate. A wrong or missing registration still fails loudly.
- **Hosted endpoint, not `npx @upstash/context7-mcp@4.7.0`.** No third-party code runs on the VMs and
  nothing to pin; the cost is a dependency on Upstash's uptime and their free-tier rate limit.

## Assumptions not verified by a command

1. A Claude Code session running on a VM during the deploy could rewrite `~/.claude.json` from its own
   in-memory copy and drop the entry. Not tested. Phase 4's `verify.yml` would catch it after the
   fact; the second deploy re-adds it.
2. The free tier's rate limit is enough for ten hosts sharing one public IP. Not measured.
3. bb-laptop's Claude Code supports `mcp add --transport http`. Not checked; it did on bb and all nine VMs.

## Outcome (2026-11-15)

| # | Result |
| --- | --- |
| 0 | PR #78 squash-merged as `8fd05b2`; CI Gate pass (2m02s); `make check` rc=0 on `main`. Adversary GO; minors 1 and 3 fixed in the PR. |
| 1 | `preflight.sh` ALL PASS. |
| 2 | vm-420 `--check`: changed=0, add skipped — check mode cannot show a pending registration (known, accepted). |
| 3 | vm-420: add `changed`; second deploy changed=0; `verify.yml --limit vm-420` ok=71 failed=0; `claude mcp get context7` → `✔ Connected`. |
| 4 | Fleet: changed=1 on the 7 remaining hosts, changed=2 on vm-222 (the second change not identified, not the MCP add; rerun changed=0), failed=0 everywhere. Second deploy changed=0 on 9; `verify.yml` failed=0 on 9. |
| 5 | `make check-all` rc=0; `~/.vm-verify-status` = `OK 2026-11-15 14:14 · 9 hosts, 0 failed`. |
| 6 | Done. bb-laptop was on Wi-Fi (192.0.2.120), so 192.0.2.16 (its wired address) did not answer and `~/.ssh/config` fell back to its tailnet address 100.64.0.16. Run with `~/.local/bin/claude` directly — its login shell is bash, so the plan's `zsh -lc` fails there. Claude Code 2.1.292; `claude mcp get context7` → `✔ Connected`. |

Correction (2026-11-16): this section first recorded phase 6 as not done and the `bb-laptop` alias
as pointing at another machine, "omarchy". Wrong: omarchy is bb-laptop's hostname. Its tailnet
ED25519 key, `SHA256:qZLW3hYJ…LiE`, is the key `known_hosts` holds for 192.0.2.16, and the
fallback's `HostKeyAlias 192.0.2.16` would have refused anything else. The `golden_author_hosts`
checks of bb-laptop have been checking the right machine.
