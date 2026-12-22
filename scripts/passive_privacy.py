"""Exact single-guess probabilities for two positive issues with one payer label.

Only the sorted lists, policy, passive set and passive credits are observed.
Use rational weights throughout. The first recipient is the target.
"""

import argparse
import csv
from fractions import Fraction as F
from functools import lru_cache
from math import comb
from pathlib import Path
from typing import NamedTuple

from benchmark_set_privacy import distribution

POLICIES = ("pin", "redraw", "replace")


class Scores(NamedTuple):
    payer: F
    recipient: F
    disclosed: F
    unique_payer: F

    @property
    def hidden(self):
        if self.disclosed < 1:
            return (self.recipient - self.disclosed) / (1 - self.disclosed)
        return None


@lru_cache(maxsize=4096)
def sample(n, good, draws):
    """Hypergeometric weights for the number of active accounts in a sample."""
    if not (0 <= good <= n and 0 <= draws <= n):
        raise ValueError("invalid population")
    total = comb(n, draws)
    return tuple(
        (x, F(comb(good, x) * comb(n - good, draws - x), total))
        for x in range(max(0, draws - n + good), min(draws, good) + 1)
    )


def scores(n, m, c, policy):
    if not (2 <= m <= n and 0 <= c < n and policy in POLICIES):
        raise ValueError("invalid observer model")
    exposed = F(c, n - 1)
    payer = recipient = unique = F(0)
    if policy == "replace":
        # Conditional on u active members in S, T samples m-1 out of n-1,
        # including k-1 of the other u-1 active members in S.
        for u0, a in sample(n - 1, n - 1 - c, m - 1):
            u = 1 + u0
            for k0, b in sample(n - 1, u0, m - 1):
                k = 1 + k0
                mass = a * b
                payer += mass / k
                unique += mass * (k == 1)
            # If all u active members recur, the hidden recipient marginal
            # is uniform on u. Otherwise any active S-only member wins.
            full = F(comb(n - u, m - u), comb(n - 1, m - 1))
            recipient += a * (m - u + 1 - full / u) / (m - 1)
    else:
        # Conditional on a fixed recipient's exposure and common list size,
        # the j-2 common covers are a uniform sample of the other n-2.
        overlap = {m: F(1)} if policy == "pin" else distribution(n, m, 2)
        for hidden, weight in [(0, exposed), (1, 1 - exposed)]:
            if not weight:
                continue
            for j, pj in overlap.items():
                for x, px in sample(n - 2, n - c - 1 - hidden, j - 2):
                    k = 1 + hidden + x
                    mass = weight * pj * px
                    payer += mass / k
                    unique += mass * (k == 1)
                    recipient += mass / k if hidden else mass
    return Scores(payer, recipient, exposed, unique)


def table():
    for n in (8, 16, 32, 64, 128, 256):
        for m in (4, 8, 16, 32, 64, 128):
            if m > n:
                continue
            for c in (0, n // 8, n // 4, n // 2, n - 1):
                for policy in POLICIES:
                    s = scores(n, m, c, policy)
                    yield dict(
                        registry=n,
                        width=m,
                        passive=c,
                        policy=policy,
                        payer_guess=float(s.payer),
                        recipient_guess=float(s.recipient),
                        recipient_exposed=float(s.disclosed),
                        hidden_recipient_guess="" if s.hidden is None else float(s.hidden),
                        unique_payer=float(s.unique_payer),
                    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    path = parser.parse_args().output
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as stream:
        rows = list(table())
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    print(f"{len(rows)} exact policy evaluations")
