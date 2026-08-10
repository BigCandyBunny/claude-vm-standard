"""Tests for the insights At-a-Glance extractor.

The extractor feeds an unattended Telegram digest, so the case that matters is
not "does it parse a good report" but "does it refuse to produce a plausible
empty one". A summary that silently degrades to a blank message on the phone is
indistinguishable from a quiet fortnight — the same vacuous-success shape the
<5-host guard and the report-file assertion exist to prevent.
"""

import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))

from insights_summary import SummaryError, summarize

GOOD = """
<html><body><div class="container">
  <h1>Claude Code Insights</h1>
  <p class="subtitle">322 messages across 15 sessions | 2026-07-30 to 2026-08-10</p>
  <div class="at-a-glance">
    <div class="glance-title">At a Glance</div>
    <div class="glance-sections">
      <div class="glance-section"><strong>What&apos;s working:</strong> You treat
        your machines as a fleet. <a href="#impressive">Impressive Things You Did &rarr;</a></div>
      <div class="glance-section"><strong>Quick wins:</strong> Block interactive
        logins with a hook.</div>
    </div>
  </div>
</div></body></html>
"""


class TestExtraction:
    def test_returns_every_section_with_its_label(self) -> None:
        out = summarize(GOOD)
        assert "*What's working*" in out
        assert "*Quick wins*" in out
        assert "You treat your machines as a fleet." in out
        assert "Block interactive logins with a hook." in out

    def test_includes_the_stats_subtitle(self) -> None:
        assert "322 messages across 15 sessions" in summarize(GOOD)

    def test_unescapes_entities(self) -> None:
        """&apos; must not reach Telegram as a literal entity."""
        out = summarize(GOOD)
        assert "&apos;" not in out
        assert "What's working" in out

    def test_drops_the_internal_cross_reference(self) -> None:
        """'Impressive Things You Did →' links nowhere from a chat message."""
        out = summarize(GOOD)
        assert "→" not in out
        assert "Impressive Things You Did" not in out

    def test_collapses_source_whitespace(self) -> None:
        assert "\n        your machines" not in summarize(GOOD)


class TestRefusesToBeVacuous:
    """Each of these must raise, never return an empty or partial string."""

    def test_no_at_a_glance_block_raises(self) -> None:
        with pytest.raises(SummaryError, match="no at-a-glance block"):
            summarize("<html><body><h1>Claude Code Insights</h1></body></html>")

    def test_empty_at_a_glance_block_raises(self) -> None:
        """The block exists but the report generator wrote no sections into it."""
        html = (
            '<div class="at-a-glance"><div class="glance-title">At a Glance</div></div>'
        )
        with pytest.raises(SummaryError, match="contained no sections"):
            summarize(html)

    def test_section_without_a_label_is_not_counted(self) -> None:
        """A <strong>-less section would otherwise yield a headingless blob."""
        html = '<div class="at-a-glance"><div class="glance-section">orphan text</div></div>'
        with pytest.raises(SummaryError, match="contained no sections"):
            summarize(html)

    def test_truncated_report_raises(self) -> None:
        """A half-written file (interrupted mid-flush) must not summarize."""
        with pytest.raises(SummaryError):
            summarize(GOOD[: GOOD.index("at-a-glance")])
