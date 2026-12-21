"""The cutover helper's launch check: success only for the installed bundle's own
collector build, protocol and home. Run: python3 -m unittest discover -s scripts/tests"""

import importlib.machinery
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("cutover", os.path.join(os.path.dirname(HERE), "cutover"))
spec = importlib.util.spec_from_loader("cutover", loader)
cutover = importlib.util.module_from_spec(spec)
loader.exec_module(cutover)

TARGET = "/Users/x/Applications/We Eat Robots.app"
HOME = "/Users/x/Library/Application Support/WeEatRobots"
MANIFEST = {"binaries": {"Contents/Resources/bin/wer-capture": "a" * 64}}
GOOD = {"protocol": 2, "build": "a" * 64, "exe": TARGET + "/Contents/Resources/bin/wer-capture", "pid": 9,
        "started_at": "2026-10-03T12:00:00Z", "home": HOME}


class LaunchCheck(unittest.TestCase):
    def test_the_bundles_own_collector_passes(self):
        self.assertIsNone(cutover.launch_check(GOOD, MANIFEST, TARGET, HOME))

    def test_a_stale_build_at_the_same_path_fails(self):
        why = cutover.launch_check(dict(GOOD, build="b" * 64), MANIFEST, TARGET, HOME)
        self.assertIn("not the bundle's", why)

    def test_another_protocol_home_or_executable_fails(self):
        self.assertIn("protocol", cutover.launch_check(dict(GOOD, protocol=1), MANIFEST, TARGET, HOME))
        self.assertIn("home", cutover.launch_check(dict(GOOD, home="/tmp/other"), MANIFEST, TARGET, HOME))
        self.assertIn("not inside", cutover.launch_check(dict(GOOD, exe="/elsewhere/wer-capture"), MANIFEST, TARGET, HOME))
        self.assertIn("not inside", cutover.launch_check(dict(GOOD, exe=TARGET + ".previous/x"), MANIFEST, TARGET, HOME))

    def test_nothing_or_an_older_collector_fails(self):
        self.assertIn("no collector", cutover.launch_check(None, MANIFEST, TARGET, HOME))
        self.assertIn("before the version", cutover.launch_check("older", MANIFEST, TARGET, HOME))


if __name__ == "__main__":
    unittest.main()
