# Reference

## Commands

```text
stash [options]
stash push [file]
stash tee
stash cat [ref...]
stash ls
stash grep [pattern]
stash attr <ref> [key|key=value...]
stash attrs [key]
stash path [ref]
stash rm [ref...]
```

Without a subcommand, `stash` uses smart mode:
- in the middle of a pipeline, it behaves like `stash tee`
- otherwise, it behaves like `stash push`

## Push and Tee

`stash push` stores stdin or a file and prints the new entry ID only when asked:

```bash
stash push file.txt
stash push -a source=api -a stage=raw file.txt
stash push --pocket work file.txt
stash push --print=stdout file.txt
```

`stash tee` stores stdin and forwards it unchanged to stdout:

```bash
some-command | stash tee | next-command
some-command | stash tee --print=stderr | next-command
some-command | stash tee --save-on-error=false | next-command
```

Options shared by `stash`, `stash push`, and `stash tee`:
- `-a, --attr <key=value>` sets an attribute (repeatable)
- `--pocket <VALUE>` is shorthand for `-a pocket=VALUE` (repeatable)
- `--print <TARGET>` controls where the generated entry ID is printed: `stdout` (`1`), `stderr` (`2`), or `null` (`0`, default)
- `--save-on-error[=BOOL]` defaults to `true`; saves captured bytes with `partial=true` if input is interrupted (e.g. `Ctrl-C`)
- `--replace <REF>` stores the input as a new entry, copies `<REF>`'s user attributes onto it, then removes `<REF>`

Notes on `--replace`:
- explicit `-a`/`--pocket` flags and the automatic `filename` attribute override inherited attributes
- the new entry gets a fresh `id`, `ts`, `size`, and `preview`; `partial` is never inherited
- `<REF>` is removed only after the new entry is completely written; if input is interrupted, `<REF>` is kept alongside the partial entry

Notes on broken pipes in `stash tee`:
- downstream broken pipes exit `0`
- any captured input is kept as a saved entry

## Cat

Print raw entry data to stdout:

```bash
stash cat
stash cat @1 @2
stash cat wpc43xd3
stash cat --lines 10:25 @1
stash cat -N --headers @1 @2
stash cat -a kind=note --reverse
stash cat --json @1
```

Options:
- `[REF]...` prints one or more entries by ID, stack ref (`@1`), or stack number (`1`); with no ref or filter, prints `@1`
- `-a, --attr <FILTER>` filters entries by `name` or `name=value` (repeatable, AND semantics)
- `--pocket <VALUE>` is shorthand for `-a pocket=VALUE` (repeatable)
- `-H, --headers` prints a delimiter header before each entry
- `-N, --line-numbers` prefixes each line with its 1-based line number
- `--lines <START:END>` prints only lines in the 1-based inclusive range `START:END`
- `-r, --reverse` prints matching entries oldest first
- `--json` outputs entries as JSON with metadata and data

## Attr

Show or update attributes on a single entry:

```bash
stash attr wpc43xd3
stash attr @1 source
stash attr @1 source stage
stash attr @1 source=usgs stage=raw
stash attr @1 --unset stage
stash attr @1 --preview
stash attr @1 --json
stash attr @1 --separator='='
```

Notes:
- with no key arguments, prints reserved fields (`id`, `ts`, `size`) plus all user-defined attributes
- reserved fields are read-only; user attributes are set with `key=value` and removed with `--unset <KEY>` (repeatable)
- `-p, --preview` includes the `preview` pseudo-attribute
- `--separator <SEP>` changes the key/value delimiter in text output (default: tab)
- `--json` outputs a flat JSON object

## Attrs

List user-defined attribute keys or values across the stash:

```bash
stash attrs
stash attrs --count
stash attrs pocket
stash attrs pocket --count
```

Notes:
- `stash attrs` prints one attribute key per line
- `stash attrs <key>` prints distinct values for that key
- `--count` appends `<TAB><count>` to each line

## Grep

Search entry data for literal substrings:

```bash
stash grep needle
stash grep -i needle
stash grep -e foo -e bar
stash grep needle -a kind=note
stash grep needle -C 2 -m 5
stash grep needle -l
stash grep needle --json
```

