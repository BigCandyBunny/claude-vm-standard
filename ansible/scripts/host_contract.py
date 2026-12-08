#!/usr/bin/env python3
"""The per-host contract: what must be true on each VM, read live.

host_contract.json declares, per host, the ports that must listen, the units
that must be active, the timers whose last run must be recent and successful,
and the containers that must be running. A host that declares none of these
must say why. The watchdog asks this module for one probe per host, runs it
over ssh, and pipes the answer back here to be judged:

    host_contract.py hosts                      # "name<TAB>octet<TAB>user" per host
    host_contract.py probe vm-222 | ssh leif@<lan>.22 bash -s \\
        | host_contract.py judge vm-222        # "verdict<TAB>label<TAB>evidence"

Every host is also swept for failed units it did not declare, which are a
note: worth saying, not yet declared to matter.

Two properties are the reason this exists. A probe that did not finish raises
instead of reading as a host with nothing wrong: the probe brackets itself with
BEGIN and END, every declared object must appear in it, and a command that
failed on the host says so in an `error` line rather than printing nothing. And
a failed timer's evidence names the run's start time and its innermost error,
so a new failed run is a new finding even when the error text repeats. On
2026-12-08 the old check reported a new fault (IB Gateway down) as a 3-day-old
repeat of a different one, because its text had not changed.

Runs under the watchdog's pinned /opt/homebrew/bin/python3.13 on bb, stdlib
only, for the same reason as disk_check.py: launchd hands the
watchdog no virtualenv.

Author: Leif Naess
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path
from typing import Any

Finding = tuple[str, str, str]  # (verdict, label, evidence)

DEFAULT_CONTRACT = Path(__file__).resolve().parent / "host_contract.json"
DECLARATIONS = ("ports", "system_units", "user_units", "user_timers", "containers")
HOST_KEYS = {"octet", "user", "reason", *DECLARATIONS}
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9@._-]*$")
LOG_LINES = 400
# The last line of a Python traceback: a dotted name, then ": " and a message.
# Logger lines start with a date and traceback frames are indented, so neither
# matches.
EXCEPTION = re.compile(r"^(?:[A-Za-z_]\w*\.)*[A-Za-z_]\w*: \S")
TRACEBACK = "Traceback (most recent call last):"
MAX_EVIDENCE = 220


class ContractError(RuntimeError):
    """The contract or a probe's answer cannot be judged."""


# --- the contract ---------------------------------------------------------------


def _names(host: str, key: str, value: Any) -> list[str]:
    """Check a list of unit or container names.

    Args:
        host: Host name, for the message.
        key: The declaration's key, for the message.
        value: The declared value.

    Returns:
        The names.

    Raises:
        ContractError: When it is not a list of plain names.

    Author: Leif Naess
    """
    if not isinstance(value, list):
        raise ContractError(f"{host}: {key} must be a list")
    for n in value:
        if not isinstance(n, str) or not NAME.match(n):
            raise ContractError(f"{host}: {key} holds {n!r}, not a plain name")
    return value


def _check_host(name: str, h: Any) -> None:
    """Refuse a host declaration that could be misread.

    Unknown keys are refused rather than ignored: `user_unit` instead of
    `user_units` would otherwise declare nothing and read as a pass.

    Args:
        name: Host name.
        h: Its declaration.

    Raises:
        ContractError: Naming the host and the key at fault.

    Author: Leif Naess
    """
    if not isinstance(h, dict):
        raise ContractError(f"{name}: must be an object")
    unknown = sorted(set(h) - HOST_KEYS)
    if unknown:
        raise ContractError(f"{name}: unknown key(s) {', '.join(unknown)}")
    octet = h.get("octet")
    if not isinstance(octet, int) or isinstance(octet, bool) or not 1 <= octet <= 254:
        raise ContractError(f"{name}: octet must be an integer 1-254")
    if not isinstance(h.get("user"), str) or not NAME.match(h["user"]):
        raise ContractError(f"{name}: user must be a plain name")
    ports = h.get("ports", [])
    if not isinstance(ports, list) or not all(
        isinstance(p, int) and not isinstance(p, bool) and 0 < p < 65536 for p in ports
    ):
        raise ContractError(f"{name}: ports must be a list of port numbers")
    for key in ("system_units", "user_units", "containers"):
        _names(name, key, h.get(key, []))
    timers = h.get("user_timers", {})
    if not isinstance(timers, dict):
        raise ContractError(f"{name}: user_timers must map a service to hours")
    _names(name, "user_timers", list(timers))
    for t, hours in timers.items():
        if not isinstance(hours, (int, float)) or isinstance(hours, bool) or hours <= 0:
            raise ContractError(f"{name}: user_timers {t} needs a positive max age")
    declares = any(h.get(k) for k in DECLARATIONS)
    reason = h.get("reason")
    if not declares and not (isinstance(reason, str) and reason.strip()):
        raise ContractError(f"{name}: declares nothing and gives no reason")


