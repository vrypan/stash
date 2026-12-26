# ~{@ stash

`stash` is a small, efficient command line tool that saves data for future reference and integrates nicely
with command line workflows.

Stash piped output or files
```
$ echo "hello world" | stash
$ stash Cargo.toml
$ stash demos/words.gif
```

Inspect your stash
```
$ stash ls -l

jhec0b9h  292.1K  Apr 11 05:15  *  GIF89a......1......... .. !..$..... ..&..#..(..%..+.....(..R...
z70pc1xm    777B  Apr 11 05:11  *  [package] name = "stash-cli" version = "0.6.0" edition = "20...
wve1pgsd     12B  Apr 11 05:08     hello world
```
Read stash entries
```
$ stash cat wve1pgsd
hello world

$stash cat @2 | wc -l
  35
```

Stash in the middle of a pipe
```
$ find src -type f | stash tee | wc -l
      15

$ stash cat @1 | head

src/cmd/rm.rs
src/cmd/ls.rs
src/cmd/attr.rs
src/cmd/path.rs
src/cmd/mod.rs
src/cmd/push.rs
src/display.rs
src/lib.rs
src/preview.rs
```

Set arbitrary attributes to each entry, either at creation time or later.

```
$ stash attr wve1pgsd note=test
$ stash attr jhec0b9h note=test type=gif

$ stash ls -l -a +note -a +type
ghvg4s0b    231B  Apr 11 05:48                src/cmd/rm.rs src/cmd/ls.rs src/cmd/log.rs src/cmd/attr.rs s...
jhec0b9h  292.1K  Apr 11 05:15  *  test  gif  GIF89a......1......... .. !..$..... ..&..#..(..%..+.....(..R...
z70pc1xm    777B  Apr 11 05:11  *             [package] name = "stash-cli" version = "0.6.0" edition = "20...
wve1pgsd     12B  Apr 11 05:08  *  test       hello world
```

Everything is stored as plain files under `~/.shtash` (or `$STASH_DIR` if you set it).
No fancy databases or complex data formats.

```
$ stash ls --date --id=full --preview --reverse

01knxf1n5ffvk9jsm8wve1pgsd  Apr 11 05:08  hello world
01knxf6yj2tdgj4k8kz70pc1xm  Apr 11 05:11  [package] name = "stash-cli" version = "0.6.0" edition = "20...
01knxfeb2hgmybg39ajhec0b9h  Apr 11 05:15  GIF89a......1......... .. !..$..... ..&..#..(..%..+.....(..R...
01knxhb7pa2wnsm0djghvg4s0b  Apr 11 05:48  src/cmd/rm.rs src/cmd/ls.rs src/cmd/log.rs src/cmd/attr.rs s...

$ file .stash/data/*

.stash/data/01knxf1n5ffvk9jsm8wve1pgsd: ASCII text
.stash/data/01knxf6yj2tdgj4k8kz70pc1xm: ASCII text
.stash/data/01knxfeb2hgmybg39ajhec0b9h: GIF image data, version 89a, 1200 x 900
.stash/data/01knxhb7pa2wnsm0djghvg4s0b: ASCII text
```

## Documentation
- Usage guide, and examples: [docs/](docs)
- Scripts and CLI integrations (ripgrep, starship, ssh, fzf, etc.): [scripts/](scripts/)


## Installation

### From Source

Build the Zig binary and copy it to a location in your `PATH`:

```bash
zig build -Doptimize=ReleaseSmall
cp zig-out/bin/stash /usr/local/bin/stash
```

Requires Zig 0.17.0 or newer.

### Pre-built binaries

Available under [releases](https://github.com/vrypan/stash/releases).

### Homebrew

```bash
brew install vrypan/tap/stash
```

### Shell completion

See [docs/completion.md](docs/completion.md) for bash, zsh, and fish setup instructions.

### Shell support

For shell-specific helper scripts, check [scripts/](scripts/).

### Radicle

To clone this repository on Radicle, simply run:

```
rad clone rad://z85T45pTjMh8gfQ8PPbTuNem8mPC
```

## Performance benchmarks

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
all timing and memory samples. The saved reference is [benchmarks/baseline.json](benchmarks/baseline.json).

For a quick check or to save raw samples for comparison, run:

```sh
make bench BENCH_ARGS="--entries 100 --runs 3"
make -s bench BENCH_ARGS="--json" > baseline.json
```

Use the same machine, build mode, and entry count for comparisons.
To measure an existing build, run `python3 benchmarks/cli.py --binary PATH`.

## ~{@

In case you wonder, `~{@` is an ASCII-art acorn
