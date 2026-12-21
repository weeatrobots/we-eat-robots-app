"""Tests for scripts/shadow-feed against a fake live store and a fake collector
that answers `intake` with chosen outcomes.

Run: python3 -m unittest discover -s scripts/tests
"""
import json
import os
import socket
import sqlite3
import subprocess
import tempfile
import threading
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "shadow-feed")


class FakeCollector(threading.Thread):
    def __init__(self, path, outcome):
        super().__init__(daemon=True)
        self.path, self.outcome, self.received = path, outcome, []
        self.srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.srv.bind(path)
        self.srv.listen(4)

    def run(self):
        while True:
            try:
                conn, _ = self.srv.accept()
            except OSError:
                return
            data = b""
            while True:
                c = conn.recv(65536)
                if not c:
                    break
                data += c
            req = json.loads(data)
            self.received.append(req)
            conn.sendall(json.dumps({"outcomes": {e["id"]: self.outcome for e in req["events"]}}).encode())
            conn.close()

    def close(self):
        self.srv.close()


class ShadowFeed(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = os.path.join(self.tmp.name, "iso")
        os.makedirs(self.home)
        self.live = os.path.join(self.tmp.name, "live.sqlite")
        db = sqlite3.connect(self.live)
        db.executescript("""
            CREATE TABLE event(id TEXT PRIMARY KEY, ts TEXT, kind TEXT, session_id TEXT, pid INTEGER, source TEXT,
                reason TEXT, notification_type TEXT, agent_id TEXT, entrypoint TEXT, permission_mode TEXT, cwd TEXT,
                process_start TEXT, prompt_id TEXT, claimed_by TEXT, provenance TEXT, received_at TEXT);
            CREATE TABLE session(id TEXT PRIMARY KEY, config_dir TEXT, title TEXT, title_source TEXT);
            INSERT INTO session VALUES ('S', '/c', 'Desktop title', 'hook');
            INSERT INTO event(id, ts, kind, session_id, pid, cwd, claimed_by) VALUES
                ('e1', 't1', 'SessionStart', 'S', 1, '/r', 'x'), ('e2', 't2', 'UserPromptSubmit', 'S', 1, '/r', 'y');
        """)
        db.commit()
        db.close()

    def tearDown(self):
        self.tmp.cleanup()

    def feed(self):
        return subprocess.run([SCRIPT, "--live", self.live, "--after", "0", "--to", self.home, "--once"],
                              capture_output=True, text=True)

    def state(self):
        p = os.path.join(self.home, "shadow-feed.json")
        return json.load(open(p))["last_rowid"] if os.path.exists(p) else None

    def test_acknowledged_events_advance_the_cursor_with_hook_fields_only(self):
        fc = FakeCollector(os.path.join(self.home, "capture.sock"), "stored")
        fc.start()
        p = self.feed()
        fc.close()
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertEqual(self.state(), 2)
        ev = fc.received[0]["events"]
        self.assertEqual([e["event"] for e in ev], ["SessionStart", "UserPromptSubmit"])
        self.assertNotIn("claimed_by", ev[0])
        self.assertEqual(ev[0]["config_dir"], "/c")
        self.assertEqual(ev[0]["session_title"], "Desktop title")

    def test_a_failed_store_keeps_the_cursor_and_exits_nonzero(self):
        fc = FakeCollector(os.path.join(self.home, "capture.sock"), "failed")
        fc.start()
        p = self.feed()
        fc.close()
        self.assertEqual(p.returncode, 1, p.stdout)
        self.assertIsNone(self.state())
        self.assertIn("not persisted", p.stdout)

    def test_no_collector_exits_nonzero(self):
        p = self.feed()
        self.assertEqual(p.returncode, 1, p.stdout)
        self.assertIsNone(self.state())

    def test_scope_drops_count_as_handled(self):
        fc = FakeCollector(os.path.join(self.home, "capture.sock"), "dropped:deny_path")
        fc.start()
        p = self.feed()
        fc.close()
        self.assertEqual(p.returncode, 0, p.stdout)
        self.assertEqual(self.state(), 2)


if __name__ == "__main__":
    unittest.main()
