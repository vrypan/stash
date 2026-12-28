---
name: stash-context
description: >-
  Park conversation tangents into `stash` and recall prior notes or pre-compact
  transcripts. Use when asked to "stash/park this exploration", "find the notes
  about…", "revisit earlier ideas on…", or "pull up stash <id>". Requires
  `stash-ctx` (and `stash`).
---

# Stash conversation context

Always use `stash-ctx` (never bare `stash` against `~/.stash`). It targets the shared agent store (`STASH_AGENTS_DIR`, default `~/.local/share/stash-agents`) with full `stash` CLI parity.

- **Pocket (`<pocket>`):** Use the current git repo's directory basename (from your workspace path), or `global` outside a git repo. Avoid running `git rev-parse` or shell variable expansions when you already know the repo name.
- **Sandboxed harnesses:** Because `~/.local/share/stash-agents` lives outside the project workspace, if a `stash-ctx` call fails with `PermissionDenied`, retry unsandboxed and keep subsequent `stash-ctx` calls in the session unsandboxed.

## Save a tangent

Distill only the requested branch into a concrete, self-contained markdown note (file paths, lines, symbols, rationale — no secrets, no raw chat dump) with sections `# <Title>`, `## Question`, `## Key Findings`, `## Outcome`, `## If Revisited`.

Write the note to a scratch/temp file first, then push the file (avoids heredocs and keeps commands clean for auto-approval):

```bash
stash-ctx push --print=stdout --pocket <pocket> \
  -a kind=context -a name=<kebab-slug> \
  -a status=<parked|abandoned|reference> -a agent=<harness> /path/to/note.md
```

Reply concisely with the short ID (last 8 chars of the ULID), `name`, a 1-line summary, and note that the user can rewind past the tangent or `/compact` keeping only the stash ID.

## Recall notes or transcripts

Follow this order (cite the short IDs you pull from):

1. **Index first (cheapest):**
   ```bash
   stash-ctx ls --pocket <pocket> -a kind=context --format '%i  %dh  %a{status}  %a{name}  %p\n'
   ```
   Drop `--pocket <pocket>` (and use `%a{pocket}`) to check `global` and other repos.

2. **Keyword search** (`grep` is literal-only — use short single words with repeatable `-e`, never full sentences):
   ```bash
   stash-ctx grep -i -e <term1> -e <term2> -C 3 -m 5 --pocket <pocket> -a kind=context
   ```
   Drop `--pocket <pocket>` if nothing matches in the current project.

3. **Transcript fallback** (if no `context` note matches, or for exact errors/outputs lost to compaction):
   ```bash
   stash-ctx grep -i -e <term1> -e <term2> -C 5 -m 5 --pocket <pocket> -a kind=transcript
   ```

4. **Read:**
   - Notes (one or many in one call): `stash-ctx cat --headers <id1> <id2>`
   - Large transcripts (slice around `grep` line numbers; don't dump whole):
     `stash-ctx cat <id> --lines START:END --line-numbers`

## Prune & rules

- Prune old transcripts: `stash-ctx rm -a kind=transcript --before @20`
- Keep snapshots write-once; only use `stash-ctx push --replace <id>` if asked to update an existing note.
- Never store secrets, tokens, or credentials.