def validate(contract: Any) -> dict[str, Any]:
    """Check a whole contract.

    Args:
        contract: The parsed JSON.

    Returns:
        The same contract.

    Raises:
        ContractError: When it names no host or any host is malformed.

    Author: Leif Naess
    """
    if not isinstance(contract, dict) or not isinstance(contract.get("hosts"), dict):
        raise ContractError("the contract needs a hosts object")
    if not contract["hosts"]:
        raise ContractError("the contract names no host")
    for name, h in contract["hosts"].items():
        if not NAME.match(name):
            raise ContractError(f"{name!r}: not a plain host name")
        _check_host(name, h)
    return contract


def load(path: Path) -> dict[str, Any]:
    """Read and validate the contract file.

    Args:
        path: The JSON file.

    Returns:
        The validated contract.

    Raises:
        ContractError: When it cannot be read, parsed or validated.

    Author: Leif Naess
    """
    try:
        data = json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        raise ContractError(f"cannot read {path}: {e}") from e
    return validate(data)


def hosts(contract: dict[str, Any]) -> list[tuple[str, int, str]]:
    """List the hosts the contract covers.

    Args:
        contract: A validated contract.

    Returns:
        (name, octet, user) per host, in name order.

    Author: Leif Naess
    """
    return [(n, h["octet"], h["user"]) for n, h in sorted(contract["hosts"].items())]


def parse_inventory(text: str) -> dict[str, str]:
    """Read preflight's inventory list, "name=address" separated by blanks.

    Args:
        text: What preflight's fleet_hosts printed.

    Returns:
        Address by host name.

    Raises:
        ContractError: A token has no address, or the list names no host;
            an empty inventory must never read as agreement.

    Author: Leif Naess
    """
    out: dict[str, str] = {}
    for token in text.split():
        name, sep, address = token.partition("=")
        if not sep or not name or not address:
            raise ContractError(f"inventory entry {token!r} has no address")
        out[name] = address
    if not out:
        raise ContractError("the inventory named no host")
    return out


def inventory_mismatches(
    contract: dict[str, Any], inventory: dict[str, str]
) -> list[str]:
    """Say where the contract and the Proxmox inventory disagree.

    The watchdog's host list is the contract; the deploy's is the inventory.

    Args:
        contract: A validated contract.
        inventory: Address by host name, from parse_inventory().

    Returns:
        One sentence per disagreement, in name order; empty when they agree.

    Author: Leif Naess
    """
    declared = contract["hosts"]
    out = []
    for name in sorted(set(declared) | set(inventory)):
        if name not in declared:
            out.append(f"{name}: in the inventory, not in the contract")
        elif name not in inventory:
            out.append(f"{name}: in the contract, not in the inventory")
        else:
            octet = inventory[name].rsplit(".", 1)[-1]
            if octet != str(declared[name]["octet"]):
                out.append(
                    f"{name}: the inventory says .{octet}, "
                    f"the contract .{declared[name]['octet']}"
                )
    return out


def _host(contract: dict[str, Any], name: str) -> dict[str, Any]:
    try:
        return contract["hosts"][name]
    except KeyError:
        raise ContractError(f"{name}: not in the contract") from None


# --- the probe ------------------------------------------------------------------

_PROBE_HEAD = r"""set -u
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
one() { tr '\n' ' ' | tr -s ' ' | sed 's/ $//'; }
echo BEGIN
"""

_PORTS = r"""if out=$(ss -ltnH 2>&1); then
  echo "ports $(printf '%s\n' "$out" | awk '{n=split($4,a,":"); print a[n]}' | sort -un | one)"
else echo "error ports $(printf '%s' "$out" | head -1)"; fi
"""

_FAILED = r"""for scope in system user; do
  flag=""; [ "$scope" = user ] && flag=--user
  if out=$(systemctl $flag --failed --no-legend --plain 2>&1); then
    echo "failed $scope $(printf '%s\n' "$out" | awk 'NF {print $1}' | one)"
  else echo "error failed $scope: $(printf '%s' "$out" | head -1)"; fi
done
"""

