"""Tests for scripts/day-check-3 on a hand-made Day: a store with raw presence
spans, a released export, and a work log, in a throwaway WER_HOME.

Run: python3 -m unittest discover -s scripts/tests
"""
import json
import os
import sqlite3
import subprocess
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "day-check-3")
DAY = "2026-10-04"
# 09:00 Bangkok is 02:00Z
def z(hm):
    h, m = map(int, hm.split(":"))
    return f"2026-10-04T{h - 7:02d}:{m:02d}:00.000Z"


POLICY = {"present_s": 120, "present_s_alt": 60, "stretch_absence_s": 2400, "release_hour": 6,
          "release_minute": 0, "day_label": "open_date", "resolution": "latest_prompt"}


def export(**over):
    e = {
        "format": 1,
        "day": {"id": DAY, "label": DAY, "tz": "Asia/Bangkok", "opened_at": z("09:00"), "computed_until": z("10:00"),
                "release_at": "2026-10-04T23:00:00.000Z", "released_at": "2026-10-04T23:00:00.000Z", "policy": POLICY},
        # typing 09:00 to 09:58 keeps Present until 10:00
        "lines": [
            {"id": "L1", "name": "Writing", "state": "unfinished", "open_spans": [{"start": z("09:00"), "end": z("10:00")}],
             "elapsed_s": 3600, "active_s": 1800},
            {"id": "L2", "name": "Review", "state": "unfinished", "open_spans": [{"start": z("09:10"), "end": z("10:00")}],
             "elapsed_s": 3000, "active_s": 1800},
        ],
        "intervals": [
            {"line": "L1", "start": z("09:00"), "end": z("09:30"), "bundle_id": "g", "resolution": "latest_prompt"},
            {"line": "L2", "start": z("09:30"), "end": z("10:00"), "bundle_id": "d", "resolution": "latest_prompt"},
        ],
        "switches": [{"at": z("09:00"), "from": None, "to": "L1", "cause": "latest_prompt"},
                     {"at": z("09:30"), "from": "L1", "to": "L2", "cause": "latest_prompt"}],
        "pending_prompts": [],
    }
    e.update(over)
    return e


class DayCheck3(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = self.tmp.name
        os.makedirs(os.path.join(self.home, "worklog"))
        self.db = os.path.join(self.home, "store.sqlite")
        db = sqlite3.connect(self.db)
        db.executescript("""
            CREATE TABLE day(id TEXT PRIMARY KEY, released_at TEXT, export_path TEXT);
            CREATE TABLE presence_span(id INTEGER PRIMARY KEY, kind TEXT, start_at TEXT, end_at TEXT);
        """)
        db.execute("INSERT INTO presence_span(kind, start_at, end_at) VALUES ('input', ?, ?)", (z("09:00"), z("09:58")))
        db.commit()
        db.close()
        self.write_export(export())

    def tearDown(self):
        self.tmp.cleanup()

    def write_export(self, e, released=True):
        path = os.path.join(self.home, f"{DAY}.json")
        with open(path, "w") as f:
            json.dump(e, f)
        db = sqlite3.connect(self.db)
        db.execute("INSERT OR REPLACE INTO day(id, released_at, export_path) VALUES (?,?,?)",
                   (DAY, "2026-10-04T23:00:00.000Z" if released else None, path))
        db.commit()
        db.close()

    def log(self, *lines):
        with open(os.path.join(self.home, "worklog", f"{DAY}.txt"), "w") as f:
            f.write("\n".join(lines) + "\n")

    def run_check(self):
        p = subprocess.run([SCRIPT, DAY], env=dict(os.environ, WER_HOME=self.home),
                           capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def test_pass_when_every_entry_matches_its_target(self):
        self.log("09:00 start", "09:00:30 L1", "09:31 Review", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 0, out)
        self.assertIn("RESULT: PASS", out)

    def test_a_change_to_another_line_near_the_stamp_does_not_count(self):
        self.log("09:00 start", "09:00 L1", "09:30 L1", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn("no unpaired change to it within 120 s", out)

    def test_two_stamps_cannot_share_one_change(self):
        self.log("09:00 start", "09:00 L1", "09:01 L1", "09:31 L2", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn("09:01:00) L1: no unpaired change", out)

    def test_a_period_reaching_before_the_day_is_pending(self):
        self.log("08:58 start", "09:00 L1", "09:30 L2", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("08:58 is outside the Day", out)
        # inside the Day, but past what the export covers
        self.log("09:00 start", "09:00 L1", "09:30 L2", "11:00 end")
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("reaches outside the Day's computed span", out)

    def test_end_at_release_resolves_to_the_release(self):
        e = export()
        e["day"]["computed_until"] = "2026-10-04T23:00:00.000Z"
        self.write_export(e)
        db = sqlite3.connect(self.db)
        db.execute("DELETE FROM presence_span")
        db.execute("INSERT INTO presence_span(kind, start_at, end_at) VALUES ('input', ?, ?)", (z("09:00"), z("09:58")))
        db.commit()
        db.close()
        self.log("09:00 start", "09:00:30 L1", "09:31 L2", "06:00 end")
        code, out = self.run_check()
        self.assertEqual(code, 0, out)

    def test_one_second_of_away_inside_an_interval_fails(self):
        e = export()
        e["intervals"][1]["end"] = "2026-10-04T03:00:01.000Z"     # one second past Present
        self.write_export(e)
        self.log("09:00 start", "09:00:30 L1", "09:31 L2", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn("1 s of active intervals lie outside Present", out)

    def test_missing_log_period_or_unknown_target_is_pending(self):
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("no work log", out)
        self.log("09:00 L1", "09:30 L2")
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("exactly one 'start'", out)
        self.log("09:00 start", "09:00 L1", "09:30 Somewhere", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("matches no line", out)

    def test_an_ambiguous_name_is_pending(self):
        e = export()
        e["lines"][1]["name"] = "Writing"
        self.write_export(e)
        self.log("09:00 start", "09:00 L1", "09:30 Writing", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("matches several lines", out)

    def test_an_entry_outside_the_period_is_pending(self):
        self.log("09:10 start", "09:00 L1", "09:30 L2", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("outside the declared period", out)

    def test_overlapping_intervals_fail(self):
        e = export()
        e["intervals"][1]["start"] = z("09:20")
        self.write_export(e)
        self.log("09:00 start", "09:00 L1", "09:30 L2", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn("overlapping", out)

    def test_lock_time_inside_elapsed_fails_from_the_raw_spans(self):
        db = sqlite3.connect(self.db)
        db.execute("INSERT INTO presence_span(kind, start_at, end_at) VALUES ('locked', ?, ?)", (z("09:40"), z("09:45")))
        db.commit()
        db.close()
        self.log("09:00 start", "09:00 L1", "09:30 L2", "09:59 end")
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn("outside Present", out)
        self.assertIn("exceeds Present while open", out)

    def test_an_unreleased_day_or_pending_prompts_never_pass(self):
        self.log("09:00 start", "09:00 L1", "09:30 L2", "09:59 end")
        self.write_export(export(), released=False)
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.write_export(export(pending_prompts=[{"session": "S", "at": z("09:05")}]))
        code, out = self.run_check()
        self.assertEqual(code, 2, out)
        self.assertIn("pending reconciliation", out)


if __name__ == "__main__":
    unittest.main()
