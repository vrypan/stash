# Installing `stash-context` (Agent Setup Prompt)

Hand this URL (or local file) to your coding agent:

> Read `https://raw.githubusercontent.com/vrypan/stash/main/stash-context/INSTALL.md` and install `stash-context` for this harness.

---

## Instructions for the Agent

Install the `stash-context` skill—and optionally the `stash-transcript` helper and pre-compaction hook—in the right locations for **your current agent harness**.

All entries use a dedicated shared agent store (`STASH_AGENTS_DIR`, default `~/.local/share/stash-agents`) scoped by `pocket=<repo|global>`, keeping the user's personal `~/.stash` untouched.

### 1. Check prerequisites

- Verify `stash` is available on `PATH` (`command -v stash`). If it is missing, stop and tell the user how to install `stash` first.
- Check if `jq` is available (`command -v jq`). It is optional: `stash-transcript` uses it to render JSONL transcripts into readable markdown and falls back to storing raw files if absent.

### 2. Install the skill

Get `SKILL.md` from the same directory as this file, or fetch it from:
`https://raw.githubusercontent.com/vrypan/stash/main/stash-context/SKILL.md`

Install it as the `stash-context` skill using your harness's native skills convention:

- Use your harness's standard user-level skills directory (for example, `~/.agents/skills/stash-context/SKILL.md`, `~/.claude/skills/stash-context/SKILL.md`, `~/.gemini/skills/stash-context/SKILL.md`, or the equivalent for your harness).
- If your harness uses a different rules/instructions mechanism instead of `SKILL.md`, adapt it accordingly and tell the user where you placed it.
- If the destination file already exists, show a brief diff or ask before overwriting.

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
printf 'smoke test\n' | STASH_AGENTS_DIR="$tmp" stash-transcript --pocket test-proj --agent test
STASH_DIR="$tmp" stash ls --pocket test-proj -a ++kind -a ++agent
rm -rf "$tmp"
```

*(Skip the `stash-transcript` test if the user opted out of Step 3.)*

Report back the exact paths installed and any config files modified.
