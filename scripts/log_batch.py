"""Amortize Nargo startup across independent wallet operations."""

import re
import shutil
import subprocess

from log_wallet import SOURCE, NARGO, inputs, limbs, run


class BatchCurve:
    def __init__(self, root, batch=32):
        self.root = root
        self.batch = batch
        if batch < 2:
            raise ValueError("expected batch width >= 2")
        helpers = (SOURCE / "src/main.nr").read_text().split("fn main(")[0]
        program = (
            helpers.replace("use size::{CAP, DEPTH};", "use size::DEPTH;")
            + (SOURCE / "batch_view.nr").read_text()
        )
        for n in (1, batch):
            path = root / str(n)
            (path / "src").mkdir(parents=True)
            shutil.copy(SOURCE / "Nargo.toml", path)
            shutil.copy(SOURCE / "src/size.nr", path / "src")
            (path / "src/main.nr").write_text(program.replace("BATCH", str(n)))
            run(
                NARGO,
                "compile",
                "--silence-warnings",
                cwd=path,
                stdout=subprocess.DEVNULL,
            )

    def many(self, keys, points=None):
        if points is not None and len(keys) != len(points):
            raise ValueError("one scalar per point")
        out = []
        for i in range(0, len(keys), self.batch):
            scalars = keys[i : i + self.batch]
            length = len(scalars)
            width = 1 if length == 1 else self.batch
            p = self.root / str(width)
            qs = [(0, 0)] * length if points is None else points[i : i + length]
            inputs(
                p / "Prover.toml",
                dict(
                    secrets=[
                        limbs(x) for x in scalars + [scalars[-1]] * (width - length)
                    ],
                    points=[list(q) for q in qs + [qs[-1]] * (width - length)],
                    enroll=points is None,
                ),
            )
            result = run(
                NARGO, "execute", "--silence-warnings", cwd=p, stdout=subprocess.PIPE
            )
            values = [
                int(s, 0)
                for s in result.stdout.splitlines()
                if re.fullmatch(r"0x[\da-fA-F]+|\d+", s)
            ]
            if len(values) != 2 * width:
                raise RuntimeError("unexpected point array")
            out.extend(zip(values[: 2 * length : 2], values[1 : 2 * length : 2]))
        return out

    def multiply(self, secret, point=None):
        return self.many([secret], None if point is None else [point])[0]
