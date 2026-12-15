"""Run with python3 tests/test_burst_relative_orbit.py (requires Bash and jq)."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from urllib.parse import parse_qs, urlsplit


SCRIPT = Path(__file__).resolve().parents[1] / "sentinel1_burst_extractor_spatiotemporal.sh"
ARGS = ["-o", "/home/ubuntu", "-s", "2024-08-02", "-e", "2024-08-08", "-x", "13.228", "-y", "52.516", "-p", "vv"]
BASE_FILTER = (
    "(PolarisationChannels eq 'VV')"
    " and (ContentDate/Start ge 2024-08-02T00:00:00.000Z and ContentDate/Start le 2024-08-08T23:59:59.999Z)"
    " and (OData.CSC.Intersects(Footprint=geography'SRID=4326;POINT (13.228 52.516)'))"
)


class BurstOrbitTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        commands = {
            "wget": """printf '%s\\n' "$3" > query.url
echo '{"value":[{"ParentProductName":"product.SAFE","SwathIdentifier":"IW2","BurstId":15804}]}'""",
            "sentinel1_burst_extractor.sh": """printf '%s\\n' "$@" > extractor.args""",
            "gdalinfo": "echo 'GDAL 3.9.0'",
            "xmlstarlet": "exit 0",
            "bc": "exit 0",
        }
        for name, body in commands.items():
            command = self.work / name
            command.write_text("#!/bin/sh\n" + body + "\n")
            command.chmod(0o755)

    def extract(self, *extra):
        for name in ("query.url", "extractor.args"):
            (self.work / name).unlink(missing_ok=True)
        env = {
            **os.environ,
            "PATH": f"{self.work}:{os.environ['PATH']}",
            "AWS_ACCESS_KEY_ID": "test",
            "AWS_SECRET_ACCESS_KEY": "test",
        }
        return subprocess.run(
            ["bash", SCRIPT, *ARGS, *extra], cwd=self.work, env=env,
            capture_output=True, text=True,
        )

    def check_query(self, args, expected_filter):
        result = self.extract(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        url = urlsplit((self.work / "query.url").read_text().strip())
        self.assertEqual(url.path, "/odata/v1/Bursts")
        self.assertEqual(parse_qs(url.query), {"$filter": [f"({expected_filter})"], "$top": ["1000"]})
        self.assertEqual(
            (self.work / "extractor.args").read_text().splitlines(),
            ["-p", "vv", "-o", "/home/ubuntu", "-n", "product.SAFE", "-s", "iw2", "-r", "15804"],
        )

    def test_default_query(self):
        self.check_query([], BASE_FILTER)

    def test_relative_orbit(self):
        for value, expected in [("8", 8), ("008", 8), ("1", 1), ("175", 175)]:
            with self.subTest(value=value):
                self.check_query(["-r", value], BASE_FILTER + f" and (RelativeOrbitNumber eq {expected})")

    def test_invalid_orbit_fails_before_query(self):
        for value in ["abc", "", "0", "-1", "176", "1.5"]:
            with self.subTest(value=value):
                result = self.extract("-r", value)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Relative orbit number", result.stderr)
                self.assertFalse((self.work / "query.url").exists())


if __name__ == "__main__":
    unittest.main()
