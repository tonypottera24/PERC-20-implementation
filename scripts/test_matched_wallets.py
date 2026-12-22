"""Regression tests for the matched wallet measurement and aggregation."""

import csv
from decimal import Decimal
from statistics import median
from unittest import TestCase, main

from report_matched_wallets import ARMS, DATA, report, validate


class MatchedWalletTests(TestCase):
    def setUp(self):
        with DATA.open(newline="") as source:
            self.rows = list(csv.DictReader(source))

    def test_paired_results(self):
        results = list(report(self.rows))
        self.assertEqual([arm for arm, _, _ in results], list(ARMS))
        for arm, summary, runs in results:
            self.assertEqual(len(runs), 3)
            for trial, run in enumerate(runs, 1):
                rows = [
                    r for r in self.rows if r["arm"] == arm and int(r["trial"]) == trial
                ]
                self.assertEqual(run["gas"], sum(int(r["gas"]) for r in rows))
                self.assertEqual(run["total_s"], run["payer_s"] + run["recipient_s"])
                self.assertEqual(
                    run["total_s"], run["first_five_s"] + run["last_five_s"]
                )
                self.assertEqual(
                    run["total_s"], run["prepare_s"] + run["read_s"] + run["sync_s"]
                )
                self.assertEqual(
                    sum(int(r["checkpoints"]) for r in rows), 2 if arm == "log" else 0
                )
            for key in summary:
                self.assertEqual(summary[key], median(run[key] for run in runs))

    def test_wrong_trial_or_reference(self):
        with self.assertRaises(ValueError):
            validate(self.rows[:-1])
        for name in ("trial", "reference", "position", "accounts", "payer", "amount"):
            with self.subTest(field=name), self.assertRaises(ValueError):
                validate([dict(self.rows[0], **{name: "7"}), *self.rows[1:]])

    def test_checkpoint_is_charged_to_both_wallets(self):
        ninth = next(
            r for r in self.rows if r["arm"] == "log" and r["reference"] == "8"
        )
        ninth["total_ms"] = str(
            Decimal(ninth["total_ms"]) - Decimal(ninth["recipient_sync_ms"])
        )
        with self.assertRaisesRegex(ValueError, "wallet total"):
            validate(self.rows)

    def test_endpoint_and_notice_accounting(self):
        for name in ("b", "va", "vb", "notice_bytes", "checkpoints"):
            with self.subTest(field=name), self.assertRaises(ValueError):
                validate([dict(self.rows[0], **{name: "3"}), *self.rows[1:]])


if __name__ == "__main__":
    main()
