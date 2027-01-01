"""c2156_table.py's rows per group and env, on synthetic records carrying only the fields the split reads."""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "profiling", "c2156-2027-01-01"))
import c2156_table  # noqa: E402


def record(group, env, start_ms):
    return {"group": group, "env": env, "timing": {"startEpochMs": start_ms}}


class Partitions(unittest.TestCase):
    def test_one_env_group_keeps_its_label(self):
        parts = c2156_table.partitions([record("A3", "copy-yt", 2), record("A3", "copy-yt", 1)], ["A1", "A3"])
        self.assertEqual([(label, len(runs)) for label, runs in parts], [("A3", 2)])

    def test_two_env_group_splits_by_env_in_start_order(self):
        # Lease 2's run comes first in the arguments but started later, so copy-yt's row leads.
        records = [record("A1", "copy-xx", 50), record("A1", "copy-yt", 30), record("A2", "copy-yt", 5),
                   record("A1", "copy-yt", 10), record("A1", "copy-yt", 20)]
        parts = c2156_table.partitions(records, ["A1", "A2"])
        self.assertEqual([(label, len(runs)) for label, runs in parts],
                         [("A1 @copy-yt", 3), ("A1 @copy-xx", 1), ("A2", 1)])
        self.assertEqual({r["env"] for r in parts[0][1]}, {"copy-yt"})


if __name__ == "__main__":
    unittest.main()