_UNIT = r"""if out=$(systemctl {flag} show {name} -p LoadState -p ActiveState -p SubState 2>&1); then
  echo "unit {scope} {name} $(printf '%s\n' "$out" | one)"
else echo "error units {scope}: $(printf '%s' "$out" | head -1)"; fi
"""

_TIMER = r"""if out=$(systemctl --user show {name}.service --timestamp=unix -p LoadState -p ActiveState -p Result -p InactiveExitTimestamp 2>&1); then
  echo "run user {name} $(printf '%s\n' "$out" | one)"
  res=$(printf '%s\n' "$out" | sed -n 's/^Result=//p')
  ts=$(printf '%s\n' "$out" | sed -n 's/^InactiveExitTimestamp=//p')
  if [ "$res" != success ] && [ -n "$ts" ]; then
    journalctl --user -u {name}.service -o cat --no-pager --since "$ts" 2>&1 \
      | tail -n {lines} | sed 's/^/log user {name} /'
  fi
else echo "error timer:{name} $(printf '%s' "$out" | head -1)"; fi
"""

_CONTAINERS = r"""if out=$(docker ps -a --format '{{.Names}} {{.State}} {{.Status}}' 2>&1); then
  printf '%s\n' "$out" | awk 'NF {print "container " $0}'
else echo "error containers $(printf '%s' "$out" | head -1)"; fi
"""


def probe(contract: dict[str, Any], name: str) -> str:
    """Build the bash that reads one host's facts.

    Names are interpolated unquoted, which is safe only because validate()
    admits nothing but [A-Za-z0-9@._-] into them.

    Args:
        contract: A validated contract.
        name: The host.

    Returns:
        A bash script for `bash -s` on the host.

    Raises:
        ContractError: When the host is not in the contract.

    Author: Leif Naess
    """
    h = _host(contract, name)
    parts = [_PROBE_HEAD, _PORTS if h.get("ports") else "", _FAILED]
    for scope, flag in (("system", ""), ("user", "--user")):
        for unit in h.get(f"{scope}_units", []):
            parts.append(_UNIT.format(flag=flag, name=unit, scope=scope))
    for timer in h.get("user_timers", {}):
        parts.append(_TIMER.format(name=timer, lines=LOG_LINES))
    if h.get("containers"):
        parts.append(_CONTAINERS)
    parts.append("echo END\n")
    return "".join(parts)


# --- judging --------------------------------------------------------------------


def _props(words: list[str]) -> dict[str, str]:
    return dict(w.split("=", 1) for w in words if "=" in w)


def _parse(text: str) -> dict[str, Any]:
    """Split a probe's answer into its records.

    Args:
        text: What the probe printed.

    Returns:
        A dict of the records by kind.

    Raises:
        ContractError: When the BEGIN or END marker is missing.

    Author: Leif Naess
    """
    lines = text.splitlines()
    if "BEGIN" not in lines:
        raise ContractError("the probe printed no BEGIN marker: it did not run")
    if "END" not in lines:
        raise ContractError("the probe printed no END marker: it stopped partway")
    rec: dict[str, Any] = {
        "ports": None,
        "failed": {},
        "units": {},
        "runs": {},
        "logs": {},
        "containers": {},
        "errors": {},
    }
    for line in lines[lines.index("BEGIN") + 1 : lines.index("END")]:
        kind, _, rest = line.partition(" ")
        if kind == "ports":
            rec["ports"] = {int(p) for p in rest.split() if p.isdigit()}
        elif kind == "failed":
            scope, _, names = rest.partition(" ")
            rec["failed"][scope] = names.split()
        elif kind == "unit":
            scope, name, *props = rest.split()
            rec["units"][(scope, name)] = _props(props)
        elif kind == "run":
            _, name, *props = rest.split()
            rec["runs"][name] = _props(props)
        elif kind == "log":
            parts = rest.split(" ", 2)
            body = parts[2] if len(parts) > 2 else ""
            rec["logs"].setdefault(parts[1] if len(parts) > 1 else "", []).append(body)
        elif kind == "container":
            parts = rest.split(" ", 2)
            rec["containers"][parts[0]] = (
                parts[1] if len(parts) > 1 else "",
                parts[2] if len(parts) > 2 else "",
            )
        elif kind == "error":
            what, _, msg = rest.partition(" ")
            rec["errors"][what] = msg
    return rec


