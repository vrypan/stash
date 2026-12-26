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

Entries are write-once snapshots tagged with `kind=context` and scoped by
`repo` (current git repo name, or `global` outside a repo).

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
repo=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
stash push --print=stdout \
  -a kind=context \
  -a repo="$repo" \
  -a topic=<kebab-slug> \
  -a status=<parked|abandoned|reference> <<'EOF'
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
- `kind=context` — marks the entry as parked conversation context
- `repo=<name>` — git repo basename, or `global`
- `topic=<kebab-slug>` — short descriptive label (e.g. `in-place-mutations`)
- `status=parked|abandoned|reference` — why it was saved

4. **Reply with a compact breadcrumb:** Print the **short ID** (last 8 chars
   of the printed ULID), the `topic`, a one-line summary, and let the user
   know they can safely **rewind** past the tangent or run **`/compact`**
   keeping only the pointer `stash cat <short-id>`.

Example reply:
> Stashed as `wve1pgsd` (`in-place-mutations`, status: `abandoned`) — impact
> analysis of mutating `data/<ulid>` in place on ordering, cache freshness,
> and crash consistency.
>
> You can rewind past this tangent or `/compact` keeping only `stash cat wve1pgsd`.

## How to recall

List stashed context for the current repo:

```bash
repo=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
stash ls -a kind=context -a repo="$repo" --format '%i  %dh  %a{status}  %a{topic}  %p\n'
```

List across all repos:

```bash
stash ls -a kind=context --format '%i  %dh  %a{repo}  %a{topic}  %p\n'
```

Search by keyword:

```bash
stash grep -i "<term>" -a kind=context
```

Read a full snapshot:

```bash
stash cat <id>
```

## Pre-compact transcripts

If `stash-transcript` is wired to a pre-compaction hook (or run manually on
a session log), full transcripts are saved with `kind=transcript`,
`repo=<name>`, and optional `session=<id>` / `agent=<name>`.

When a compacted session is missing an exact error message, command output,
or earlier constraint, search those transcripts:

```bash
repo=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
stash ls -a kind=transcript -a repo="$repo" -n 5 --format '%i  %dh  %a{agent}  %a{session}  %sh\n'
stash grep -i "<term>" -a kind=transcript -a repo="$repo"
stash cat <id>
```

Prune old auto-saved transcripts when no longer needed:

```bash
stash rm -a kind=transcript --before @20
```

## Rules

- Prefer write-once snapshots. Only use `stash push --replace <id>` if the
  user explicitly asks to update an existing parked note.
- Keep snapshots concrete: include exact file paths, function names, and
  benchmark numbers rather than vague prose.
- Never store secrets, tokens, or credentials.
- Do not dump raw turn-by-turn chat logs unless the user asks for verbatim
  output.
