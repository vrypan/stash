# `stash tee` vs `tee`

A common pattern for saving command output while watching it live is:

```bash
make 2>&1 | tee build.log
```

It works, but it forces you to invent filenames (`build2.log`, `build-nodeps3.log`),
risks overwriting earlier runs, leaves log files in your working directory, and
requires manual cleanup.

With `stash tee`, output streams live to your terminal while each run is saved
as a timestamped entry:

```bash
make 2>&1 | stash tee
```

Inspect and read previous runs by ID or recency:

```bash
$ stash ls -l
ak4x9sr1   99B  Apr  2 22:03     zig build -Doptimize=ReleaseSmall ...
n5pwa78h   99B  Apr  2 22:03     zig build -Doptimize=ReleaseSmall ...
90e66f4b   99B  Apr  2 22:01     zig build -Doptimize=ReleaseSmall ...
aczsve56   99B  Apr  2 21:58     zig build -Doptimize=ReleaseSmall ...

stash cat ak4x9sr1
stash cat @1
```

Attach metadata at creation time or later:

```bash
# Tag an existing entry
stash attr @1 cc=gcc-15.2.0 note=blake3

$ stash ls -l -a +cc -a +note
ak4x9sr1   99B  Apr  2 22:03  *  gcc-15.2.0  blake3  zig build -Doptimize=ReleaseSmall ...
n5pwa78h   99B  Apr  2 22:03  *  gcc-15.1.0          zig build -Doptimize=ReleaseSmall ...

# Or tag at creation time
make build 2>&1 | stash tee -a type=build
make test  2>&1 | stash tee -a type=test

# Clean up old runs
$ stash rm --before n5pwa78h
Remove 2 entries older than n5pwa78h? [y/N] y
```

**`tee` writes to a file. `stash tee` writes to history.**

## Return Codes

`stash tee` matches `tee` in pipelines while also preserving captured output if
a stream is interrupted.

| Situation | `tee` | `stash tee` |
| --- | --- | --- |
| Normal completion | `0` | `0` |
| Downstream closes early (`head`, `column`, etc.) | typically `0` | `0` |
| `Ctrl-C` / `SIGINT` | `130` | `130` |
| `SIGTERM` | `143` | `143` |
| Non-signal I/O or processing error | non-zero | `1` |

### `--save-on-error`

`stash tee` accepts `--save-on-error=true|false` (default: `true`).

- When `true`: if bytes were captured before `SIGINT`, `SIGTERM`, or an I/O
  error, `stash tee` saves a partial entry with `partial=true` and exits `130`,
  `143`, or `1` respectively.
- When `false`: interrupted runs are not saved.
- Downstream broken pipes are separate from `--save-on-error`: `stash tee`
  exits `0` and keeps any captured input.