def error_line(lines: list[str]) -> str:
    """Pick the line that says why a run failed.

    The first exception after a traceback header is the innermost one: a
    pipeline that runs child scripts prints the child's traceback before the
    parent's generic "step failed".

    Args:
        lines: The run's journal, oldest first.

    Returns:
        That exception line; else the last line saying ERROR, FAILED or error;
        else a sentence saying there was none.

    Author: Leif Naess
    """
    seen_traceback = False
    for line in lines:
        if line.startswith(TRACEBACK):
            seen_traceback = True
        elif seen_traceback and EXCEPTION.match(line):
            return line[:MAX_EVIDENCE]
    for line in reversed(lines):
        if re.search(r"ERROR|FAILED|[Ee]rror", line):
            return line[:MAX_EVIDENCE]
    return "no error line in its journal"


def _when(epoch: float) -> str:
    return time.strftime("%m-%d %H:%M", time.localtime(epoch))


def _unreadable(label: str, msg: str) -> Finding:
    return ("fail", label, f"could not read: {msg}")


def _judge_ports(name: str, h: dict[str, Any], rec: dict[str, Any]) -> Finding:
    label = f"{name} ports"
    if "ports" in rec["errors"]:
        return _unreadable(label, rec["errors"]["ports"])
    if rec["ports"] is None:
        raise ContractError(f"{name}: the probe returned no ports line")
    up = [p for p in h["ports"] if p in rec["ports"]]
    down = [p for p in h["ports"] if p not in rec["ports"]]
    if not down:
        return ("ok", label, f"{' '.join(map(str, up))} listening")
    rest = f" ({' '.join(map(str, up))} listening)" if up else ""
    return ("fail", label, f"{' '.join(map(str, down))} not listening{rest}")


def _judge_units(name: str, h: dict[str, Any], rec: dict[str, Any]) -> Finding:
    label = f"{name} services"
    if "units" in rec["errors"]:
        return _unreadable(label, rec["errors"]["units"])
    good, bad = [], []
    for scope in ("system", "user"):
        for unit in h.get(f"{scope}_units", []):
            props = rec["units"].get((scope, unit))
            if props is None:
                raise ContractError(f"{name}: the probe returned nothing for {unit}")
            shown = unit if scope == "system" else f"{unit} (user)"
            if props.get("LoadState") == "not-found":
                bad.append(f"{shown} not installed")
            elif props.get("ActiveState") != "active":
                bad.append(f"{shown} {props.get('ActiveState', 'unreadable')}")
            else:
                good.append(shown)
    if not bad:
        return ("ok", label, f"{', '.join(good)} active")
    rest = f"; {len(good)} other(s) active" if good else ""
    return ("fail", label, "; ".join(bad) + rest)


