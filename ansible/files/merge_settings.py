#!/usr/bin/env python3
"""Merge the settings standard into a host's settings.json, and prune what it retired.

    merge_settings.py --standard FILE [--prune-key PATH]... [--prune-hook TEXT]...

Reads the host's settings.json on stdin and writes the merged object to stdout.

Why this is not Jinja any more. Until 2026-10-10 the deploy did
`vm_settings | combine(standard_settings, recursive=True)` inline. A merge can
only add, so a host kept for ever whatever it had once been given: vm-222 carried
a SessionStart hook wired to a script that did not exist through every deploy.
And the merge had no test at all — only `--syntax-check`.

The rules, unchanged from the Jinja it replaces: a key the standard names wins;
dicts merge key by key; lists are REPLACED, not concatenated; anything the
standard does not name survives. Then the prune, which is new: an explicit list,
never a heuristic, because "delete what the standard does not know" would take a
host's own plugins and marketplaces with it.

Stdlib-only, like inventory/proxmox_tag.py and for the same reason: it runs
under whatever python3 the control node resolves.

Author: Leif Naess
"""

from __future__ import annotations

import argparse
import copy
import json
import sys
from collections.abc import Iterator, Sequence
from typing import Any


def _combine(base: dict[str, Any], over: dict[str, Any]) -> dict[str, Any]:
    """Recursive dict merge: `over` wins, dicts merge, everything else is replaced."""
    out = dict(base)
    for key, value in over.items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = _combine(out[key], value)
        else:
            out[key] = copy.deepcopy(value)
    return out


def _has_path(obj: dict[str, Any], path: str) -> bool:
    node: Any = obj
    for part in path.split("."):
        if not isinstance(node, dict) or part not in node:
            return False
        node = node[part]
    return True


def _delete_path(obj: dict[str, Any], path: str) -> None:
    *parents, leaf = path.split(".")
    node: Any = obj
    for part in parents:
        node = node.get(part) if isinstance(node, dict) else None
    if isinstance(node, dict):
        node.pop(leaf, None)


def _commands(settings: dict[str, Any]) -> Iterator[str]:
    hooks = settings.get("hooks")
    for groups in hooks.values() if isinstance(hooks, dict) else ():
        for group in groups if isinstance(groups, list) else ():
            for entry in group.get("hooks", []) if isinstance(group, dict) else ():
                if isinstance(entry, dict) and isinstance(entry.get("command"), str):
                    yield entry["command"]


def _prune_hooks(settings: dict[str, Any], needles: Sequence[str]) -> None:
    """Drop every hook whose command names a needle, then whatever that emptied."""
    hooks = settings.get("hooks")
    if not needles or not isinstance(hooks, dict):
        return
    for event in list(hooks):
        groups = hooks[event]
        if not isinstance(groups, list):
            continue
        kept_groups = []
        for group in groups:
            if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                kept_groups.append(group)
                continue
            kept = [
                entry
                for entry in group["hooks"]
                if not any(n in str(entry.get("command", "")) for n in needles)
            ]
            if kept:
                kept_groups.append({**group, "hooks": kept})
        if kept_groups:
            hooks[event] = kept_groups
        else:
            del hooks[event]


def merge(
    host: dict[str, Any],
    standard: dict[str, Any],
    prune_keys: Sequence[str] = (),
    prune_hooks: Sequence[str] = (),
) -> dict[str, Any]:
    """Return the host's settings with the standard merged in and retired keys gone.

    Args:
        host: The host's current settings.json, parsed.
        standard: settings.standard.json, parsed.
        prune_keys: Dotted key paths to delete (e.g. 'autoMode').
        prune_hooks: Substrings; any hook whose command contains one is removed.

    Returns:
        A new dict. Neither argument is modified.

    Raises:
        ValueError: A prune names something the standard itself ships. The prune
            runs after the merge, so it would unship that key on every host.

    Author: Leif Naess
    """
    for path in prune_keys:
        if _has_path(standard, path):
            raise ValueError(f"prune key {path!r} is shipped by the standard")
    for needle in prune_hooks:
        clash = [c for c in _commands(standard) if needle in c]
        if clash:
            raise ValueError(
                f"prune hook {needle!r} matches a hook the standard ships: {clash[0]}"
            )

    merged = _combine(copy.deepcopy(host), standard)
    for path in prune_keys:
        _delete_path(merged, path)
    _prune_hooks(merged, prune_hooks)
    return merged


def main(argv: Sequence[str] | None = None) -> int:
    """Merge stdin with --standard and print the result.

    Author: Leif Naess
    """
    parser = argparse.ArgumentParser(
        description="Merge the settings standard into a host's settings.json."
    )
    parser.add_argument("--standard", required=True)
    parser.add_argument("--prune-key", action="append", default=[])
    parser.add_argument("--prune-hook", action="append", default=[])
    args = parser.parse_args(argv)

    with open(args.standard, encoding="utf-8") as handle:
        standard = json.load(handle)
    # No fallback to {} here: stdin that is not a JSON object stops the play.
    # The play passes {} itself, and only for a host with no settings.json.
    host = json.load(sys.stdin)
    for name, value in (("--standard", standard), ("stdin", host)):
        if not isinstance(value, dict):
            raise SystemExit(f"{name} is not a JSON object: {type(value).__name__}")

    merged = merge(host, standard, args.prune_key, args.prune_hook)
    json.dump(merged, sys.stdout, indent=4, sort_keys=True)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
