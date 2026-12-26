---
name: stash-context
description: >-
  Park conversation tangents into `stash` and recall prior notes or pre-compact
  transcripts. Use when asked to "stash/park this exploration", "find the notes
  about…", "revisit earlier ideas on…", or "pull up stash <id>". Requires `stash`.
---

# Stash conversation context

Always target the shared agent store (never `~/.stash`):

```bash
export STASH_DIR="${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}"
pocket=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || echo global)
```

## Save a tangent

Distill only the requested branch into a concrete, self-contained note (file paths, lines, symbols, rationale — no secrets, no raw chat dump):

```bash
stash push --print=stdout --pocket "$pocket" \
  -a kind=context -a name=<kebab-slug> \
  -a status=<parked|abandoned|reference> -a agent=<harness> <<'EOF'
# <Title>
## Question
## Key Findings
## Outcome
## If Revisited
EOF
```

Reply concisely with the short ID (last 8 chars of the ULID), `name`, a 1-line summary, and note that the user can rewind past the tangent or `/compact` keeping only the stash ID.

## Recall notes or transcripts

Follow this order (cite the short IDs you pull from):

1. **Index first (cheapest):**
   ```bash
   stash ls --pocket "$pocket" -a kind=context --format '%i  %dh  %a{status}  %a{name}  %p\n'
   ```
   Drop `--pocket "$pocket"` (and use `%a{pocket}`) to check `global` and other repos.

2. **Keyword search** (`stash grep` is literal-only — use short single words with repeatable `-e`, never full sentences):
   ```bash
   stash grep -i -e <term1> -e <term2> -C 3 -m 5 --pocket "$pocket" -a kind=context
   ```
   Drop `--pocket "$pocket"` if nothing matches in the current project.

3. **Transcript fallback** (if no `context` note matches, or for exact errors/outputs lost to compaction):
   ```bash
   stash grep -i -e <term1> -e <term2> -C 5 -m 5 --pocket "$pocket" -a kind=transcript
   ```

4. **Read:**
   - Notes (one or many in one call): `stash cat --headers <id1> <id2>`
   - Large transcripts (slice around `grep` line numbers; don't dump whole):
     `stash cat <id> --lines START:END --line-numbers`

## Prune & rules

- Prune old transcripts: `stash rm -a kind=transcript --before @20`
- Keep snapshots write-once; only use `stash push --replace <id>` if asked to update an existing note.
- Never store secrets, tokens, or credentials.
