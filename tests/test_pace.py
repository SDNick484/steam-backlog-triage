"""The page's pace rules (the <pace-core> block of backlog.html), run under node.

Standard library only. The block is pure (no DOM, no page state), so it is lifted out of the HTML and run with the
few page-level definitions it relies on. The assertions are JavaScript, run by node's own assert. A missing node is
a skip unless REQUIRE_NODE=1 (CI sets it), when it is a failure.

    REQUIRE_NODE=1 python3 -m unittest tests.test_pace -v
"""
import os
import re
import shutil
import subprocess
import unittest

from tests.test_score_vectors import PAGE, extract_function, extract_statement


def page_code():
    m = re.search(r"// <pace-core>\n(.*?)// </pace-core>", PAGE, re.S)
    if not m:
        raise AssertionError("no <pace-core> block in backlog.html")
    return "\n".join([
        extract_function(PAGE, "dayMs"),
        extract_statement(PAGE, r"const DAY_MS = "),
        m.group(1),
    ])


# Three logged days; T is the export time, on the newest of them.
SETUP = r"""
const log = { since: "2026-11-01", days: [
  { date: "2026-11-01", play: { "620": 600 } },          // baseline
  { date: "2026-11-15", play: { "620": 840 } },
  { date: "2026-12-13", play: { "620": 1320, "400": 240 } } ] };
const T = Date.parse("2026-12-13T12:00:00Z") / 1000, played = { lastPlayed: T - 86400 };
const short = { since: "2026-11-29", days: log.days.slice(1).map((d, i) => ({ ...d, date: i ? "2026-12-13" : "2026-11-29" })) };
"""


