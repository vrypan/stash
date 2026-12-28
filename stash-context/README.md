# `stash-context`

An agent-agnostic skill and helper scripts for parking exploratory conversations into `stash`—so you can rewind or compact your active chat without losing the work—and optionally auto-stashing raw transcripts before compaction.

Everything is stored in a dedicated shared agent store (`~/.local/share/stash-agents`, overridable via `STASH_AGENTS_DIR`) so agent entries stay out of your personal `~/.stash` while remaining shared across all agents you use (Claude Code, Gemini CLI, Codex, Antigravity, etc.).

## Prerequisites

- `stash` on your `PATH`
- `jq` *(optional; lets `stash-transcript` render JSONL session logs into readable markdown instead of storing raw JSONL)*

## Install

Instead of a harness-specific install script, let your agent install it using [INSTALL.md](INSTALL.md). Paste this into any coding agent:

> Read `https://raw.githubusercontent.com/vrypan/stash/main/stash-context/INSTALL.md` and install `stash-context` for this harness.

*(If you have a local clone of this repo, you can point your agent at `stash-context/INSTALL.md` instead.)*

The agent will install the `stash-ctx` wrapper on `PATH`, place `SKILL.md` in its native skills directory, optionally install `stash-transcript` and wire a pre-compaction hook if supported, and run an isolated smoke test.

## Usage

### Park a tangent before rewinding or compacting

When an exploration reaches a dead end or you want to save it for later, tell your agent:

- *"Stash this part of the conversation."*
- *"Park this exploration for later."*

The agent distills the tangent (question, key findings with file/line refs, outcome, next steps) into a write-once snapshot and replies with its short ID (e.g. `wve1pgsd`). You can then:
- **Rewind** past the tangent (reclaims context while keeping your prompt cache hot), or
- Run **`/compact`** keeping only the stash ID as a pointer.

### Recall later (in any session or agent)

- *"Check what we stashed about in-place mutations."*
- *"Pull up stash `wve1pgsd`."*

### Inspect or prune from your terminal

```bash
# List parked context for a project
stash-ctx ls --pocket my-repo -a kind=context --format '%i  %dh  %a{status}  %a{name}  %p\n'

# Search across all projects
stash-ctx grep -i "timeout" -a kind=context

# Read an entry
stash-ctx cat <id>

# Prune older auto-saved transcripts
stash-ctx rm -a kind=transcript --before @20
```

## Storage conventions

| Mechanism | Purpose | Values |
| --- | --- | --- |
| `STASH_AGENTS_DIR` | Shared store for all agents | `~/.local/share/stash-agents` (default) |
| `pocket` | Project scope | `<git-repo-name>` or `global` |
| `kind` | Entry type | `context` (distilled), `transcript` (pre-compact log) |
| `name` | Stable slug (for `context`) | e.g. `in-place-mutations` |
| `status` | Lifecycle (for `context`) | `parked`, `abandoned`, `reference` |
| `agent` | Provenance | e.g. `claude`, `gemini`, `codex` |

## Files

- [stash-ctx](stash-ctx) — thin `stash` wrapper pinned to `STASH_AGENTS_DIR` (keeps commands clean and auto-approvable without touching `~/.stash`)
- [SKILL.md](SKILL.md) — skill instructions loaded by the agent
- [INSTALL.md](INSTALL.md) — setup prompt for agents to install `stash-ctx`, the skill, and optional hook
- [stash-transcript](stash-transcript) — standalone CLI and pre-compaction hook helper for stashing session transcripts
