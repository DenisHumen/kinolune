# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/ci/twitch_canary_issue.py (TWI-020)."""

from __future__ import annotations

import datetime as dt
import json
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import twitch_canary_issue as tci  # noqa: E402

NOW = dt.datetime(2026, 12, 3, 3, 0, tzinfo=dt.timezone.utc)

CONFIG = {
    "schema": 1,
    "serial": 4,
    "flags": {
        "twitch.gql_playback": True,
        "twitch.chapters_gql": True,
        "twitch.chat_replay": False,
        "twitch.panels_gql": True,
    },
    "kill_switches": [],
    "twitch": {
        "gql_client_id": "public",
        "persisted_queries": {
            "PlaybackAccessToken": "a" * 64,
            "VideoMetadata": "b" * 64,
            "VideoAccessToken_Clip": "c" * 64,
        },
        "player": "native",
    },
}


def check(name, op, status="ok", code=None):
    return {"name": name, "operation": op, "status": status, "code": code, "detail": "d", "target": "t"}


def report(*checks, broken=None):
    return {
        "schema": 1,
        "task": "TWI-020",
        "config_serial": 4,
        "break_hash": broken,
        "failed": sum(c["status"] == "fail" for c in checks),
        "checks": list(checks),
    }


# The drill of the ROADMAP «done when»: a broken PlaybackAccessToken hash.
BROKEN = report(
    check("live", "PlaybackAccessToken", "fail", "gql_hash_invalid"),
    check("vod", "PlaybackAccessToken", "fail", "gql_hash_invalid"),
    check("chapters", "VideoPlayer_ChapterSelectButtonVideo"),
    check("chat_replay", "VideoCommentsByOffsetOrCursor"),
    broken="PlaybackAccessToken",
)


class DraftTest(unittest.TestCase):
    def test_broken_playback_hash_switches_to_embed(self):
        draft = tci.draft_config(CONFIG, tci.failures(BROKEN), NOW)
        self.assertEqual(draft["serial"], 5)
        self.assertEqual(draft["issued_at"], "2026-12-03T03:00:00Z")
        self.assertFalse(draft["flags"]["twitch.gql_playback"])
        self.assertEqual(draft["twitch"]["player"], "embed")
        self.assertEqual(CONFIG["twitch"]["player"], "native", "input not mutated")

    def test_serial_goes_after_the_prepared_next_config(self):
        draft = tci.draft_config(CONFIG, tci.failures(BROKEN), NOW, min_serial=6)
        self.assertEqual(draft["serial"], 7)

    def test_metadata_hash_is_dropped_and_chat_replay_already_off(self):
        failed = [
            check("video_metadata", "VideoMetadata", "fail", "gql_hash_invalid"),
            check("chat_replay", "VideoCommentsByOffsetOrCursor", "fail", "integrity_required"),
        ]
        draft = tci.draft_config(CONFIG, failed, NOW)
        self.assertNotIn("VideoMetadata", draft["twitch"]["persisted_queries"])
        self.assertTrue(draft["flags"]["twitch.gql_playback"])

    def test_clip_hash_is_dropped_and_playback_stays_native(self):
        failed = [check("clip", "VideoAccessToken_Clip", "fail", "gql_hash_invalid")]
        draft = tci.draft_config(CONFIG, failed, NOW)
        self.assertNotIn("VideoAccessToken_Clip", draft["twitch"]["persisted_queries"])
        self.assertIn("PlaybackAccessToken", draft["twitch"]["persisted_queries"])
        self.assertEqual(draft["twitch"]["player"], "native")

    def test_nothing_to_switch(self):
        failed = [
            check("chat_replay", "VideoCommentsByOffsetOrCursor", "fail", "gql_hash_invalid"),
            check("live", "PlaybackAccessToken", "fail", "network"),
        ]
        self.assertIsNone(tci.draft_config(CONFIG, failed, NOW))


class IssueTest(unittest.TestCase):
    def test_drill_issue_names_the_error_type_and_carries_the_draft(self):
        failed = tci.failures(BROKEN)
        self.assertEqual(
            tci.title(BROKEN, failed),
            "Канарейка Twitch (учебная проверка, --break-hash PlaybackAccessToken): gql_hash_invalid",
        )
        text = tci.body(BROKEN, CONFIG, failed, NOW, "https://example.invalid/run/1")
        self.assertIn("`gql_hash_invalid` (PlaybackAccessToken)", text)
        self.assertIn("нативный плеер (live и VOD)", text)
        self.assertIn('"player": "embed"', text)
        self.assertIn('"serial": 5', text)
        self.assertIn("Учебная проверка", text)
        self.assertIn("https://example.invalid/run/1", text)

    def test_real_failure_title_lists_codes(self):
        r = report(
            check("live", "PlaybackAccessToken", "fail", "usher_403"),
            check("panels", "ChannelPanels", "fail", "integrity_required"),
        )
        self.assertEqual(tci.title(r, tci.failures(r)), "Канарейка Twitch: integrity_required, usher_403")
        self.assertNotIn("Учебная", tci.body(r, CONFIG, tci.failures(r), NOW, ""))

    def _run(self, rep, *extra):
        with tempfile.TemporaryDirectory() as d:
            rp = pathlib.Path(d, "r.json")
            cp = pathlib.Path(d, "c.json")
            rp.write_text(json.dumps(rep), encoding="utf-8")
            cp.write_text(json.dumps(CONFIG), encoding="utf-8")
            np = pathlib.Path(d, "missing-next.json")
            return tci.main(["--report", str(rp), "--config", str(cp), "--next", str(np), *extra])

    def test_main_green_does_not_touch_github(self):
        with mock.patch.object(tci, "gh") as gh:
            self.assertEqual(self._run(report(check("live", "PlaybackAccessToken"))), 0)
            gh.assert_not_called()

    def test_main_opens_an_issue_with_the_label(self):
        calls = []

        def fake(*args, input_text=None):
            calls.append(args)
            out = "[]" if args[:2] == ("issue", "list") else "https://github.com/o/r/issues/7"
            return mock.Mock(returncode=0, stdout=out, stderr="")

        with mock.patch.object(tci, "gh", side_effect=fake):
            self.assertEqual(self._run(BROKEN), 1)
        create = [c for c in calls if c[:2] == ("issue", "create")]
        self.assertEqual(len(create), 1)
        self.assertIn("twitch-canary", create[0])

    def test_main_comments_on_the_open_issue_with_the_same_title(self):
        t = tci.title(BROKEN, tci.failures(BROKEN))
        calls = []

        def fake(*args, input_text=None):
            calls.append(args)
            out = json.dumps([{"number": 12, "title": t}]) if args[:2] == ("issue", "list") else ""
            return mock.Mock(returncode=0, stdout=out, stderr="")

        with mock.patch.object(tci, "gh", side_effect=fake):
            self.assertEqual(self._run(BROKEN), 1)
        self.assertTrue(any(c[:3] == ("issue", "comment", "12") for c in calls))
        self.assertFalse(any(c[:2] == ("issue", "create") for c in calls))

    def test_bad_report(self):
        self.assertEqual(self._run({"schema": 9}), 2)


if __name__ == "__main__":
    unittest.main()
