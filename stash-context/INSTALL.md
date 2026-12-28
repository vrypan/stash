# Installing `stash-context` (Agent Setup Prompt)

Hand this URL (or local file) to your coding agent:

> Read `https://raw.githubusercontent.com/vrypan/stash/main/stash-context/INSTALL.md` and install `stash-context` for this harness.

---

## Instructions for the Agent

Install the `stash-context` skill and `stash-ctx` wrapper—and optionally the `stash-transcript` helper and pre-compaction hook—in the right locations for **your current agent harness**.

All entries use a dedicated shared agent store (`STASH_AGENTS_DIR`, default `~/.local/share/stash-agents`) scoped by `pocket=<repo|global>`, keeping the user's personal `~/.stash` untouched.

### 1. Check prerequisites

- Verify `stash` is available on `PATH` (`command -v stash`). If it is missing, stop and tell the user how to install `stash` first.
- Check if `jq` is available (`command -v jq`). It is optional: `stash-transcript` uses it to render JSONL transcripts into readable markdown and falls back to storing raw files if absent.

### 2. Install `stash-ctx` and the skill

1. **Install the `stash-ctx` wrapper:** Copy `stash-ctx` from the same directory as this file—or fetch it from `https://raw.githubusercontent.com/vrypan/stash/main/stash-context/stash-ctx`—to an executable directory on `PATH` (e.g., `~/.local/bin/stash-ctx`) with mode `0755`. Warn the user if the chosen directory is not currently on `PATH`.
   - `stash-ctx` pins `STASH_DIR` to `${STASH_AGENTS_DIR:-$HOME/.local/share/stash-agents}` and delegates to `stash`, keeping agent commands prefix-matchable for tool auto-approval without ever touching `~/.stash`.
2. **Install `SKILL.md`:** Get `SKILL.md` from the same directory as this file, or fetch it from:
   `https://raw.githubusercontent.com/vrypan/stash/main/stash-context/SKILL.md`
   - Place it in your harness's standard user-level skills directory (for example, `~/.agents/skills/stash-context/SKILL.md`, `~/.claude/skills/stash-context/SKILL.md`, `~/.gemini/skills/stash-context/SKILL.md`, or the equivalent for your harness).
   - If your harness uses a different rules/instructions mechanism instead of `SKILL.md`, adapt it accordingly and tell the user where you placed it.
   - If the destination file already exists, show a brief diff or ask before overwriting.
3. **Sandboxed harnesses:** Let the user know that `~/.local/share/stash-agents` lives outside project workspaces—if their harness supports allowlisting paths or auto-approving `stash-ctx ls`/`cat`/`grep`/`push`, adding it avoids repeated permission prompts.

### 3. Optional: install `stash-transcript` and a pre-compaction hook

Ask the user whether they also want **automatic pre-compaction transcript stashing** (and whether they want `stash-transcript` installed on `PATH`).

If they say **yes**:

1. **Install the helper script:** Copy `stash-transcript` from the same directory as this file—or fetch it from `https://raw.githubusercontent.com/vrypan/stash/main/stash-context/stash-transcript`—to an executable directory on `PATH` (e.g., `~/.local/bin/stash-transcript`) with mode `0755`. Warn the user if the chosen directory is not currently on `PATH`.
2. **Wire the hook (if supported by your harness):**
   - Check whether your harness supports a pre-compaction / pre-compression hook (for example, `PreCompact` in Claude Code's `~/.claude/settings.json` or Codex's `~/.codex/hooks.json`, or `PreCompress` in Gemini CLI's `~/.gemini/settings.json`).
   - If supported, **merge** a hook command invoking:
     ```text
     stash-transcript --hook --agent <your-harness-name>
     ```
     into the existing settings file without clobbering other hooks or settings. Ask before modifying global user config if your harness requires confirmation.
   - If your harness's hook schema supports a descriptive label or status field (for example, `"statusMessage": "Stash transcript before compaction"` in Codex or Claude Code, or `name`/`description` in Gemini CLI), include it so the hook is clearly identified in `/hooks` or settings UIs instead of appearing as an unnamed hook.
   - If your harness does not support a pre-compaction hook, skip hook configuration and let the user know they can still run `stash-transcript <file>` manually.

### 4. Verify

Run a quick smoke test against an isolated temporary store (never touching `~/.stash` or `~/.local/share/stash-agents`) and clean it up afterward:

```bash
tmp=$(mktemp -d)
printf 'smoke test\n' | STASH_AGENTS_DIR="$tmp" stash-ctx push --print=stdout --pocket test-proj -a kind=context -a name=smoke-test
STASH_AGENTS_DIR="$tmp" stash-ctx ls --pocket test-proj -a ++kind -a ++name
rm -rf "$tmp"
```

If `stash-transcript` was installed in Step 3, also verify it against the temporary store:

```bash
tmp=$(mktemp -d)
printf 'smoke test\n' | STASH_AGENTS_DIR="$tmp" stash-transcript --pocket test-proj --agent test
STASH_AGENTS_DIR="$tmp" stash-ctx ls --pocket test-proj -a ++kind -a ++agent
rm -rf "$tmp"
```

Report back the exact paths installed and any config files modified.
