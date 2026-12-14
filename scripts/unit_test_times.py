"""Measure how long each of fx's unit tests takes, for the shard weights.

fork(byok): CI deals the unit tests to shards by weight
(scripts/unit_test_shards.py); a group's weight counts the seconds its tests
took to run, kept in scripts/unit_test_weights.json. To measure them again:

  zig build -Doptimize=ReleaseSafe
  zig build install-test -Doptimize=ReleaseSafe
  python3 -m scripts.unit_test_times run zig-out/bin/fx-test [seconds] > /tmp/unit-test-times.tsv
  python3 -m scripts.unit_test_times weights /tmp/unit-test-times.tsv > scripts/unit_test_weights.json

`run` drives the test binary the way `zig build test` does (the test runner's
--listen protocol), one test at a time, and prints the seconds, the result
and the name of each test. A test that crashes the binary or runs past the
time limit (600 seconds, or a third argument) is recorded with its time and
the binary starts again from the next test. The whole suite takes about 15 minutes on four cores. `weights` adds the
seconds up by the groups unit_test_shards.py deals, keeping groups of one
second or more.
"""

from __future__ import annotations

import json
import os
import select
import struct
import subprocess
import sys
import time
from collections import defaultdict

from scripts import unit_test_shards

# std.zig.Client.Message.Tag and std.zig.Server.Message.Tag (Zig 0.17.1).
CLIENT_EXIT = 0
CLIENT_QUERY_TEST_METADATA = 4
CLIENT_RUN_TEST = 5
SERVER_TEST_METADATA = 3
SERVER_TEST_RESULTS = 4
SERVER_TEST_STARTED = 5
STATUSES = ("pass", "fail", "skip", "unknown")
MIN_GROUP_SECONDS = 1.0


class Runner:
    def __init__(self, binary: str):
        self.binary = binary
        self.process: subprocess.Popen[bytes] | None = None

    def start(self) -> None:
        self.process = subprocess.Popen(
            [self.binary, "--listen=-"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        self.receive(time.monotonic() + 60)  # zig_version

    def stop(self) -> None:
        if self.process is not None:
            self.process.kill()
            self.process.wait()
            self.process = None

    def send(self, tag: int, body: bytes = b"") -> None:
        assert self.process is not None and self.process.stdin is not None
        self.process.stdin.write(struct.pack("<II", tag, len(body)) + body)
        self.process.stdin.flush()

    def read(self, count: int, deadline: float) -> bytes:
        assert self.process is not None and self.process.stdout is not None
        fd = self.process.stdout.fileno()
        data = b""
        while len(data) < count:
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([fd], [], [], left)[0]:
                raise TimeoutError
            chunk = os.read(fd, count - len(data))
            if not chunk:
                raise EOFError
            data += chunk
        return data

    def receive(self, deadline: float) -> tuple[int, bytes]:
        tag, length = struct.unpack("<II", self.read(8, deadline))
        return tag, self.read(length, deadline) if length else b""

    def names(self) -> list[str]:
        self.send(CLIENT_QUERY_TEST_METADATA)
        tag, body = self.receive(time.monotonic() + 120)
        if tag != SERVER_TEST_METADATA:
            raise RuntimeError(f"expected test metadata, got message {tag}")
        _, count = struct.unpack("<II", body[:8])
        offsets = struct.unpack(f"<{count}I", body[8 : 8 + 4 * count])
        strings = body[8 + 8 * count :]
        return [strings[offset : strings.index(b"\0", offset)].decode("utf-8", "replace") for offset in offsets]

    def run_test(self, index: int, timeout: float) -> tuple[float, str]:
        self.send(CLIENT_RUN_TEST, struct.pack("<I", index))
        started = time.monotonic()
        while True:
            tag, body = self.receive(started + timeout)
            if tag == SERVER_TEST_STARTED:
                started = time.monotonic()
            elif tag == SERVER_TEST_RESULTS:
                _, flags = struct.unpack("<IQ", body[:12])
                return time.monotonic() - started, STATUSES[flags & 3]


def run(binary: str, timeout: float) -> int:
    runner = Runner(binary)
    runner.start()
    names = runner.names()
    for index, name in enumerate(names):
        started = time.monotonic()
        try:
            seconds, status = runner.run_test(index, timeout)
        except (TimeoutError, EOFError, BrokenPipeError) as error:
            seconds, status = time.monotonic() - started, type(error).__name__
            runner.stop()
            runner.start()
        print(f"{seconds:.4f}\t{status}\t{name}", flush=True)
    runner.send(CLIENT_EXIT)
    return 0


def weights(times_path: str) -> dict[str, object]:
    files = unit_test_shards.test_files()
    prefixes = sorted(
        ((unit_test_shards.test_name_prefix(namespace), namespace) for namespace in files),
        key=lambda item: -len(item[0]),
    )
    seconds: dict[str, float] = defaultdict(float)
    with open(times_path, encoding="utf-8") as times:
        for line in times:
            took, _, name = line.rstrip("\n").split("\t", 2)
            for prefix, namespace in prefixes:
                if name.startswith(prefix):
                    seconds[unit_test_shards.group_of(namespace)] += float(took)
                    break
    kept = {group: round(value, 1) for group, value in sorted(seconds.items()) if value >= MIN_GROUP_SECONDS}
    return {
        "about": "Seconds each unit test group took to run; see scripts/unit_test_times.py.",
        "seconds": kept,
    }


def main(argv: list[str]) -> int:
    if len(argv) in (3, 4) and argv[1] == "run":
        return run(argv[2], float(argv[3]) if len(argv) == 4 else 600.0)
    if len(argv) == 3 and argv[1] == "weights":
        json.dump(weights(argv[2]), sys.stdout, indent=2)
        sys.stdout.write("\n")
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
