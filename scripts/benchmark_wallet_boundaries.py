"""Measure checkpoint work separately and exercise incremental payments from genesis."""

import argparse
from pathlib import Path
import secrets
import tempfile
from time import perf_counter_ns

from benchmark_incremental_log import STRIDE, Probe, history, setup
from benchmark_inbox import write_csv
from benchmark_private_log import FORGE, ROOT, ms, run
from benchmark_private_transfer import local_node
from benchmark_recursive_log import COMPACT, packet
from incremental_log import Head, IncrementalWallet
from log_batch import BatchCurve
from recursive_log import Prover, compile_family


def transitions(out):
    """Same history per repetition, fresh state and fresh proof randomness."""
    with tempfile.TemporaryDirectory(prefix="perc20-boundary-") as tmp:
        path = Path(tmp)
        w = STRIDE
        curve = BatchCurve(path / "view")
        wallets, d = setup(8, curve)
        records, heads = history(wallets, d, curve, 3 * w + 2)
        (path / "src").mkdir()
        (path / "src/size.nr").write_text(
            f"pub(crate) global DEPTH: u32 = 3;\npub(crate) global CAP: u32 = {w};\n"
        )
        compile_family(path, path)
        prover = Prover(path)
        expected = wallets[0].scan(d, records, curve)[5]
        rows = []
        for trial in range(1, 4):
            wallet = IncrementalWallet(wallets[0], d, curve, prover, w)
            for boundary in (2 * w, 3 * w):
                a = wallet.state.head.height
                wallet.sync(heads[a], records[a : boundary - 1], heads[boundary - 1])
                for h in range(boundary, boundary + 3):
                    start = perf_counter_ns()
                    stats = wallet.sync(heads[h - 1], [records[h - 1]], heads[h])
                    elapsed = ms(start)
                    if (
                        stats["blocks"] != int(h == boundary + 1)
                        or wallet.state.cursors[-1] != expected[h]
                    ):
                        raise RuntimeError("incorrect rollover")
                    rows.append(
                        dict(
                            trial=trial,
                            accounts=d.n,
                            stride=w,
                            history=h,
                            retained=len(wallet.state.rows),
                            offset=wallet.state.offset,
                            **stats,
                            one_event_ms=elapsed,
                        )
                    )
                    print("boundary", trial, h, elapsed, flush=True)
            write_csv(out / "rollover.csv", rows)


def live(out):
    """An independently proved trace at width four, with no synthetic prefix."""
    run(FORGE, "build", COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
    with (
        tempfile.TemporaryDirectory(prefix="perc20-live-") as tmp,
        local_node() as node,
    ):
        path = Path(tmp)
        curve = BatchCurve(path / "view")
        wallets, d = setup(8, curve)
        probe = Probe(node, path, d, 4)

        def open_wallet(i):
            return IncrementalWallet(wallets[i], d, curve, probe.prover, 4)

        keys = [secrets.token_bytes(32) for _ in range(2)]
        saved = [path / f"local-{i}.box" for i in range(2)]
        targets = [Head(0, 0), Head(0, 0)]
        for i in (0, 1):
            open_wallet(i).save(saved[i], keys[i])
        receipts = []
        for h in range(16):
            i = h % 2
            payer = open_wallet(i)
            payer.restore(keys[i], saved[i].read_bytes(), targets[i])
            end = Head(h, probe.prefix)
            stats = payer.sync(targets[i], probe.records[targets[i].height :], end)
            if payer.state.cursors[-1] != (1, h // 2, probe.prefix):
                raise RuntimeError("expected funded sender after restart")
            proof, data, w, p = payer.prove(1 - i, 1, probe.prove)
            req = packet(proof, data, h, 0, w, p)
            result = probe.deliver(req)
            accepted = Head(h + 1, probe.prefix)
            spent = payer.sync(end, [req.record], accepted)
            if payer.state.cursors[-1] != (0, h // 2 + 1, probe.prefix):
                raise RuntimeError("payer debit mismatch")
            targets[i] = accepted
            size = payer.save(saved[i], keys[i])
            receipts.append(
                dict(
                    issuer=i,
                    offset=payer.state.offset,
                    blocks=stats["blocks"] + spent["blocks"],
                    sealed_bytes=size,
                    **result,
                )
            )
            if h in (4, 13):
                probe.deliver(req, False)
            print("live", h, result["gas"], flush=True)
        for i in (0, 1):
            wallet = open_wallet(i)
            wallet.restore(keys[i], saved[i].read_bytes(), targets[i])
            wallet.sync(
                targets[i], probe.records[targets[i].height :], Head(16, probe.prefix)
            )
            reference = wallets[i].scan(d, probe.records, curve)
            if wallet.state.cursors[-1] != reference[:3] or reference[:2] != (1 - i, 8):
                raise RuntimeError("wallet scan mismatch")
        write_csv(out / "live.csv", receipts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--only", choices=("live", "rollover"))
    opts = parser.parse_args()
    opts.out.mkdir(parents=True, exist_ok=True)
    if opts.only != "live":
        transitions(opts.out)
    if opts.only != "rollover":
        live(opts.out)


if __name__ == "__main__":
    main()
