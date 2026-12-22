"""Offline regression tests for the published online ledger measurements."""

from unittest import TestCase, main

from report_online import (
    ROOT,
    check_cohort,
    check_paired,
    check_pairs,
    check_population,
    load,
)


class OnlineTests(TestCase):
    def test_sync_counts(self):
        data = load(ROOT, "cohort.csv", 256)
        az = load(ROOT, "az-history.csv", 16)
        total, idle, proving = check_cohort(data, az)
        self.assertTrue(0 < idle < total and 0 < proving < total)
        data[128]["blocks"] = "0"
        with self.assertRaisesRegex(ValueError, "checkpoint boundary"):
            check_cohort(data, az)

    def test_disclosure_includes_cancelled_notice(self):
        rows = load(ROOT, "paired-recursive.csv", 12)
        check_paired(rows)
        rows[8]["exposed"] = "[]"
        with self.assertRaisesRegex(ValueError, "notice mismatch"):
            check_paired(rows)

    def test_equal_label_does_not_imply_same_handle(self):
        rows = load(ROOT, "paired-recursive.csv", 12)
        check_paired(rows)
        rows[2]["handle"] = rows[1]["handle"]
        with self.assertRaisesRegex(ValueError, "paired metadata"):
            check_paired(rows)

    def test_paired_measurements(self):
        rows = load(ROOT, "az-log.csv", 20)
        self.assertEqual(len(check_pairs(rows)), 4)
        rows[1] = rows[0]
        with self.assertRaisesRegex(ValueError, "duplicate"):
            check_pairs(rows)

    def test_population(self):
        rows = load(ROOT, "population.csv", 1024)
        self.assertGreater(check_population(rows)[0], 0)
        rows[770]["received"] = "0"
        with self.assertRaisesRegex(ValueError, "population opening"):
            check_population(rows)


if __name__ == "__main__":
    main()
