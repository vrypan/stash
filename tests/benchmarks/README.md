# Performance Benchmarks

Run `make bench` with Zig and Python 3.8+ to benchmark the `ReleaseSmall` CLI.
The suite creates temporary stores, ignores your `STASH_DIR` and `STASH_POCKET`,
and removes the fixtures when it finishes.

By default, the suite seeds 1,000 entries and reports median, minimum, and
maximum wall time for 15 runs after one warm-up per case. Each sample includes
process startup and sends stdout to the null device. Setup and verification
are outside the timer.

- Compare the first 20 entries with full listings in long and JSON formats.
- Measure attribute lookup and the first long listing after an attribute
  update invalidates the list cache. The update itself is untimed.
- Read a 10 MiB entry and push a short message into a fresh store.
- Search for zero matches, one match, and one match per entry. Repeat the
  frequent search with JSON output and with ASCII case folding. A separate
  search scans a 10 MiB text entry with a single match on the last line.

The suite checks match counts before timing. On macOS and Linux, each grep
case also runs 15 times by default in a separate pass to measure peak resident
memory per process. The table shows the median peak in MiB. JSON includes
all timing and memory samples. The saved reference is [baseline.json](baseline.json).

For a quick check or to save raw samples for comparison, run:

```sh
make bench BENCH_ARGS="--entries 100 --runs 3"
make -s bench BENCH_ARGS="--json" > baseline.json
```

Use the same machine, build mode, and entry count for comparisons.
To measure an existing build, run `python3 tests/benchmarks/cli.py --binary PATH`.
