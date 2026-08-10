#!/usr/bin/env python3
"""Extract the At-a-Glance summary from a Claude Code insights report.

The report is a self-contained HTML page; Hermes delivers plain text over
Telegram. This turns the former into the latter, and **raises** rather than
returning an empty string when the section is absent — an empty digest and a
silent failure would be indistinguishable on the phone.

Stdlib only: this runs under whatever python3 launchd resolves, with no
virtualenv (overrides house/python.md, same reason as inventory/proxmox_tag.py).

Author: Leif Naess
"""

from __future__ import annotations

import argparse
import re
import sys
from html.parser import HTMLParser
from pathlib import Path


class SummaryError(RuntimeError):
    """The report did not contain a usable At-a-Glance section."""


class _GlanceParser(HTMLParser):
    """Collect the subtitle and each labelled At-a-Glance section."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.subtitle: str = ""
        self.sections: list[tuple[str, str]] = []
        self._in_subtitle = False
        self._in_section = False
        self._in_label = False
        self._label: list[str] = []
        self._body: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        classes = dict(attrs).get("class", "") or ""
        if tag == "p" and "subtitle" in classes:
            self._in_subtitle = True
        elif tag == "div" and "glance-section" in classes:
            self._in_section = True
            self._label = []
            self._body = []
        elif tag == "strong" and self._in_section:
            self._in_label = True

    def handle_endtag(self, tag: str) -> None:
        if tag == "p" and self._in_subtitle:
            self._in_subtitle = False
        elif tag == "strong" and self._in_label:
            self._in_label = False
        elif tag == "div" and self._in_section:
            self._in_section = False
            label = _tidy("".join(self._label)).rstrip(":")
            body = _tidy("".join(self._body))
            if label and body:
                self.sections.append((label, body))

    def handle_data(self, data: str) -> None:
        if self._in_subtitle:
            self.subtitle += data
        elif self._in_label:
            self._label.append(data)
        elif self._in_section:
            self._body.append(data)


def _tidy(text: str) -> str:
    """Collapse whitespace and drop the report's internal cross-references."""
    text = re.sub(r"\s+", " ", text).strip()
    # "... See _Impressive Things You Did_." renders as a trailing link arrow.
    text = re.sub(r"\s*[A-Z][^.]*\s+→\s*$", "", text)
    return text.strip()


def summarize(html: str) -> str:
    """Render the At-a-Glance section of a report as Telegram-ready markdown.

    Args:
        html: Full contents of a report-*.html file.

    Returns:
        Markdown text: a stats line followed by one block per section.

    Raises:
        SummaryError: No At-a-Glance section was found, or it was empty.

    Author: Leif Naess
    """
    if "at-a-glance" not in html:
        raise SummaryError("report contains no at-a-glance block")

    parser = _GlanceParser()
    parser.feed(html)

    if not parser.sections:
        raise SummaryError("at-a-glance block present but contained no sections")

    lines = ["*Claude Code insights*"]
    subtitle = _tidy(parser.subtitle)
    if subtitle:
        lines.append(subtitle)
    for label, body in parser.sections:
        lines.append("")
        lines.append(f"*{label}*")
        lines.append(body)
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    """Print the summary of the report named on the command line.

    Author: Leif Naess
    """
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("report", type=Path, help="path to a report-*.html file")
    args = ap.parse_args(argv)

    try:
        html = args.report.read_text(encoding="utf-8")
    except OSError as exc:
        print(f"cannot read {args.report}: {exc}", file=sys.stderr)
        return 1

    try:
        print(summarize(html))
    except SummaryError as exc:
        print(f"cannot summarize {args.report}: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