Options:
- `[PATTERN]` literal substring to search for (optional when `-e` is used)
- `-e, --pattern <PATTERN>` literal substring to match (repeatable, OR semantics)
- `-i, --ignore-case` ASCII case-insensitive matching
- `-a, --attr <FILTER>` filters entries by `name` or `name=value` before reading data (repeatable, AND semantics)
- `--pocket <VALUE>` is shorthand for `-a pocket=VALUE` (repeatable)
- `-A, --after-context <N>`, `-B, --before-context <N>`, `-C, --context <N>` print surrounding context lines
- `-m, --max-count <N>` stops after `N` matching lines per entry
- `-n, --number <N>` stops after `N` matching entries (newest first)
- `-l, --ids` prints only IDs of entries with at least one match
- `--id <short|full>` controls the ID column (default `short`)
- `--json` outputs a JSON array of `{id, short_id, line_no, line}` objects (or `{id, short_id}` with `-l`)

Notes:
- matching is literal substring search, not regex; for regex search, use `scripts/stash-rg`
- default output is `<id>:<line_no>:<line>`, newest entries first
- binary entries (NUL byte in the first block) are skipped
- exit status is `0` when at least one match is found, `1` when none

## ls

List entries, newest first:

```bash
stash ls
stash ls -l
stash ls --date --size --name
stash ls --headers --date --size --attrs=list
stash ls -a ++source -a +stage
stash ls --before @5 -n 10
stash ls --format '%i\t%dh\t%sh\t%a{filename}\n'
stash ls --json
```

Options:
- `-l, --long` shorthand for `--date --size --attrs=flag --preview`
- `--id <short|full|pos>` ID column format (default `short`)
- `--date` ls-style date column
- `--size` human-readable size column
- `--bytes` raw byte-count column (can be combined with `--size`)
- `--name` `filename` attribute column
- `-p, --preview` compact content preview
- `--attrs <none|list|count|flag>` inline attribute display (`flag` shows `*` if any user attrs exist)
- `-a, --attr <ATTR>` filter or display attributes (repeatable):
  - `name` — filter to entries where `name` is set
  - `name=value` — filter to entries where `name` equals `value`
  - `+name` — display `name` as a column
  - `++name` — shorthand for `-a name -a +name`
  - `++name=value` — shorthand for `-a name=value -a +name`
- `--pocket <VALUE>` shorthand for `-a pocket=VALUE` (repeatable)
- `--before <REF>` / `--after <REF>` show entries older or newer than `<REF>`
- `-n, --number <N>` limit number of entries shown
- `-r, --reverse` show oldest first
- `--headers` print a column header row
- `-w, --width <N>` limit line width; `0` uses terminal width (default `0`)
- `--color <BOOL>` enable or disable colored output (default `true`)
- `--format <FMT>` print each entry using a format string (include `\n` for line breaks)
- `--json` output a JSON array with `id`, `short_id`, `stack_ref`, `ts`, `date`, `size`, `size_human`, flattened attributes, and `preview`

Format tokens:
- `%i` short ID
- `%I` full ID
- `%n` stack position
- `%dt` raw timestamp
- `%dh` ls-style date
- `%di` ISO date
- `%sh` human-readable size
- `%sb` raw byte count
- `%p` preview
- `%a{key}` attribute value
- `%Af` attribute flag
- `%Al` attribute list
- `%Ac` attribute count
- `%%` literal `%`
- `\n`, `\r`, `\t`, `\\` escapes

## Path

Print data, attribute, or store directory paths:

```bash
stash path @1
stash path -a @1
stash path -d @1
stash path
```

Notes:
- with a ref: prints the data file path (default), attribute file path (`-a`), or containing directory (`-d`)
- without a ref: prints `$STASH_DIR/data` (default), `$STASH_DIR/attr` (`-a`), or `$STASH_DIR` (`-d`)

## Remove

Remove entries by ref, range, or attribute filter:

```bash
stash rm @1
stash rm yjvyz3sf @3
stash rm --before @10
stash rm --after @5 -f
stash rm -a source=usgs -a stage=raw
```

Options:
- `[REF]...` removes the specified entries
- `--before <REF>` removes entries older than `<REF>` (keeps `<REF>`)
- `--after <REF>` removes entries newer than `<REF>` (keeps `<REF>`)
- `-a, --attr <FILTER>` removes entries matching `name` or `name=value` (repeatable, AND semantics)
- `-f, --force` skips confirmation prompts

Notes:
- `--before`, `--after`, and `-a` prompt for confirmation unless `-f` is set
- outside an interactive terminal, `stash rm` refuses to prompt and exits with an error unless `-f` is given

## Environment and Storage

Environment variables:
- `STASH_DIR` — store root directory (default: `~/.stash`)
- `STASH_POCKET` — default pocket filter applied to commands (equivalent to `--pocket $STASH_POCKET`)

Store layout:

```text
~/.stash/
  data/<ulid>   # raw entry bytes, stored verbatim
  attr/<ulid>   # flat key=value metadata lines
  cache/        # internal listing cache
  tmp/          # temporary write files
```
