---
name: stash-context
description: >-
  Park an exploratory branch or tangent from the current conversation into
  `stash` for future reference, and recall previously stashed context later.
  Use when the user says "stash this part of the conversation", "park this
  exploration", "save this tangent for later", or asks to recall a previous
  exploration ("check what we stashed about…", "pull up stash <id>").
  Requires `stash` on PATH.
---

# Stash conversation context

Use `stash` to save point-in-time snapshots of exploratory discussions,
dead-end investigations, or design analyses so the user can rewind or compact
the active chat without losing the work.

## Store & scoping

- **Dedicated agent store:** Always pass `STASH_DIR="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"`
  so agent entries never pollute the user's personal `~/.stash`, while remaining
  shared across all agents (Claude, Gemini, Codex, etc.).
- **Project scope via pocket:** Use `--pocket <repo>` (current git repo
  basename) for project-specific items, or `--pocket global` outside a repo
  or for cross-project notes.

## How to stash a tangent

1. **Scope it:** Capture only the relevant branch/topic the user asked to
   park — not unrelated parts of the session.
2. **Distill it:** Write a dense, self-contained markdown note that a fresh
   session can act on without needing the original transcript:
   - **Question / Goal** — what we were investigating
   - **Key Findings** — concrete facts, tradeoffs, and exact file paths /
     line numbers / symbols
   - **Outcome** — decision reached, or why we chose not to pursue it
   - **If Revisited** — open questions or starting points for later
3. **Store it** with `stash push --print=stdout`:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
pocket=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
STASH_DIR="$store" stash push --print=stdout \
  --pocket "$pocket" \
  -a kind=context \
  -a name=<kebab-slug> \
  -a status=<parked|abandoned|reference> \
  -a agent=<agent-name> <<'EOF'
# <Short title>

## Question
...

## Key Findings
...

## Outcome
...

## If Revisited
...
EOF
```

Attribute conventions:
- `pocket=<repo|global>` — project scope (set via `--pocket`)
- `kind=context` — marks the entry as parked conversation context
- `name=<kebab-slug>` — short descriptive label (e.g. `in-place-mutations`)
- `status=parked|abandoned|reference` — why it was saved
- `agent=<name>` — optional provenance (e.g. `claude`, `gemini`, `codex`)

4. **Reply with a compact breadcrumb:** Print the **short ID** (last 8 chars
   of the printed ULID), the `name`, a one-line summary, and let the user
   know they can safely **rewind** past the tangent or run **`/compact`**
   keeping only the pointer `STASH_DIR=~/.local/share/stash-agents stash cat <short-id>`.

Example reply:
> Stashed as `wve1pgsd` (`in-place-mutations`, status: `abandoned`) — impact
> analysis of mutating `data/<ulid>` in place on ordering, cache freshness,
> and crash consistency.
>
> You can rewind past this tangent or `/compact` keeping only the stash ID `wve1pgsd`.

## How to recall

List stashed context for the current project:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
pocket=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
STASH_DIR="$store" stash ls --pocket "$pocket" -a kind=context --format '%i  %dh  %a{status}  %a{name}  %p\n'
```

List across all projects:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
STASH_DIR="$store" stash ls -a kind=context --format '%i  %dh  %a{pocket}  %a{name}  %p\n'
```

Search by keyword:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
STASH_DIR="$store" stash grep -i "<term>" -a kind=context
```

Read a full snapshot:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
STASH_DIR="$store" stash cat <id>
```

## Pre-compact transcripts

If `stash-transcript` is wired to a pre-compaction hook (or run manually on
a session log), full transcripts are saved in the same agent store with
`pocket=<repo|global>`, `kind=transcript`, and optional `session=<id>` /
`agent=<name>`.

When a compacted session is missing an exact error message, command output,
or earlier constraint, search those transcripts:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
pocket=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
STASH_DIR="$store" stash ls --pocket "$pocket" -a kind=transcript -n 5 --format '%i  %dh  %a{agent}  %a{session}  %sh\n'
STASH_DIR="$store" stash grep -i "<term>" --pocket "$pocket" -a kind=transcript
STASH_DIR="$store" stash cat <id>
```

Prune old auto-saved transcripts when no longer needed:

```bash
store="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
STASH_DIR="$store" stash rm -a kind=transcript --before @20
```

## Rules

- Always target `STASH_AGENTS_DIR` (default `~/.local/share/stash-agents`);
  never write agent context or transcripts into the user's `~/.stash`.
- Prefer write-once snapshots. Only use `stash push --replace <id>` if the
  user explicitly asks to update an existing parked note.
- Keep snapshots concrete: include exact file paths, function names, and
  benchmark numbers rather than vague prose.
- Never store secrets, tokens, or credentials.
- Do not dump raw turn-by-turn chat logs unless the user asks for verbatim
  output.
