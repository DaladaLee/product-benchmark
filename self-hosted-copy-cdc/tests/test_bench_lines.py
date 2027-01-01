"""rig/bench_lines.py against lines printed by the benchmark-only patches."""
import json
import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), "..", "rig", "bench_lines.py")


def run(lines, start=1000, end=2000):
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as f:
        f.write("".join(l + "\n" for l in lines))
    try:
        r = subprocess.run([sys.executable, "-I", SCRIPT, str(start), str(end), f.name], capture_output=True, text=True)
    finally:
        os.unlink(f.name)
    return r.returncode, (json.loads(r.stdout) if r.returncode == 0 else r.stderr)


class BenchLinesTest(unittest.TestCase):
    def test_all_kinds(self):
        rc, out = run([
            "SRS_SEQUENCE_GAP atMs=999 ring=srs.c.items tail=9 next=1 gap=9000",  # before the timer
            "SRS_SEQUENCE_GAP atMs=1100 ring=srs.c.items tail=9 next=1 gap=10",
            "SRS_SEQUENCE_GAP atMs=1200 ring=srs.c.items tail=9 next=1 gap=2000",
            "SRS_LOAD_COMMANDS atMs=1500 loads=4 transactions=4 retriedLoads=0 started.find=8",
            "SRS_LOAD_COMMANDS atMs=2500 loads=10 transactions=5 retriedLoads=1 started.find=20 failed.find=1",
            "SRS_READ_DURABLE atMs=2500 batches=3 records=300",
            "SRS_DUPLICATE_APPEND atMs=1300 ring=srs.c.items firstSeq=0 size=32 appendMs=12.000 prewriteMs=4.000",
            "SRS_DUPLICATE_APPEND atMs=1400 ring=srs.c.items firstSeq=3200 size=32 appendMs=20.000 prewriteMs=6.000",
        ])
        self.assertEqual(rc, 0, out)
        self.assertEqual(out["sequenceGap"], {"samples": 2, "p50": 10, "p95": 2000, "max": 2000, "over1024": 0.5})
        self.assertEqual(out["loadCommands"]["loads"], 10)  # the last cumulative line, after the replay
        self.assertEqual(out["loadCommands"]["perTransaction"], {"find": 4.0})
        self.assertEqual(out["readDurable"], {"batches": 3, "records": 300})
        self.assertEqual(out["duplicateAppends"]["batches"], 2)
        self.assertEqual(out["duplicateAppends"]["netMs"], {"mean": 11.0, "p50": 8.0, "p95": 14.0, "p99": 14.0})

    def test_unpatched_server_gives_nulls(self):
        rc, out = run([])
        self.assertEqual(rc, 0, out)
        self.assertEqual(set(out.values()), {None})

    def test_unreadable_line_fails(self):
        rc, _ = run(["SRS_SEQUENCE_GAP ring=srs.c.items gap=3"])
        self.assertNotEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