class Pace(unittest.TestCase):
    def js(self, body, code=None):
        if not shutil.which("node"):
            if os.environ.get("REQUIRE_NODE") == "1":
                raise AssertionError("REQUIRE_NODE=1 but node is not installed")
            raise unittest.SkipTest("node is not installed")
        script = "\n".join(['const assert = require("node:assert/strict");', code or page_code(), SETUP, body])
        res = subprocess.run(["node", "-"], input=script, capture_output=True, text=True, timeout=60)
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_pace_from_the_log(self):
        self.js(r"""
// A is 2026-11-01 (42 days before B): (1320 - 600) / 6 weeks
assert.equal(paceFor({ appid: 620, playtime2w: 999, ...played }, log, T), 120);
// no baseline entry: 0 at A, so 240 / 6
assert.equal(paceFor({ appid: 400, playtime2w: 0, ...played }, log, T), 40);
// under the floor
assert.equal(paceFor({ appid: 70, playtime2w: 0, ...played }, log, T), null);
// not played in the 28 days before the export
assert.equal(paceFor({ appid: 620, playtime2w: 999, lastPlayed: T - 29 * 86400 }, log, T), null);
assert.equal(paceFor({ appid: 620, playtime2w: 999, lastPlayed: 0 }, log, T), null);
""")

    def test_pace_from_the_two_week_figure(self):
        self.js(r"""
// log too short (two days, 14 apart): Steam's figure, halved
assert.equal(paceFor({ appid: 620, playtime2w: 300, ...played }, short, T), 150);
// no log at all (artifact copy, or an older server)
assert.equal(paceFor({ appid: 620, playtime2w: 300, ...played }, null, T), 150);
assert.equal(paceFor({ appid: 620, playtime2w: 0, ...played }, null, T), null);
assert.equal(paceFor({ appid: 620, ...played }, null, T), null);     // a sample game has no figure at all
""")

    def test_the_window_is_56_days(self):
        self.js(r"""
const long = { days: [{ date: "2026-10-01", play: { "620": 0 } }, ...log.days] };
assert.equal(paceFor({ appid: 620, playtime2w: 999, ...played }, long, T), 120);
""")

    def test_28_days_of_log_is_enough(self):
        self.js(r"""
const month = { days: [{ date: "2026-11-15", play: { "620": 840 } }, { date: "2026-12-13", play: { "620": 1320 } }] };
assert.equal(paceFor({ appid: 620, playtime2w: 999, ...played }, month, T), 120);
""")

    def test_the_floor_is_30_minutes_a_week(self):
        self.js(r"""
assert.equal(paceFor({ appid: 620, playtime2w: 60, ...played }, null, T), 30);
assert.equal(paceFor({ appid: 620, playtime2w: 59.8, ...played }, null, T), null);
""")

    def test_a_malformed_day_is_dropped(self):
        self.js(r"""
const bad = { days: [null, { date: "2026-10-30" }, { date: "2026-10-31", play: [1] }, { date: "soon", play: {} },
  ...log.days, { date: "2026-12-20", play: null }] };
assert.equal(paceFor({ appid: 620, playtime2w: 999, ...played }, bad, T), 120);
assert.equal(playAt({ days: [{ date: "2026-11-01", play: { "620": "600" } }] }, 620, "2026-11-02"), 0);
assert.equal(paceFor({ appid: 620, playtime2w: 300, ...played }, { days: "no" }, T), 150);
assert.equal(cleanPlayLog(null), null);
assert.equal(cleanPlayLog({ days: {} }), null);
assert.deepEqual(cleanPlayLog({ since: 5, days: [log.days[1], 7, log.days[0]] }),
                 { since: null, days: [log.days[0], log.days[1]] });
""")

    def test_a_quiet_week_still_measures_between_logged_days(self):
        self.js(r"""
const later = Date.parse("2026-12-27T12:00:00Z") / 1000;      // two weeks after the newest logged day
assert.equal(paceFor({ appid: 620, playtime2w: 999, lastPlayed: later - 29 * 86400 }, log, later), null);
assert.equal(paceFor({ appid: 620, playtime2w: 999, lastPlayed: later - 20 * 86400 }, log, later), 120);
""")

    def test_play_at(self):
        self.js(r"""
assert.equal(playAt(log, "620", "2026-11-20"), 840);
assert.equal(playAt(log, 620, "2026-11-15"), 840);
assert.equal(playAt(log, 620, "2026-10-31"), 0);
assert.equal(playAt(null, 620, "2026-11-20"), 0);
""")

    def test_spans_and_hours(self):
        self.js(r"""
assert.equal(fmtSpan(0.6), "under a week");
assert.equal(fmtSpan(1.2), "about 1 week");
assert.equal(fmtSpan(8.4), "about 8 weeks");
assert.equal(fmtSpan(12), "about 12 weeks");
assert.equal(fmtSpan(13), "about 3 months");
assert.equal(fmtSpan(20), "about 5 months");
assert.deepEqual([0.5, 4, 2.5, 3.8].map(fmtPaceH), ["0.5", "4", "2.5", "4"]);
""")

    def test_overall_pace(self):
        self.js(r"""
assert.equal(overallPace([{ date: "2026-11-01", playHours: 100 }, { date: "2026-11-29", playHours: 120 }]), 5);
assert.equal(overallPace([{ date: "2026-11-20", playHours: 100 }, { date: "2026-11-29", playHours: 120 }]), null);
assert.equal(overallPace([{ date: "2026-11-01", playHours: 100 }, { date: "2026-11-29", playHours: 120 },
                          { date: "2026-12-06", playHours: null }]), 5);
assert.equal(overallPace([{ date: "2026-11-01", playHours: null }, { date: "2026-11-29", playHours: 120 }]), null);
assert.equal(overallPace([{ date: "2026-11-01", playHours: 120 }, { date: "2026-11-29", playHours: 100 }]), null);
// only the last 56 days before the newest row count
assert.equal(overallPace([{ date: "2026-08-01", playHours: 0 }, { date: "2026-11-01", playHours: 100 },
                          { date: "2026-11-29", playHours: 120 }]), 5);
assert.equal(overallPace([]), null);
// the 30 minute floor, as for a game: 0.475 h a week is under it, 0.5 is not
assert.equal(overallPace([{ date: "2026-11-01", playHours: 100 }, { date: "2026-11-29", playHours: 101.9 }]), null);
assert.equal(overallPace([{ date: "2026-11-01", playHours: 100 }, { date: "2026-11-29", playHours: 102 }]), 0.5);
""")

    def test_the_normalizer_and_the_history_row_carry_the_figures(self):
        code = "\n".join([
            extract_function(PAGE, "normalize"),
            extract_function(PAGE, "normalizeExtras"),
            extract_statement(PAGE, r"const normalizeGame = "),
            extract_function(PAGE, "dayMs"),
            extract_function(PAGE, "cleanDay"),
        ])
        self.js(r"""
assert.equal(normalizeGame({ appid: 620, playtime2w: 300 }).playtime2w, 300);
for (const v of [undefined, null, "300", -5]) assert.equal(normalizeGame({ appid: 620, playtime2w: v }).playtime2w, 0);
const row = { date: "2026-11-01", games: 3, backlog: 2 };
assert.equal(cleanDay({ ...row, playHours: 10.8 }).playHours, 10.8);
assert.equal(cleanDay(row).playHours, null);
""", code)


if __name__ == "__main__":
    unittest.main()
