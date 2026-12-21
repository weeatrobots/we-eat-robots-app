"""Behavior of the capture hook: scope before transport, the offline spool, the field allowlist.

Run: python3 -m unittest discover -s plugin/tests
"""
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import unittest

HOOK = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "we-eat-robots", "hooks", "capture.py")
ALLOWED_KEYS = {
    "v", "id", "ts", "event", "session_id", "prompt_id", "cwd", "transcript_path", "source", "reason",
    "notification_type", "session_title", "agent_id", "agent_type", "permission_mode",
    "seconds_since_last_response", "config_dir", "entrypoint", "bridge", "claude_pid", "claude_tty", "claude_start",
    "project_dir", "hook_ms",
}


class HookTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = os.path.realpath(self.tmp.name)
        self.home = os.path.join(root, "fs")          # WER_HOME
        self.personal = os.path.join(root, "personal-config")
        self.work = os.path.join(root, "work-config")
        self.deny = os.path.join(root, "Projects", "Private")
        self.repo = os.path.join(root, "Projects", "we-eat-robots")
        self.sibling = os.path.join(root, "Projects", "PrivateOther")
        for d in (self.home, self.personal, self.work, self.deny, self.repo, self.sibling):
            os.makedirs(d)
        self.link = os.path.join(root, "link-to-private")
        os.symlink(self.deny, self.link)
        self.write_scope({"config_dirs": [self.personal], "deny_paths": [self.deny]})

    def tearDown(self):
        self.tmp.cleanup()

    def write_scope(self, scope):
        with open(os.path.join(self.home, "scope.json"), "w") as f:
            json.dump(dict(scope, version=1), f)

    def run_hook(self, payload, config_dir=None):
        env = {"PATH": os.environ["PATH"], "HOME": os.environ["HOME"], "WER_HOME": self.home,
               "CLAUDE_CONFIG_DIR": config_dir or self.personal, "CLAUDE_CODE_ENTRYPOINT": "cli"}
        payload = dict({"hook_event_name": "UserPromptSubmit", "session_id": "s-1",
                        "prompt": "SECRET PROMPT TEXT", "tool_input": {"command": "SECRET"}}, **payload)
        res = subprocess.run([sys.executable, HOOK], input=json.dumps(payload).encode(), env=env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(res.returncode, 0)
        self.assertEqual(res.stdout, b"")
        self.assertEqual(res.stderr, b"")

    def spool_lines(self):
        path = os.path.join(self.home, "spool", "events.jsonl")
        if not os.path.exists(path):
            return []
        with open(path) as f:
            return [json.loads(l) for l in f if l.strip()]

    # Offline collector: out-of-scope events leave nothing on disk.

    def test_offline_denied_cwd_writes_nothing(self):
        self.run_hook({"cwd": os.path.join(self.deny, "repo"), "session_title": "Work title"})
        self.assertEqual(self.spool_lines(), [])
        self.assertFalse(os.path.exists(os.path.join(self.home, "spool")))

    def test_offline_work_config_dir_writes_nothing(self):
        self.run_hook({"cwd": self.repo}, config_dir=self.work)
        self.assertEqual(self.spool_lines(), [])

    def test_offline_symlink_into_denied_folder_writes_nothing(self):
        self.run_hook({"cwd": os.path.join(self.link, "repo")})
        self.assertEqual(self.spool_lines(), [])

    def test_offline_case_variant_of_denied_folder_writes_nothing(self):
        self.run_hook({"cwd": self.deny.replace("Private", "PRIVATE")})
        self.assertEqual(self.spool_lines(), [])

    def test_offline_transcript_in_denied_project_folder_writes_nothing(self):
        enc = os.path.realpath(self.deny).replace(os.sep, "-").replace(".", "-")
        transcript = os.path.join(self.personal, "projects", enc + "-repo", "s-1.jsonl")
        self.run_hook({"cwd": self.repo, "transcript_path": transcript})
        self.assertEqual(self.spool_lines(), [])

    def test_offline_missing_scope_writes_nothing(self):
        os.remove(os.path.join(self.home, "scope.json"))
        self.run_hook({"cwd": self.repo})
        self.assertEqual(self.spool_lines(), [])

    def test_offline_missing_cwd_writes_nothing(self):
        self.run_hook({"transcript_path": os.path.join(self.personal, "projects", "-x", "s-1.jsonl")})
        self.assertEqual(self.spool_lines(), [])

    def test_online_missing_cwd_sends_marker_only(self):
        got, t = self.listen()
        self.run_hook({"session_title": "Unknown place"})
        t.join()
        marker = json.loads(got[0])
        self.assertEqual((marker["event"], marker["reason"]), ("_dropped", "path_unknown"))
        self.assertNotIn("Unknown place", got[0].decode())

    # Component-aware: a sibling whose name starts with the denied name stays in scope.

    def test_sibling_folder_is_in_scope(self):
        self.run_hook({"cwd": self.sibling})
        self.assertEqual(len(self.spool_lines()), 1)

    # In scope and offline: one spooled line with allowlisted fields and no content.

    def test_offline_in_scope_spools_allowlisted_fields_only(self):
        transcript = os.path.join(self.personal, "projects", "-x-we-eat-robots", "s-1.jsonl")
        self.run_hook({"cwd": self.repo, "transcript_path": transcript, "session_title": "Mine"})
        lines = self.spool_lines()
        self.assertEqual(len(lines), 1)
        rec = lines[0]
        self.assertLessEqual(set(rec), ALLOWED_KEYS)
        self.assertEqual(rec["event"], "UserPromptSubmit")
        self.assertEqual(rec["session_title"], "Mine")
        self.assertNotIn("SECRET", json.dumps(rec))
        mode = os.stat(os.path.join(self.home, "spool", "events.jsonl")).st_mode & 0o777
        self.assertEqual(mode, 0o600)

    # Collector up: in-scope lines go to the socket, drops leave a marker without paths.

    def listen(self):
        path = os.path.join(self.home, "capture.sock")
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(path)
        srv.listen(4)
        got = []

        def accept():
            srv.settimeout(5)
            try:
                conn, _ = srv.accept()
                data = b""
                while True:
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    data += chunk
                got.append(data)
                conn.close()
            finally:
                srv.close()
        t = threading.Thread(target=accept)
        t.start()
        return got, t

    def test_online_drop_sends_marker_without_paths(self):
        got, t = self.listen()
        self.run_hook({"cwd": os.path.join(self.deny, "repo"), "session_title": "Work title"})
        t.join()
        marker = json.loads(got[0])
        self.assertEqual(set(marker), {"v", "id", "ts", "event", "reason", "session_id"})
        self.assertEqual((marker["event"], marker["reason"], marker["session_id"]), ("_dropped", "deny_path", "s-1"))
        self.assertEqual(self.spool_lines(), [])

    def test_online_in_scope_goes_to_socket_not_spool(self):
        got, t = self.listen()
        self.run_hook({"cwd": self.repo})
        t.join()
        rec = json.loads(got[0])
        self.assertEqual(rec["event"], "UserPromptSubmit")
        self.assertLessEqual(set(rec), ALLOWED_KEYS)
        self.assertEqual(self.spool_lines(), [])


if __name__ == "__main__":
    unittest.main()
