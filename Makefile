# Gate targets — Ansible.
#
# `check` is THE gate: ci.yml runs it, and so does the `guard.py ci` pre-push
# hook via [ci] gate in .claude/guard.toml. One list, two callers.
#
# Order matters. lint first (cheapest, catches typos before anything executes),
# then syntax-check, then the test suites — slowest and most informative last.
#
# > overrides house/python.md: no uv, no pyproject.toml, plain python3.
# > The repo's own CLAUDE.md §4 explains why — inventory/proxmox_tag.py is run by
# > Ansible as a dynamic-inventory script under whatever python3 the control node
# > resolves, and a test asserts it stays stdlib-only. `uv run --frozen` cannot
# > apply to a file that must work without a virtualenv.
.PHONY: check lint syntax test deps check-fleet check-all

check: lint syntax test

# --- the gate's parts ------------------------------------------------------

lint:
	cd ansible && ansible-lint

syntax:
	cd ansible && for p in *.yml; do \
	  [ "$$p" = "requirements.yml" ] && continue; \
	  echo "--- $$p"; \
	  ansible-playbook "$$p" --syntax-check >/dev/null || exit 1; \
	done

# Only the suites a machine with no fleet access can run. Every one of these
# builds its own fixture and asserts against the REAL artifact.
test:
	python3 -m pytest ansible/tests/test_proxmox_tag.py ansible/tests/test_insights_summary.py ansible/tests/test_update_playbook.py ansible/tests/test_lazy_lock.py ansible/tests/test_claude_update_playbook.py ansible/tests/test_merge_settings.py ansible/tests/test_deploy_mirror.py ansible/tests/test_deploy_memory.py ansible/tests/test_deploy_floor.py ansible/tests/test_deploy_mcp.py ansible/tests/test_verify_sshself_smoke.py ansible/tests/test_author_hosts.py ansible/tests/test_vm_usage.py ansible/tests/test_disk_check.py ansible/tests/test_host_contract.py ansible/tests/test_interpreter_pin.py ansible/tests/test_fleet_known_hosts.py ansible/tests/test_gh_standard.py ansible/tests/test_vm_isolation.py -q
	ansible/tests/shell-negative-tests.sh
	ansible/tests/devtools-negative-tests.sh
	ansible/tests/gh-current-tests.sh
	ansible/tests/digest-negative-tests.sh
	ansible/tests/openrouter-credit-tests.sh
	ansible/tests/disk-check-tests.sh
	ansible/tests/host-contract-tests.sh
	ansible/tests/purge-caches-tests.sh
	ansible/tests/vm-verify-tests.sh
	ansible/tests/watchdog-findings-tests.sh
	ansible/tests/authoring-host-tests.sh
	ansible/tests/preflight-negative-tests.sh
	ansible/tests/tradeflow-bars-tests.sh
	ansible/tests/agent-coverage-tests.sh
	ansible/tests/env-file-tests.sh
	ansible/tests/watchdog-catchup-tests.sh
	ansible/tests/aios-briefing-tests.sh
	ansible/tests/aios-backup-pull-tests.sh
	ansible/tests/aios-mirror-dir-tests.sh
	ansible/tests/watchdog-digest-tests.sh
	ansible/tests/watchdog-golden-cron-tests.sh

deps:
	cd ansible && ansible-galaxy collection install -r requirements.yml

# --- what CI structurally cannot run ---------------------------------------
#
# These are excluded from `check` by NAME, not by silence, because each needs
# something a GitHub runner does not have. Run them from the MacMini.
#
#   negative-tests.sh     needs the golden checkout at
#                         ~/Claude-Workspace/sources/claude-config — a separate
#                         private repo, and the fixture is built by copying out
#                         of it.
#   claude-version-tests.sh
#                         ssh's to live VMs and asserts an unreachable host
#                         FAILS. On a runner every host is unreachable, so it
#                         would fail for the one reason that proves nothing.
#   insights-negative-tests.sh
#                         macOS-only, in two independent ways, both confirmed by
#                         the first CI run rather than assumed: the script it
#                         exercises (scripts/insights-report.sh) hardcodes
#                         /Users/leifnaess/.local/bin/claude, and the test itself
#                         uses BSD `sed -i ''`, which GNU sed reads as a filename
#                         ("sed: can't read s|^REPORT_DIR=..."). Its portable
#                         half left on 2026-08-14 for digest-negative-tests.sh,
#                         which is in `check` above; the 5 runner cases that
#                         remain here still cannot run on a runner.
#
# `check-all` is what to run before a release or after touching verify.yml.
check-fleet:
	ansible/tests/negative-tests.sh
	ansible/tests/claude-version-tests.sh
	ansible/tests/insights-negative-tests.sh

check-all: check check-fleet
