"""Offline checks of the recursive circuit interface, cache policy and paired receipts."""

from csv import DictReader
from pathlib import Path
from unittest import TestCase, main

from recursive_log import ANCHOR, Checkpoint, Prover, program, words

DATA = Path(__file__).resolve().parents[1] / "benchmarks/private-log"


def read(name):
    with (DATA / name).open(newline="") as f:
        return list(DictReader(f))


class RecursiveTests(TestCase):
    def test_wrapper_statements(self):
        base = [123] * 115 + [234]
        step = [345] * 115 + [456]
        for stage, keys in [("base", ()), ("step", (base,)), ("final", (base, step))]:
            source = program(stage, *keys)
            self.assertNotIn("SEGMENT_CALL", source)
            self.assertNotIn("BASE_KEY", source)
            self.assertNotIn("STEP_KEY", source)
            public = [
                line.strip().split(":")[0]
                for line in source.splitlines()
                if ": pub " in line
            ]
            if stage == "final":
                self.assertEqual(public, list(ANCHOR))
                self.assertIn(") -> pub (Field, Field, u64, Point, u64)", source)
            else:
                self.assertEqual(public, [*ANCHOR, "after", "family", "family_hash"])
            for key in keys:
                self.assertIn(str(key[:-1]), source)
            self.assertEqual(
                source.count("std::verify_proof_with_type"), int(stage != "base")
            )

    def test_length(self):
        self.assertEqual(words(bytes(32) + (77).to_bytes(32, "big"), 2), [0, 77])
        with self.assertRaises(ValueError):
            words(bytes(31), 1)

    def test_resume(self):
        def part(h):
            return dict(chain=1, pool=2, registry=3, payer=4, start=h, prior=h + 5)

        def cached(h):
            return Checkpoint((1, 2, 3), 4, h, h + 5, 9, 10, [])

        checkpoints = (cached(12), cached(8))
        parts = [part(k) for k in range(0, 16, 4)]
        self.assertEqual(Prover.resume_point(checkpoints, parts), (cached(8), 2))
        self.assertEqual(
            Prover.resume_point(checkpoints, parts + [part(16)]), (cached(12), 3)
        )
        for field in part(8):
            with self.subTest(field=field):
                changed = [p.copy() for p in parts]
                changed[2][field] += 1
                self.assertEqual(Prover.resume_point(checkpoints, changed), (None, 0))
        self.assertEqual(Prover.resume_point(checkpoints, parts[:3]), (None, 0))

    def test_receipts(self):
        rows = read("recursive.csv")
        self.assertEqual(len(rows), 19)
        head = 0
        for x in rows:
            label = x["case"]
            ok = label not in ("conflict", "retry")
            self.assertEqual(int(x["accepted"]), int(ok))
            self.assertEqual(int(x["rolled_back"]), int(label == "cold"))
            self.assertEqual(int(x["head"]), head + int(ok))
            if label in ("delayed", "conflict", "retry"):
                self.assertEqual(int(x["reference"]), 5)
            else:
                self.assertEqual(int(x["reference"]), head)
            if label != "cold":
                head += int(ok)
            k = max(1, (int(x["reference"]) + 3) // 4)
            self.assertEqual(int(x["segments"]), k)
            self.assertTrue(0 <= int(x["reused"]) <= max(0, k - 2))
            self.assertEqual(int(x["seg_proof_bytes"]), k * 9536)
            self.assertEqual(int(x["seg_call_bytes"]), 132 + k * (9536 + 15 * 32))
            length = 9536 if k == 1 else 10304
            self.assertEqual(int(x["single_proof_bytes"]), length)
            self.assertEqual(int(x["single_call_bytes"]), 132 + length + 11 * 32)
            for timer in ["prove_ms", "witness_ms"]:
                self.assertAlmostEqual(
                    float(x["prefix_" + timer]) + float(x["final_" + timer]),
                    float(x["single_" + timer]),
                    places=3,
                )
            if ok and k > 1:
                self.assertLess(int(x["single_gas"]), int(x["seg_gas"]))
                self.assertGreater(float(x["prefix_prove_ms"]), 0)
        self.assertEqual(head, 16)
        by_name = {r["case"]: r for r in rows}
        self.assertEqual(
            [int(by_name[n]["reused"]) for n in ("cold", "warm", "next14", "forward")],
            [0, 2, 2, 0],
        )
        self.assertEqual(
            [int(by_name[n]["reference"]) for n in ("cold", "warm")], [13, 13]
        )
        self.assertEqual(
            [x["case"] for x in rows if x["accepted"] == "0"], ["conflict", "retry"]
        )
        (profile,) = read("recursive-circuits.csv")
        self.assertEqual((int(profile["accounts"]), int(profile["stride"])), (8, 4))
        for k in ["direct", "base", "step", "final"]:
            self.assertGreater(int(profile[k]), 0)


if __name__ == "__main__":
    main()
