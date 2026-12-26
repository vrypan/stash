"""Measure end-to-end stash CLI latency using disposable stores."""

import argparse
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time


def positive(value):
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=Path("zig-out/bin/stash"))
    parser.add_argument("--entries", type=positive, default=1000)
    parser.add_argument("--runs", type=positive, default=15)
    parser.add_argument("--json", action="store_true", help="emit results and raw samples")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="stash-bench-") as root:
        benchmark(args, Path(root).resolve())


def benchmark(args, root):
    binary = str(args.binary.resolve(strict=True))
    env = dict(os.environ, HOME=str(root), STASH_DIR=str(root / "entries"), LC_ALL="C")
    env.pop("STASH_POCKET", None)
    results = {}

    def run(*command, store=env, data=None, capture=False):
        return subprocess.run(
            [binary, *command], env=store, check=True, input=data,
            stdin=subprocess.DEVNULL if data is None else None,
            stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
        ).stdout

    version = run("--version", capture=True).decode().strip()
    if not args.json:
        print(f"{version} | {args.entries} entries | {args.runs} runs per case", flush=True)
        print(f"{'Command':<32} {'Median ms':>10} {'Min ms':>10} {'Max ms':>10}")

    def measure(name, *command, store=env, data=None, prepare=None):
        samples = []
        for i in range(args.runs + 1):
            if prepare:
                prepare(i)
            start = time.perf_counter_ns()
            run(*command, store=store, data=data)
            elapsed = time.perf_counter_ns() - start
            if i:  # Discard one warm-up per case.
                samples.append(elapsed / 1e6)
        median = statistics.median(samples)
        results[name] = {"median_ms": median, "samples_ms": samples}
        if not args.json:
            print(f"{name:<32} {median:10.3f} {min(samples):10.3f} {max(samples):10.3f}", flush=True)

    for i in range(args.entries):
        attrs = ["-a", f"filename=file-{i}.txt"]
        if i % 2 == 0:
            attrs.extend(["-a", "source=bench"])
        if i % 3 == 0:
            attrs.extend(["-a", "stage=raw"])
        run("push", *attrs, data=f"entry-{i}\npreview line {i}\nmetadata {i % 17}\n".encode())

    # Check fixture size and populate the list cache before timing.
    if len(json.loads(run("ls", "--json", capture=True))) != args.entries:
        raise RuntimeError("unexpected number of entries in benchmark store")

    measure("ls -l -n 20", "ls", "-l", "-n", "20", "--width", "80")
    measure("ls -l", "ls", "-l", "--width", "80")
    measure("ls --json -n 20", "ls", "--json", "-n", "20")
    measure("ls --json", "ls", "--json")
    measure("attr @1 --preview", "attr", "@1", "--preview")
    measure("ls -l after attr update", "ls", "-l", "--width", "80",
            prepare=lambda i: run("attr", "@1", f"revision={i}"))

    large = dict(env, STASH_DIR=str(root / "large"))
    payload = b"x" * (10 * 1024 * 1024)
    run("push", store=large, data=payload)
    if run("cat", "@1", store=large, capture=True) != payload:
        raise RuntimeError("cat did not return the full payload")
    measure("cat @1 (10 MiB)", "cat", "@1", store=large)

    empty = env.copy()

    def fresh_store(_):
        empty["STASH_DIR"] = tempfile.mkdtemp(dir=root)

    measure("push (empty store)", "push", store=empty, data=b"benchmark entry\n",
            prepare=fresh_store)

    if args.json:
        print(json.dumps({"version": version, "platform": platform.platform(),
                          "entries": args.entries, "runs": args.runs,
                          "results": results}, indent=2))


if __name__ == "__main__":
    main()