def _judge_timer(
    name: str, timer: str, max_h: float, rec: dict[str, Any], now: float
) -> Finding:
    label = f"{name} {timer}"
    err = rec["errors"].get(f"timer:{timer}")
    if err is not None:
        return _unreadable(label, err)
    props = rec["runs"].get(timer)
    if props is None:
        raise ContractError(f"{name}: the probe returned nothing for {timer}")
    if props.get("LoadState") == "not-found":
        return ("fail", label, "not installed")
    # When the run left inactive: set even when ExecStartPre refused and the
    # main process never started, which ExecMainStartTimestamp is not.
    start_s = props.get("InactiveExitTimestamp", "").lstrip("@")
    if not start_s.isdigit():
        return ("fail", label, "has never run")
    start = int(start_s)
    age_h = int((now - start) // 3600)
    allowed = f"({age_h}h ago), allowed {max_h:g}h"
    if props.get("ActiveState") in ("activating", "active", "reloading"):
        if age_h >= max_h:
            return ("fail", label, f"running since {_when(start)} {allowed}")
        return ("ok", label, f"running since {_when(start)}")
    if props.get("Result") != "success":
        why = error_line(rec["logs"].get(timer, []))
        return ("fail", label, f"failed {_when(start)}: {why}")
    if age_h >= max_h:
        return ("fail", label, f"last ran {_when(start)} {allowed}")
    return ("ok", label, f"last ran {_when(start)}, success")


def _down(state: str, status: str) -> str:
    """Say how a container is down, without docker's relative age.

    docker's Status reads "Exited (1) 2 hours ago"; the age changes every
    morning, and evidence that changes makes a steady fault NEW each day.

    Args:
        state: docker's State, e.g. "exited".
        status: docker's Status, e.g. "Exited (1) 2 hours ago".

    Returns:
        "exited (exit 1)", or the state alone when Status has no exit code.

    Author: Leif Naess
    """
    code = re.search(r"\((\d+)\)", status)
    return f"{state} (exit {code.group(1)})" if code else state


def _judge_containers(name: str, h: dict[str, Any], rec: dict[str, Any]) -> Finding:
    label = f"{name} containers"
    if "containers" in rec["errors"]:
        return _unreadable(label, rec["errors"]["containers"])
    seen = rec["containers"]
    good, bad = [], []
    for c in h["containers"]:
        if c not in seen:
            bad.append(f"{c} absent")
        elif seen[c][0] != "running":
            bad.append(f"{c} {_down(*seen[c])}")
        else:
            good.append(c)
    if not bad:
        return ("ok", label, f"{' '.join(good)} running")
    rest = f"; {len(good)} other(s) running" if good else ""
    return ("fail", label, "; ".join(bad) + rest)


def _judge_undeclared(name: str, h: dict[str, Any], rec: dict[str, Any]) -> Finding:
    label = f"{name} other failed units"
    if "failed" in rec["errors"]:
        return _unreadable(label, rec["errors"]["failed"])
    for scope in ("system", "user"):
        if scope not in rec["failed"]:
            raise ContractError(f"{name}: the probe returned no {scope} failed list")
    declared = {f"{u}.service" for u in h.get("system_units", [])}
    declared |= {f"{u}.service" for u in h.get("user_units", [])}
    declared |= {f"{t}.service" for t in h.get("user_timers", {})}
    other = [
        f"{u} ({scope})"
        for scope in ("system", "user")
        for u in rec["failed"][scope]
        if u not in declared
    ]
    if not other:
        return ("ok", label, "none")
    return ("note", label, ", ".join(other))


def judge(
    contract: dict[str, Any], name: str, text: str, now: float | None = None
) -> list[Finding]:
    """Judge one host's probe answer against its contract.

    Args:
        contract: A validated contract.
        name: The host.
        text: What its probe printed.
        now: Epoch seconds; defaults to the clock.

    Returns:
        One (verdict, label, evidence) per check: verdict is ok, note or fail.

    Raises:
        ContractError: When the answer is incomplete, so nothing can be judged.

    Author: Leif Naess
    """
    now = time.time() if now is None else now
    h = _host(contract, name)
    rec = _parse(text)
    out: list[Finding] = []
    if not any(h.get(k) for k in DECLARATIONS):
        out.append(("ok", f"{name} contract", f"declares nothing: {h['reason']}"))
    if h.get("ports"):
        out.append(_judge_ports(name, h, rec))
    if h.get("system_units") or h.get("user_units"):
        out.append(_judge_units(name, h, rec))
    for timer, max_h in h.get("user_timers", {}).items():
        out.append(_judge_timer(name, timer, max_h, rec, now))
    if h.get("containers"):
        out.append(_judge_containers(name, h, rec))
    out.append(_judge_undeclared(name, h, rec))
    return out


# --- the command line -----------------------------------------------------------


def main(argv: list[str]) -> int:
    """Run one subcommand.

    Args:
        argv: Arguments after the program name.

    Returns:
        0 on success; 1 when `inventory` finds a disagreement; 2 when the
        contract, the probe answer or the inventory cannot be judged.

    Author: Leif Naess
    """
    ap = argparse.ArgumentParser(description="The per-host contract.")
    ap.add_argument("command", choices=("hosts", "probe", "judge", "inventory"))
    ap.add_argument("host", nargs="?")
    ap.add_argument("--contract", default=str(DEFAULT_CONTRACT))
    ap.add_argument("--now", type=float, default=None)
    ns = ap.parse_args(argv)
    try:
        contract = load(Path(ns.contract))
        if ns.command == "hosts":
            for n, octet, user in hosts(contract):
                print(f"{n}\t{octet}\t{user}")
        elif ns.command == "inventory":
            inventory = parse_inventory(sys.stdin.read())
            bad = inventory_mismatches(contract, inventory)
            # The count first: preflight cuts its row's detail at 58 characters.
            print(
                f"{len(bad)} disagree: {'; '.join(bad)}"
                if bad
                else f"{len(inventory)} hosts agree"
            )
            return 1 if bad else 0
        elif ns.host is None:
            raise ContractError(f"{ns.command} needs a host")
        elif ns.command == "probe":
            sys.stdout.write(probe(contract, ns.host))
        else:
            for verdict, label, evidence in judge(
                contract, ns.host, sys.stdin.read(), ns.now
            ):
                print(f"{verdict}\t{label}\t{evidence}")
    except ContractError as e:
        print(f"host_contract: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
