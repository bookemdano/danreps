"""Tests for mcp_server/danreps_server.py. No network: httpx and mcp are replaced by stubs and
the data comes from a dict.

Run from the repo root:  python3 -m unittest discover -s tests -v
"""
import asyncio
import os
import sys
import types
import unittest
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo


class _FastMCP:
    def __init__(self, *a, **k):
        pass

    def tool(self):
        return lambda f: f

    def run(self):
        pass


_mcp = types.ModuleType("mcp")
_server = types.ModuleType("mcp.server")
_fastmcp = types.ModuleType("mcp.server.fastmcp")
_fastmcp.FastMCP = _FastMCP
sys.modules["mcp"] = _mcp
sys.modules["mcp.server"] = _server
sys.modules["mcp.server.fastmcp"] = _fastmcp
sys.modules.setdefault("httpx", types.ModuleType("httpx"))

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "mcp_server"))
import danreps_server as srv  # noqa: E402

SWIFT0 = datetime(2001, 1, 1, tzinfo=timezone.utc)


def swift(dt: datetime) -> float:
    """A datetime as Swift's JSONEncoder writes it: seconds since 2001-01-01."""
    return (dt - SWIFT0).total_seconds()


def run(coro):
    return asyncio.run(coro)


class ParseTests(unittest.TestCase):
    def test_swift_reference_seconds(self):
        self.assertEqual(srv._parse_ts(0), SWIFT0)
        self.assertEqual(srv._parse_ts(86400.5), SWIFT0 + timedelta(days=1, milliseconds=500))

    def test_iso_forms(self):
        want = datetime(2026, 3, 1, 12, 0, 0, tzinfo=timezone.utc)
        for s in ("2026-03-01T12:00:00Z", "2026-03-01T12:00:00.000Z", "2026-03-01T12:00:00+00:00",
                  "2026-03-01T12:00:00"):
            self.assertEqual(srv._parse_ts(s), want, s)

    def test_offset_is_honored(self):
        # 07:00 at -05:00 is 12:00 UTC; the old code dropped the offset and said 07:00 UTC.
        self.assertEqual(srv._parse_ts("2026-03-01T07:00:00-05:00"),
                         datetime(2026, 3, 1, 12, 0, 0, tzinfo=timezone.utc))

    def test_bad_values_do_not_raise_later(self):
        for bad in (None, "", "garbage", True, float("inf"), 1e30):
            dt = srv._parse_ts(bad)
            # The old fallback (datetime.min) overflowed here for zones west of UTC.
            for tz in ("America/New_York", "Asia/Tokyo"):
                dt.astimezone(ZoneInfo(tz))


class ToolTests(unittest.TestCase):
    def setUp(self):
        srv.LOCAL_TZ = ZoneInfo("America/New_York")
        srv._cache.clear()
        now = datetime.now(tz=timezone.utc)
        self.day = datetime(2026, 3, 2, 15, 0, tzinfo=timezone.utc)  # 10:00 in New York
        self.data = {
            "ExerItems": [
                {"Name": "BB Bench", "PerSide": False, "Groups": ["Push"], "Sets": [
                    {"Weight": 100, "Reps": 10, "Timestamp": swift(self.day)},
                    {"Weight": 110, "Reps": 5, "Timestamp": swift(self.day + timedelta(minutes=5))},
                    {"Weight": 120, "Reps": 10, "Timestamp": swift(now - timedelta(days=1))},
                ]},
                {"Name": "DB Curls", "PerSide": True, "Sets": [
                    {"Weight": 20, "Reps": 10, "Timestamp": swift(self.day + timedelta(minutes=9))},
                ]},
                {"Name": "Swimming", "PerSide": False, "Duration": True, "Sets": [
                    {"Span": 500.0, "Units": "Yards", "Timestamp": swift(self.day + timedelta(minutes=30))},
                ]},
                # Things the app can produce or an old file can hold: no sets, a set with no
                # weight or reps, a set with no time, an item with no name.
                {"Name": "Empty", "PerSide": False},
                {"PerSide": False, "Sets": [{"Timestamp": swift(self.day)}, {"Weight": 5, "Reps": 5}]},
            ],
            "DayItems": [{"Date": swift(datetime(2026, 3, 2, 5, 0, tzinfo=timezone.utc)), "Coaching": "Nice."}],
        }
        self.fetches = 0

        async def fake_fetch(user_name):
            self.fetches += 1
            return self.data

        self._real_fetch = srv._fetch_data
        srv._fetch_data = fake_fetch

    def tearDown(self):
        srv._fetch_data = self._real_fetch

    def test_day_summary_volume_and_local_date(self):
        out = run(srv.get_day_summary("u", "2026-03-02"))
        self.assertIn("10:00  100lbs x 10", out)
        self.assertIn("20lbs x 10 (x2 sides)", out)
        self.assertIn("500 Yards", out)
        # 1000 + 550 + (20*10*2) = 1950; the nameless item's set with no weight adds nothing.
        self.assertIn("Total: 5 sets, 1950lbs volume", out)
        self.assertEqual(run(srv.get_day_summary("u", "2026-03-03")), "No workout recorded on 2026-03-03.")

    def test_every_tool_survives_odd_data(self):
        self.assertIn("BB Bench", run(srv.get_exercises("u")))
        self.assertIn("(no name)", run(srv.get_exercises("u")))
        self.assertIn("3 sets", run(srv.get_workout_history("u", "bb bench")))
        self.assertIn("not found", run(srv.get_workout_history("u", "nope")))
        self.assertIn("No sets recorded", run(srv.get_workout_history("u", "Empty")))
        stats = run(srv.get_profile_stats("u"))
        self.assertIn("BB Bench: 160lbs (from 120x10)", stats)
        self.assertIn("BB Bench: PR - 120x10", stats)
        self.assertEqual(run(srv.get_coaching("u", "2026-03-02")), "Nice.")
        self.assertIn("No coaching notes", run(srv.get_coaching("u", "2026-03-05")))


class CacheTests(unittest.TestCase):
    def test_cache_expires(self):
        calls = []

        class Resp:
            def raise_for_status(self):
                pass

            def json(self):
                return {"ExerItems": [], "n": len(calls)}

        class Client:
            async def __aenter__(self):
                return self

            async def __aexit__(self, *a):
                return False

            async def get(self, url, params, headers, timeout):
                calls.append(params["userId"])
                return Resp()

        srv.httpx.AsyncClient = Client
        srv._cache.clear()
        clock = [1000.0]
        real = srv.time.monotonic
        srv.time.monotonic = lambda: clock[0]
        try:
            self.assertEqual(run(srv._fetch_data("u"))["n"], 1)
            clock[0] += srv.CACHE_SECONDS - 1
            self.assertEqual(run(srv._fetch_data("u"))["n"], 1)   # still the cached copy
            clock[0] += 2
            self.assertEqual(run(srv._fetch_data("u"))["n"], 2)   # fetched again
            self.assertEqual(calls, ["u", "u"])
        finally:
            srv.time.monotonic = real


if __name__ == "__main__":
    unittest.main()
