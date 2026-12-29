# ~{@ stash

A fast, minimal CLI tool for saving command output and files for later use—built to fit naturally into Unix pipelines and everyday terminal workflows.

## At a Glance

```sh
# Stash piped output, a file, or tap the middle of a pipeline
echo "hello world" | stash
stash push build.zig
find src -type f | stash | wc -l

# Inspect, read, tag, and search
stash ls -l
stash cat @1
stash attr @2 note=build
stash grep "stash"
```

```text
$ stash ls -l -a +note
ghvg4s0b    104B  Apr 11 05:48           src/main.zig src/app.zig src/cmd.zig src/completion.zig ...
z70pc1xm    2.1K  Apr 11 05:11  *  build const std = @import("std"); pub fn build(b: *std.Build) ...
wve1pgsd     12B  Apr 11 05:08           hello world
```

## Core Ideas

- **Pipeline-native** — Reads from stdin or files. Placed in the middle of a pipe, `stash` automatically acts like `tee`, saving the stream while passing it through.
- **Plain files, no database** — Every entry is stored as raw bytes under `~/.stash/data/<ulid>` with flat `key=value` metadata in `~/.stash/attr/<ulid>` (override with `STASH_DIR`). Standard tools like `file`, `rsync`, and `rg` work directly on the store.
- **Stack & ID references** — Address entries by recency (`@1`, `@2`) or by short/full ULID (`wve1pgsd`), newest first.
- **Attributes & pockets** — Attach arbitrary `key=value` attributes at creation time or later, filter and format `ls` output, search with `stash grep`, and organize entries into pockets (`--pocket` / `STASH_POCKET`).
- **Fast & self-contained** — Written in Zig with zero runtime dependencies.

## AI Agent Integration

[`stash-context`](https://github.com/vrypan/stash-context) is a companion project providing an agent-agnostic skill, helper scripts, and terminal UI for coding agents (Claude Code, Gemini CLI, Codex, Antigravity, etc.):

- **Park explorations** into a shared agent store (`~/.local/share/stash-agents`) before rewinding or compacting your chat, keeping your personal `~/.stash` clean.
- **Recall context** later in any session or across different agents, or browse it interactively with `stash-context-tui`.
- **Auto-stash transcripts** before compaction via an optional pre-compaction hook.

Install with Homebrew (includes `stash-context-tui`, `stash-ctx`, and `stash-transcript`):

```sh
brew install vrypan/tap/stash-context
```

Then wire up the skill in your coding agent, or install the skill and scripts directly via your agent—see [`vrypan/stash-context`](https://github.com/vrypan/stash-context) for details.

## Quick Installation

**Homebrew**

```sh
brew install vrypan/tap/stash
```

**Pre-built binaries**

Download from [GitHub Releases](https://github.com/vrypan/stash/releases).

**From source** (requires Zig 0.17.0+)

```sh
zig build -Doptimize=ReleaseSmall
cp zig-out/bin/stash /usr/local/bin/stash
```

For bash, zsh, and fish completions, see [docs/completion.md](docs/completion.md).

## Documentation

| Document | What it covers |
| --- | --- |
| [Usage Guide](docs/usage.md) | Everyday workflows, stack refs, replacing and removing entries |
| [CLI Reference](docs/reference.md) | Complete command, option, format-string, and storage reference |
| [Examples](docs/examples.md) | End-to-end workflows, [config snapshots](docs/stash-config-files.md), and [`stash tee` vs `tee`](docs/stash-vs-tee.md) |
| [Shell Completion](docs/completion.md) | Tab completion setup for bash, zsh, and fish |
| [Scripts & Integrations](scripts/README.md) | Starship prompt, `fzf`, `rg`, SSH sync (`rstash`, `stash-copy`), `stash-bookmark`, and pocket switching |
| [`stash-context`](https://github.com/vrypan/stash-context) | AI agent skill, hook, and TUI for parking and recalling session context |
| [Benchmarks](tests/benchmarks/README.md) | Running the CLI performance benchmark suite |

---

*In case you wonder, `~{@` is an ASCII-art acorn.*
