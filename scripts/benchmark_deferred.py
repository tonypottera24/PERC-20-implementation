"""Measure viewing, deferred prefix work and returning to payment on one settled log."""

import argparse
from itertools import islice
from pathlib import Path
from secrets import token_bytes
import tempfile
from time import perf_counter_ns

from benchmark_inbox import write_csv
from benchmark_private_log import ms
from benchmark_private_transfer import local_node
from benchmark_recursive_log import packet, restore_after_probe
from deferred_log import DeferredWallet
from incremental_log import Head
from online_trace import FUNDS, H, N, W, Trace, require

IDLE = tuple(i for i in range(N) if i not in (3, 4))
MODES = ("eager", "background", "deferred")
PRECOMPUTE = 12


def client(trace, i):
    return DeferredWallet(
        trace.actors[i], trace.directory, trace.curve, trace.probe.prover, W
    )


def observe(trace, out):
    """Replay finalized events one at a time to all nonparticipants and a control."""
    views = {i: client(trace, i) for i in IDLE}
    background = client(trace, 0)
    rows = []
    head = Head(0, 0)
    for h, record in enumerate(trace.probe.records, 1):
        head = Head(h, record.extend(head.prefix))
        for i, view in [*views.items(), (0, background)]:
            start = perf_counter_ns()
            view.observe(view.head, [record], head)
            elapsed = ms(start)
            blocks, extra = 0, 0.0
            if view is background and h == PRECOMPUTE:
                start = perf_counter_ns()
                blocks = view.catch_up(islice(trace.probe.records, h))["blocks"]
                extra = ms(start)
                require(blocks == 1 and view.offset == W, "background checkpoint")
            require(view.cursor == (FUNDS[i], 0, head.prefix), "view mismatch")
            rows.append(
                dict(
                    mode="background" if view is background else "deferred",
                    height=h,
                    wallet=i,
                    balance=view.cursor[0],
                    version=view.cursor[1],
                    saved=view.saved.height,
                    offset=view.offset,
                    blocks=blocks,
                    observe_ms=elapsed,
                    background_ms=extra,
                )
            )
        print("observed", h, flush=True)
    require(head == Head(H, trace.probe.prefix), "history mismatch")
    write_csv(out / "views.csv", rows)
    return views, background


def payments(trace, out, views, background):
    """Rotate all three policies. Each independent payment starts with its saved state."""
    probe = trace.probe
    key = token_bytes(32)
    head = views[0].head
    caches = {
        mode: w.seal(key)
        for mode, w in zip(MODES, (trace.clients[0], background, views[0]), strict=True)
    }
    rows, tag, requests = [], None, {}
    for trial in range(3):
        for position, mode in enumerate(MODES[trial:] + MODES[:trial]):
            eager = mode == "eager"
            wallet = trace.client(0) if eager else client(trace, 0)
            wallet.restore(key, caches[mode], head)
            saved = H if eager else wallet.saved.height
            before = wallet.state.offset if eager else wallet.offset
            start = perf_counter_ns()
            if not eager:
                wallet.catch_up(islice(probe.records, saved, None))
            catch = ms(start) if not eager else 0.0
            proof, data, w, p = wallet.prove(5, 40, probe.prove)
            req = packet(proof, data, H, 0, w, p)
            ready = ms(start)
            after = wallet.state.offset if eager else wallet.offset
            require(
                after == 8 and saved in (0, PRECOMPUTE, H), "unexpected saved prefix"
            )
            if tag is None:
                tag = req.record.tag
            require(req.record.tag == tag, "payer version mismatch")
            with restore_after_probe(probe):
                info = probe.deliver(req)
                require(info["head"] == H + 1, "payment did not settle")
            requests[mode] = req
            rows.append(
                dict(
                    trial=trial + 1,
                    position=position,
                    mode=mode,
                    saved=saved,
                    offset=before,
                    replayed=H - saved,
                    blocks=(after - before) // W,
                    cache_bytes=len(caches[mode]),
                    catch_ms=catch,
                    ready_ms=ready,
                    **info,
                )
            )
            print("issued", rows[-1], flush=True)
            write_csv(out / "return.csv", rows)
    return requests


def forward(trace, out, views, requests):
    """Keep the deferred payment, check competing packets, then spend the new credit."""
    probe = trace.probe
    rows = []

    def submit(label, req, ok, ready=0.0):
        info = probe.deliver(req, ok)
        rows.append(dict(case=label, ready_ms=ready, **info))
        print("delivery", rows[-1], flush=True)

    submit("pay", requests["deferred"], True)
    submit("same-version", requests["eager"], False)
    submit("retry", requests["deferred"], False)
    recipient = views[5]
    head = Head(H + 1, probe.prefix)
    recipient.observe(recipient.head, [probe.records[-1]], head)
    require(recipient.cursor == (45, 0, head.prefix), "missing payment")
    key = token_bytes(32)
    returning = client(trace, 5)
    returning.restore(key, recipient.seal(key), head)
    start = perf_counter_ns()
    proof, data, w, p = returning.prove(6, 45, probe.prove, iter(probe.records))
    req = packet(proof, data, H + 1, 0, w, p)
    ready = ms(start)
    require(returning.offset == 12 and returning.saved == head, "missing catch-up")
    submit("forward", req, True, ready)
    returning.observe(head, [probe.records[-1]], Head(H + 2, probe.prefix))
    require(returning.cursor == (0, 1, probe.prefix), "wrong outgoing cursor")
    balances = FUNDS.copy()
    balances[0], balances[5], balances[6] = 60, 0, 50
    versions = [0] * N
    versions[3] = versions[4] = H // 2
    versions[0] = versions[5] = 1
    trace.check(balances, versions)
    write_csv(out / "forward.csv", rows)


def experiments(trace, out):
    views, background = observe(trace, out)
    requests = payments(trace, out, views, background)
    forward(trace, out, views, requests)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    with (
        tempfile.TemporaryDirectory(prefix="perc20-deferred-") as tmp,
        local_node() as node,
    ):
        trace = Trace(node, Path(tmp))
        trace.history(args.out)
        experiments(trace, args.out)


if __name__ == "__main__":
    main()
