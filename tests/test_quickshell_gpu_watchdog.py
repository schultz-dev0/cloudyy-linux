from __future__ import annotations

import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "bin/cloudyy-quickshell-gpu-watchdog"


def line(ts: float, msg: str) -> str:
    return f"{ts:.6f} host qs[1]: {msg}"


FAIL = "WARN qt.qpa.wayland: eglSwapBuffers failed with 0x3000, surface: 0x1"


def channel_failure(ts: int) -> str:
    return (f"{ts}.000000 host kernel: NVRM: GPU0 rpcRmApiAlloc_GSP: GspRmAlloc failed: "
            "hClass=0x0000ca6f; paramsStatus=0x00000063; status=0x00000063")


class WatchdogTest(unittest.TestCase):
    def restarts(self, lines: list[str]) -> int:
        with tempfile.TemporaryDirectory() as tmp:
            bin_dir = Path(tmp)
            (bin_dir / "journal").write_text("\n".join(lines) + "\n")
            calls = bin_dir / "calls"
            fakes = {
                "journalctl": f'cat "{bin_dir}/journal"',
                "systemctl": f'echo "$*" >> "{calls}"',
                "notify-send": "true",
            }
            for name, body in fakes.items():
                path = bin_dir / name
                path.write_text(textwrap.dedent(f"#!/bin/sh\n{body}\n"))
                path.chmod(0o755)
            env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}"}
            subprocess.run([str(SCRIPT)], env=env, check=True, timeout=10)
            return len(calls.read_text().splitlines()) if calls.exists() else 0

    def test_burst_restarts_once_then_cools_down(self):
        burst = [line(1000 + i, FAIL) for i in range(6)]
        later = [line(1060 + i, FAIL) for i in range(3)]  # inside the 120 s cooldown
        self.assertEqual(self.restarts(burst + later), 1)

    def test_burst_after_cooldown_restarts_again(self):
        first = [line(1000 + i, FAIL) for i in range(3)]
        second = [line(1200 + i, FAIL) for i in range(3)]
        self.assertEqual(self.restarts(first + second), 2)

    def test_sparse_failures_and_other_lines_ignored(self):
        sparse = [line(1000 + 11 * i, FAIL) for i in range(5)]  # never 3 within 10 s
        noise = [line(2000 + i, "WARN scene: something else") for i in range(10)]
        self.assertEqual(self.restarts(sparse + noise), 0)

    def test_sparse_swap_failure_with_repeated_channel_failures(self):
        # Dec 22: NVIDIA logged several retries per launch, but qs reported only one lost swap.
        failures = [channel_failure(t) for t in (1000, 1009, 1022)]
        swap = [line(1024, FAIL)]
        self.assertEqual(self.restarts(failures + swap), 1)
        self.assertEqual(self.restarts(swap + [channel_failure(t) for t in (1030, 1040, 1050)]), 1)
        self.assertEqual(self.restarts(failures), 0)
        self.assertEqual(self.restarts([channel_failure(1000)] * 20 + swap), 0)
        self.assertEqual(self.restarts(failures + [line(1100, FAIL)]), 0)


if __name__ == "__main__":
    unittest.main()
