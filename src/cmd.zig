const std = @import("std");
const build_options = @import("build_options");
const cli = @import("cli");
const stash = @import("stash");
const display = stash.display;
const runtime = stash.runtime;
const store = stash.store;
const types = stash.types;
const stash_format = stash.format;

const Allocator = std.mem.Allocator;
const Attr = types.Attr;
const Meta = types.Meta;
const PrintTarget = types.PrintTarget;
const IdMode = types.IdMode;
const DateMode = types.DateMode;
const AttrsMode = types.AttrsMode;
const AttrFilter = types.AttrFilter;
const MetaSelection = types.MetaSelection;
const version = build_options.version;

const PushMode = enum { push, tee, auto };

const CommandName = enum { root, push, tee, cat, grep, ls, attr, attrs, path, rm };

const root_flags = [_]cli.FlagSpec{
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "key=value", .description = "Set attribute key=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
    .{ .name = "print", .value = .string, .value_name = "TARGET", .description = "Where to print the generated entry ID: stdout, stderr, null, 1, 2, or 0", .default_value = "null" },
    .{ .name = "replace", .value = .string, .value_name = "REF", .description = "Store input as a new entry, inherit REF's attributes, then remove REF" },
    .{ .name = "save-on-error", .value = .bool_optional, .value_name = "BOOL", .description = "Save captured input if the input stream is interrupted", .default_value = "true" },
    .{ .name = "version", .short = 'V', .description = "Print version" },
};

const push_flags = [_]cli.FlagSpec{
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "key=value", .description = "Set attribute key=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
    .{ .name = "print", .value = .string, .value_name = "TARGET", .description = "Where to print the generated entry ID: stdout, stderr, null, 1, 2, or 0", .default_value = "null" },
    .{ .name = "replace", .value = .string, .value_name = "REF", .description = "Store input as a new entry, inherit REF's attributes, then remove REF" },
    .{ .name = "save-on-error", .value = .bool_optional, .value_name = "BOOL", .description = "Save captured input if the input stream is interrupted", .default_value = "true" },
};

const tee_flags = [_]cli.FlagSpec{
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "key=value", .description = "Set attribute key=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
    .{ .name = "print", .value = .string, .value_name = "TARGET", .description = "Where to print the generated entry ID: stdout, stderr, null, 1, 2, or 0", .default_value = "null" },
    .{ .name = "replace", .value = .string, .value_name = "REF", .description = "Store input as a new entry, inherit REF's attributes, then remove REF" },
    .{ .name = "save-on-error", .value = .bool_optional, .value_name = "BOOL", .description = "Save captured input if the input stream is interrupted", .default_value = "true" },
};

const ref_filter_flags = [_]cli.FlagSpec{
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "FILTER", .description = "Attribute filter: name or name=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
};

const cat_flags = [_]cli.FlagSpec{
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "FILTER", .description = "Attribute filter: name or name=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "headers", .short = 'H', .description = "Print a delimiter header before each entry" },
    .{ .name = "json", .description = "Output entries as JSON with metadata and data" },
    .{ .name = "line-numbers", .short = 'N', .description = "Prefix each printed line with its 1-based line number" },
    .{ .name = "lines", .value = .string, .value_name = "START:END", .description = "Print only lines in 1-based inclusive range START:END" },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
    .{ .name = "reverse", .short = 'r', .description = "Print matching refs oldest first" },
};

const ls_flags = [_]cli.FlagSpec{
    .{ .name = "after", .value = .string, .value_name = "REF", .description = "Show entries newer than the referenced entry" },
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "ATTR", .description = "Filter or display attributes", .repeatable = true, .attached_short_value = true },
    .{ .name = "attrs", .value = .string, .value_name = "MODE", .description = "Attribute display: none, list, count, or flag" },
    .{ .name = "before", .value = .string, .value_name = "REF", .description = "Show entries older than the referenced entry" },
    .{ .name = "bytes", .description = "Include raw byte-count column" },
    .{ .name = "color", .value = .bool_required, .value_name = "BOOL", .description = "Color output", .default_value = "true" },
    .{ .name = "date", .description = "Include date column using ls-style dates" },
    .{ .name = "format", .value = .string, .value_name = "FMT", .description = "Print entries using a format string" },
    .{ .name = "headers", .description = "Print a header row for tabular output" },
    .{ .name = "id", .value = .string, .value_name = "MODE", .description = "ID display: short, full, or pos" },
    .{ .name = "json", .description = "Output listing as rich JSON" },
    .{ .name = "long", .short = 'l', .description = "Alias for --date --size --attrs=flag --preview" },
    .{ .name = "name", .description = "Include filename attribute if available" },
    .{ .name = "number", .short = 'n', .value = .int, .value_name = "N", .description = "Limit number of entries shown", .attached_short_value = true },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
    .{ .name = "preview", .short = 'p', .description = "Append compact preview text" },
    .{ .name = "reverse", .short = 'r', .description = "Show oldest first" },
    .{ .name = "size", .description = "Include human-readable size column" },
    .{ .name = "width", .short = 'w', .value = .int, .value_name = "N", .description = "Maximum output line width; 0 uses terminal width", .default_value = "0", .attached_short_value = true },
};

const attr_flags = [_]cli.FlagSpec{
    .{ .name = "json", .description = "Print attributes as JSON" },
    .{ .name = "preview", .short = 'p', .description = "Include the preview pseudo-attribute" },
    .{ .name = "separator", .value = .string, .value_name = "SEP", .description = "Separator for text output", .default_value = "\\t" },
    .{ .name = "unset", .value = .string, .value_name = "KEY", .description = "Remove a writable attribute", .repeatable = true },
};

const attrs_flags = [_]cli.FlagSpec{
    .{ .name = "count", .description = "Print counts" },
};

const path_flags = [_]cli.FlagSpec{
    .{ .name = "attr", .short = 'a', .description = "Print attr path instead of data path" },
    .{ .name = "dir", .short = 'd', .description = "Print stash root directory" },
};

const rm_flags = [_]cli.FlagSpec{
    .{ .name = "after", .value = .string, .value_name = "REF", .description = "Remove entries newer than the referenced entry" },
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "FILTER", .description = "Attribute filter: name or name=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "before", .value = .string, .value_name = "REF", .description = "Remove entries older than the referenced entry" },
    .{ .name = "force", .short = 'f', .description = "Skip confirmation prompts" },
};

const grep_flags = [_]cli.FlagSpec{
    .{ .name = "after-context", .short = 'A', .value = .int, .value_name = "N", .description = "Print N lines of trailing context after each match", .attached_short_value = true },
    .{ .name = "attr", .short = 'a', .value = .string, .value_name = "FILTER", .description = "Attribute filter: name or name=value", .repeatable = true, .attached_short_value = true },
    .{ .name = "before-context", .short = 'B', .value = .int, .value_name = "N", .description = "Print N lines of leading context before each match", .attached_short_value = true },
    .{ .name = "context", .short = 'C', .value = .int, .value_name = "N", .description = "Print N lines of leading and trailing context around each match", .attached_short_value = true },
    .{ .name = "id", .value = .string, .value_name = "MODE", .description = "ID display: short or full" },
    .{ .name = "ids", .short = 'l', .description = "Print only IDs of entries with matches" },
    .{ .name = "ignore-case", .short = 'i', .description = "Case-insensitive matching (ASCII)" },
    .{ .name = "json", .description = "Output matches as JSON" },
    .{ .name = "max-count", .short = 'm', .value = .int, .value_name = "N", .description = "Stop after N matching lines per entry", .attached_short_value = true },
    .{ .name = "number", .short = 'n', .value = .int, .value_name = "N", .description = "Stop after N matching entries", .attached_short_value = true },
    .{ .name = "pattern", .short = 'e', .value = .string, .value_name = "PATTERN", .description = "Substring to search for (repeatable, OR semantics)", .repeatable = true, .attached_short_value = true },
    .{ .name = "pocket", .value = .string, .value_name = "VALUE", .description = "Alias for --attr pocket=VALUE", .repeatable = true },
};

const grep_arguments = [_]cli.ArgumentSpec{
    .{ .name = "PATTERN", .description = "Substring to search for in entry data" },
};

pub const commands = [_]cli.CommandEntry{
    .{ .name = "attr", .description = "Show or update entry attributes" },
    .{ .name = "attrs", .description = "List attribute keys across the stash" },
    .{ .name = "cat", .description = "Print an entry's raw data to stdout" },
    .{ .name = "grep", .description = "Search entry data for a substring" },
    .{ .name = "ls", .description = "List entries" },
    .{ .name = "path", .description = "Print stash paths" },
    .{ .name = "push", .description = "Store stdin and return the entry key" },
    .{ .name = "rm", .description = "Remove entries" },
    .{ .name = "tee", .description = "Store stdin and forward it to stdout" },
};

const file_argument = [_]cli.ArgumentSpec{
    .{ .name = "FILE", .description = "Optional file to stash; reads stdin when omitted" },
};

const ref_arguments = [_]cli.ArgumentSpec{
    .{ .name = "REF", .description = "Entry ID, stack ref, or stack number", .repeatable = true },
};

const attr_arguments = [_]cli.ArgumentSpec{
    .{ .name = "REF", .description = "Entry ID, stack ref, or stack number", .required = true },
    .{ .name = "ARG", .description = "Attribute names or key=value assignments", .repeatable = true },
};

const attrs_arguments = [_]cli.ArgumentSpec{
    .{ .name = "KEY", .description = "Attribute key to list distinct values for" },
};

const path_arguments = [_]cli.ArgumentSpec{
    .{ .name = "REF", .description = "Entry ID, stack ref, or stack number" },
};

pub const root_spec = cli.CommandSpec{ .name = "stash", .description = "A local store for piped output and files.", .usage = "stash [options] [FILE]", .flags = &root_flags, .arguments = &file_argument };
pub const push_spec = cli.CommandSpec{ .name = "push", .description = "Store stdin and return the entry key", .usage = "stash push [options] [FILE]", .flags = &push_flags, .arguments = &file_argument };
pub const tee_spec = cli.CommandSpec{ .name = "tee", .description = "Store stdin and forward it to stdout", .usage = "stash tee [options]", .flags = &tee_flags };
pub const cat_spec = cli.CommandSpec{ .name = "cat", .description = "Print an entry's raw data to stdout", .usage = "stash cat [options] [REF]...", .flags = &cat_flags, .arguments = &ref_arguments };
pub const ls_spec = cli.CommandSpec{ .name = "ls", .description = "List entries", .usage = "stash ls [options]", .flags = &ls_flags, .extra_help =
    \\Format tokens:
    \\  %i       short ID
    \\  %I       full ID
    \\  %n       stack position
    \\  %dt      raw timestamp
    \\  %dh      ls-style date
    \\  %di      ISO date
    \\  %sh      human-readable size
    \\  %sb      raw byte count
    \\  %p       preview
    \\  %a{key}  attribute value
    \\  %Af      attribute flag
    \\  %Al      attribute list
    \\  %Ac      attribute count
    \\  %%       literal %
    \\  \n \r \t \\ escapes
    \\
};
pub const attr_spec = cli.CommandSpec{ .name = "attr", .description = "Show or update entry attributes", .usage = "stash attr [options] REF [KEY|key=value]...", .flags = &attr_flags, .arguments = &attr_arguments };
pub const attrs_spec = cli.CommandSpec{ .name = "attrs", .description = "List attribute keys across the stash", .usage = "stash attrs [options] [KEY]", .flags = &attrs_flags, .arguments = &attrs_arguments };
pub const path_spec = cli.CommandSpec{ .name = "path", .description = "Print stash paths", .usage = "stash path [options] [REF]", .flags = &path_flags, .arguments = &path_arguments };
pub const rm_spec = cli.CommandSpec{ .name = "rm", .description = "Remove entries", .usage = "stash rm [options] [REF]...", .flags = &rm_flags, .arguments = &ref_arguments };
pub const grep_spec = cli.CommandSpec{ .name = "grep", .description = "Search entry data for a substring", .usage = "stash grep [options] [PATTERN]", .flags = &grep_flags, .arguments = &grep_arguments };

const LsCliOptions = struct {
    id: IdMode = .short,
    attr: [][]const u8 = &.{},
    pocket: [][]const u8 = &.{},
    attrs: AttrsMode = .none,
    number: usize = 0,
    before: ?[]const u8 = null,
    after: ?[]const u8 = null,
    reverse: bool = false,
    json: bool = false,
    headers: bool = false,
    date: bool = false,
    size: bool = false,
    bytes: bool = false,
    name: bool = false,
    preview: bool = false,
    format: ?[]const u8 = null,
    long: bool = false,
    width: usize = 0,
    color: bool = true,
};

pub fn errorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidArgument => "invalid argument",
        error.NotFound => "entry not found",
        error.StashEmpty => "stash is empty",
        error.IdTooShort => "id too short",
        error.AmbiguousId => "ambiguous id",
        error.InvalidAttr => "invalid attribute",
        error.InvalidRef => "invalid stack ref",
        error.ReadOnlyAttr => "only user-defined attributes are writable",
        error.InputInterrupted => "input interrupted",
        error.InputInterruptedSaved => "input interrupted; saved partial entry",
        error.ConfirmationRequired => "refusing to remove without confirmation outside a terminal; pass -f to skip the prompt",
        else => @errorName(err),
    };
}

pub fn run(init: *const std.process.Init, allocator: Allocator, args: []const [:0]const u8) !u8 {
    _ = init;
    if (args.len <= 1) {
        return cmdPush(allocator, &.{}, .auto);
    }
    const first = args[1];
    if (std.mem.eql(u8, first, "--help") or std.mem.eql(u8, first, "-h")) {
        try printHelp(allocator, .root);
        return 0;
    }
    if (std.mem.eql(u8, first, "--version") or std.mem.eql(u8, first, "-V")) {
        try runtime.stdoutWriter().print("stash {s}\n", .{version});
        return 0;
    }
    if (args.len > 2 and (std.mem.eql(u8, args[2], "--help") or std.mem.eql(u8, args[2], "-h"))) {
        if (commandName(first)) |name| {
            try printHelp(allocator, name);
            return 0;
        }
        return error.InvalidArgument;
    }
    if (std.mem.startsWith(u8, first, "-")) {
        return cmdPush(allocator, args[1..], .auto);
    }
    if (std.mem.eql(u8, first, "push")) return cmdPush(allocator, args[2..], .push);
    if (std.mem.eql(u8, first, "tee")) return cmdTee(allocator, args[2..]);
    if (std.mem.eql(u8, first, "cat")) return cmdCat(allocator, args[2..]);
    if (std.mem.eql(u8, first, "grep")) return cmdGrep(allocator, args[2..]);
    if (std.mem.eql(u8, first, "path")) return cmdPath(allocator, args[2..]);
    if (std.mem.eql(u8, first, "attr")) return cmdAttr(allocator, args[2..]);
    if (std.mem.eql(u8, first, "attrs")) return cmdAttrs(allocator, args[2..]);
    if (std.mem.eql(u8, first, "ls")) return cmdLs(allocator, args[2..]);
    if (std.mem.eql(u8, first, "rm")) return cmdRm(allocator, args[2..]);

    return cmdPush(allocator, args[1..], .auto);
}

fn commandName(value: []const u8) ?CommandName {
    if (std.mem.eql(u8, value, "push")) return .push;
    if (std.mem.eql(u8, value, "tee")) return .tee;
    if (std.mem.eql(u8, value, "cat")) return .cat;
    if (std.mem.eql(u8, value, "grep")) return .grep;
    if (std.mem.eql(u8, value, "ls")) return .ls;
    if (std.mem.eql(u8, value, "attr")) return .attr;
    if (std.mem.eql(u8, value, "attrs")) return .attrs;
    if (std.mem.eql(u8, value, "path")) return .path;
    if (std.mem.eql(u8, value, "rm")) return .rm;
    return null;
}

fn printHelp(allocator: Allocator, name: CommandName) !void {
    const out = runtime.stdoutWriter();
    switch (name) {
        .root => {
            try out.print(
                \\{s}
                \\v{s}
                \\
                \\More info: https://github.com/vrypan/stash
                \\
                \\Usage: {s}
                \\
            , .{ root_spec.description, version, root_spec.usage });
            try cli.printCommandList(out, &commands);
            try cli.printArguments(out, root_spec.arguments);
            try cli.printOptions(allocator, out, root_spec.flags, true);
        },
        .push => try cli.printCommandHelp(allocator, out, push_spec),
        .tee => try cli.printCommandHelp(allocator, out, tee_spec),
        .cat => try cli.printCommandHelp(allocator, out, cat_spec),
        .grep => try cli.printCommandHelp(allocator, out, grep_spec),
        .ls => try cli.printCommandHelp(allocator, out, ls_spec),
        .attr => try cli.printCommandHelp(allocator, out, attr_spec),
        .attrs => try cli.printCommandHelp(allocator, out, attrs_spec),
        .path => try cli.printCommandHelp(allocator, out, path_spec),
        .rm => try cli.printCommandHelp(allocator, out, rm_spec),
    }
}

fn cmdLs(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var opts = LsCliOptions{};
    var attr_list: std.ArrayList([]const u8) = .empty;
    var pocket_list: std.ArrayList([]const u8) = .empty;
    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, ls_spec);
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "after")) {
            opts.after = flag.value.?;
        } else if (std.mem.eql(u8, flag.name, "attr")) {
            try attr_list.append(allocator, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "attrs")) {
            opts.attrs = try parseAttrsMode(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "before")) {
            opts.before = flag.value.?;
        } else if (std.mem.eql(u8, flag.name, "bytes")) {
            opts.bytes = true;
        } else if (std.mem.eql(u8, flag.name, "color")) {
            opts.color = try parseBool(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "date")) {
            opts.date = true;
        } else if (std.mem.eql(u8, flag.name, "format")) {
            opts.format = flag.value.?;
        } else if (std.mem.eql(u8, flag.name, "headers")) {
            opts.headers = true;
        } else if (std.mem.eql(u8, flag.name, "id")) {
            opts.id = try parseIdMode(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "json")) {
            opts.json = true;
        } else if (std.mem.eql(u8, flag.name, "long")) {
            opts.long = true;
        } else if (std.mem.eql(u8, flag.name, "name")) {
            opts.name = true;
        } else if (std.mem.eql(u8, flag.name, "number")) {
            opts.number = try parseUsize(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "pocket")) {
            try pocket_list.append(allocator, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "preview")) {
            opts.preview = true;
        } else if (std.mem.eql(u8, flag.name, "reverse")) {
            opts.reverse = true;
        } else if (std.mem.eql(u8, flag.name, "size")) {
            opts.size = true;
        } else if (std.mem.eql(u8, flag.name, "width")) {
            opts.width = try parseUsize(flag.value.?);
        }
    }
    opts.attr = attr_list.items;
    opts.pocket = pocket_list.items;
    try cmdLsFromOptions(allocator, &opts);
    return 0;
}

fn parseIdMode(value: []const u8) !IdMode {
    if (std.mem.eql(u8, value, "short")) return .short;
    if (std.mem.eql(u8, value, "full")) return .full;
    if (std.mem.eql(u8, value, "pos")) return .pos;
    return error.InvalidArgument;
}

fn parseAttrsMode(value: []const u8) !AttrsMode {
    if (std.mem.eql(u8, value, "none")) return .none;
    if (std.mem.eql(u8, value, "list")) return .list;
    if (std.mem.eql(u8, value, "count")) return .count;
    if (std.mem.eql(u8, value, "flag")) return .flag;
    return error.InvalidArgument;
}

fn parseUsize(value: []const u8) !usize {
    return std.fmt.parseInt(usize, value, 10) catch return error.InvalidArgument;
}

fn parseBool(value: []const u8) !bool {
    if (std.ascii.eqlIgnoreCase(value, "true") or std.mem.eql(u8, value, "1") or std.ascii.eqlIgnoreCase(value, "yes")) return true;
    if (std.ascii.eqlIgnoreCase(value, "false") or std.mem.eql(u8, value, "0") or std.ascii.eqlIgnoreCase(value, "no")) return false;
    return error.InvalidArgument;
}

fn cmdPush(allocator: Allocator, raw_args: []const [:0]const u8, mode: PushMode) !u8 {
    var attrs: std.ArrayList(Attr) = .empty;
    var print_target: PrintTarget = .none;
    var file_arg: ?[]const u8 = null;
    var save_on_error = true;
    var replace_ref: ?[]const u8 = null;

    const spec = if (mode == .tee) tee_spec else push_spec;
    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, spec);
    if (mode != .tee and parsed.positionals.items.len == 1) file_arg = parsed.positionals.items[0];

    // Pass 1: everything except attr/pocket, so we know the replace ref
    // before seeding inherited attributes.
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "print")) {
            print_target = try parsePrintTarget(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "save-on-error")) {
            save_on_error = try parseBool(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "replace")) {
            replace_ref = flag.value.?;
        }
    }

    // Resolve the replaced entry up front (before consuming input) and seed
    // its user attributes at the lowest precedence.
    var original_id: ?[]const u8 = null;
    if (replace_ref) |r| {
        const id = try store.resolve(allocator, r);
        const original = try store.getMeta(allocator, id);
        try inheritAttrs(allocator, &attrs, &original);
        original_id = id;
    }

    // Pass 2: CLI attrs overwrite inherited ones (flag order preserved).
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "attr")) {
            try appendAttrFlag(allocator, &attrs, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "pocket")) {
            try setAttrList(allocator, &attrs, types.pocket_attr, flag.value.?);
        }
    }

    if (!hasAttr(attrs.items, types.pocket_attr)) {
        if (store.activePocket(allocator)) |pocket| try setAttrList(allocator, &attrs, types.pocket_attr, pocket);
    }
    if (file_arg) |path| {
        const basename = std.fs.path.basename(path);
        if (basename.len > 0) try setAttrList(allocator, &attrs, "filename", basename);
    }

    const tee_mode = mode == .tee or (mode == .auto and file_arg == null and rootShouldTee());
    const result = try store.pushInput(allocator, file_arg, attrs.items, tee_mode, save_on_error);
    // Remove the replaced entry only after a clean (non-interrupted) push, so
    // an interrupted save never costs the original data.
    if (original_id) |id| {
        if (!result.interrupted) try store.removeId(allocator, id);
    }
    try emitId(print_target, result.id);
    if (result.interrupted) return error.InputInterruptedSaved;
    return 0;
}

fn cmdTee(allocator: Allocator, args: []const [:0]const u8) !u8 {
    return cmdPush(allocator, args, .tee);
}

fn rootShouldTee() bool {
    return !runtime.stdinIsTty() and !runtime.stdoutIsTty();
}

fn appendAttrFlag(allocator: Allocator, attrs: *std.ArrayList(Attr), pair: []const u8) !void {
    const pos = std.mem.indexOfScalar(u8, pair, '=') orelse return error.InvalidAttr;
    try setAttrList(allocator, attrs, pair[0..pos], pair[pos + 1 ..]);
}

fn setAttrList(allocator: Allocator, attrs: *std.ArrayList(Attr), key: []const u8, value: []const u8) !void {
    for (attrs.items) |*item| {
        if (std.mem.eql(u8, item.key, key)) {
            item.value = try allocator.dupe(u8, value);
            return;
        }
    }
    try attrs.append(allocator, .{ .key = try allocator.dupe(u8, key), .value = try allocator.dupe(u8, value) });
    types.sortAttrs(attrs.items);
}

fn hasAttr(attrs: []const Attr, key: []const u8) bool {
    for (attrs) |item| if (std.mem.eql(u8, item.key, key)) return true;
    return false;
}

fn inheritAttrs(allocator: Allocator, attrs: *std.ArrayList(Attr), original: *const Meta) !void {
    for (original.attrs.items) |item| {
        if (std.mem.eql(u8, item.key, "partial")) continue;
        try setAttrList(allocator, attrs, item.key, item.value);
    }
}

fn parsePrintTarget(value: []const u8) !PrintTarget {
    if (std.mem.eql(u8, value, "stdout") or std.mem.eql(u8, value, "1")) return .stdout;
    if (std.mem.eql(u8, value, "stderr") or std.mem.eql(u8, value, "2")) return .stderr;
    if (std.mem.eql(u8, value, "null") or std.mem.eql(u8, value, "0")) return .none;
    return error.InvalidArgument;
}

fn emitId(target: PrintTarget, id: []const u8) !void {
    switch (target) {
        .stdout => try runtime.stdoutWriter().print("{s}\n", .{id}),
        .stderr => try runtime.stderrWriter().print("{s}\n", .{id}),
        .none => {},
    }
}

const LineRange = struct {
    start: usize = 1,
    end: ?usize = null,
};

fn parseLineRange(raw: []const u8) !LineRange {
    if (raw.len == 0) return error.InvalidArgument;
    if (std.mem.indexOfScalar(u8, raw, ':')) |colon| {
        const left = raw[0..colon];
        const right = raw[colon + 1 ..];
        if (left.len == 0 and right.len == 0) return error.InvalidArgument;
        const start: usize = if (left.len > 0) try parsePositiveUsize(left) else 1;
        const end: ?usize = if (right.len > 0) try parsePositiveUsize(right) else null;
        if (end) |e| if (start > e) return error.InvalidArgument;
        return .{ .start = start, .end = end };
    }
    const single = try parsePositiveUsize(raw);
    return .{ .start = single, .end = single };
}

fn parsePositiveUsize(raw: []const u8) !usize {
    const v = try parseUsize(raw);
    if (v == 0) return error.InvalidArgument;
    return v;
}

fn cmdCat(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var refs: std.ArrayList([]const u8) = .empty;
    var filters: std.ArrayList(AttrFilter) = .empty;
    var reverse = false;
    var headers = false;
    var json = false;
    var line_range: ?LineRange = null;
    var line_numbers = false;

    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, cat_spec);
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "attr")) {
            try appendFilter(allocator, &filters, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "headers")) {
            headers = true;
        } else if (std.mem.eql(u8, flag.name, "json")) {
            json = true;
        } else if (std.mem.eql(u8, flag.name, "pocket")) {
            try filters.append(allocator, .{ .key = types.pocket_attr, .value = flag.value.? });
        } else if (std.mem.eql(u8, flag.name, "reverse")) {
            reverse = true;
        } else if (std.mem.eql(u8, flag.name, "lines")) {
            line_range = try parseLineRange(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "line-numbers")) {
            line_numbers = true;
        }
    }
    if (headers and json) return error.InvalidArgument;
    for (parsed.positionals.items) |ref| try refs.append(allocator, ref);

    const s = try store.Store.open(allocator, .{});
    const list_opts = store.ListOptions{ .pocket = store.activePocket(allocator) };
    const use_lines = line_range != null or line_numbers;
    const range = line_range orelse LineRange{};

    if (headers or json) {
        var selected: std.ArrayList(Meta) = .empty;
        if (filters.items.len > 0) {
            if (refs.items.len > 0) return error.InvalidArgument;
            const items = try s.list(allocator, list_opts);
            var i: usize = 0;
            while (i < items.items.len) : (i += 1) {
                const idx = if (reverse) i else items.items.len - 1 - i;
                if (matchesFilters(&items.items[idx], filters.items)) {
                    try selected.append(allocator, items.items[idx]);
                }
            }
        } else if (refs.items.len == 0) {
            try selected.append(allocator, try s.resolveMeta(allocator, "", list_opts));
        } else {
            var i: usize = 0;
            while (i < refs.items.len) : (i += 1) {
                const idx = if (reverse) refs.items.len - 1 - i else i;
                try selected.append(allocator, try s.resolveMeta(allocator, refs.items[idx], list_opts));
            }
        }

        var out_buf: [16384]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(runtime.process_io, &out_buf);
        const out = &stdout.interface;

        if (json) {
            try out.writeByte('[');
            for (selected.items, 0..) |*meta, idx| {
                if (idx > 0) try out.writeByte(',');
                try out.writeAll("\n  {\"id\": ");
                try display.printJsonString(out, meta.id);
                try out.writeAll(", \"short_id\": ");
                try display.printJsonString(out, meta.shortId());
                try out.writeAll(", \"ts\": ");
                try display.printJsonString(out, meta.ts);
                try out.print(", \"size\": {d}", .{meta.size});
                if (meta.attrs.items.len > 0) {
                    try out.writeAll(", \"attrs\": {");
                    for (meta.attrs.items, 0..) |attr, aidx| {
                        if (aidx > 0) try out.writeAll(", ");
                        try display.printJsonString(out, attr.key);
                        try out.writeAll(": ");
                        try display.printJsonString(out, attr.value);
                    }
                    try out.writeByte('}');
                }
                var data_aw = std.Io.Writer.Allocating.init(allocator);
                if (use_lines) {
                    try s.catIdLines(allocator, meta.id, range.start, range.end, line_numbers, &data_aw.writer);
                } else {
                    try s.catId(allocator, meta.id, &data_aw.writer);
                }
                try out.writeAll(", \"data\": ");
                try display.printJsonString(out, data_aw.written());
                try out.writeByte('}');
            }
            if (selected.items.len > 0) try out.writeByte('\n');
            try out.writeAll("]\n");
        } else {
            for (selected.items, 0..) |*meta, idx| {
                if (idx > 0) try out.writeByte('\n');
                try out.print("==> {s} <==\n", .{meta.shortId()});
                if (use_lines) {
                    try s.catIdLines(allocator, meta.id, range.start, range.end, line_numbers, out);
                } else {
                    try s.catId(allocator, meta.id, out);
                }
            }
        }
        try stdout.flush();
        return 0;
    }

    if (use_lines) {
        var out_buf: [16384]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(runtime.process_io, &out_buf);
        const out = &stdout.interface;
        if (filters.items.len > 0) {
            if (refs.items.len > 0) return error.InvalidArgument;
            const items = try s.list(allocator, list_opts);
            var i: usize = 0;
            while (i < items.items.len) : (i += 1) {
                const idx = if (reverse) i else items.items.len - 1 - i;
                if (matchesFilters(&items.items[idx], filters.items)) {
                    try s.catIdLines(allocator, items.items[idx].id, range.start, range.end, line_numbers, out);
                }
            }
        } else if (refs.items.len == 0) {
            const id = try s.resolve(allocator, "", list_opts);
            try s.catIdLines(allocator, id, range.start, range.end, line_numbers, out);
        } else {
            var i: usize = 0;
            while (i < refs.items.len) : (i += 1) {
                const idx = if (reverse) refs.items.len - 1 - i else i;
                const id = try s.resolve(allocator, refs.items[idx], list_opts);
                try s.catIdLines(allocator, id, range.start, range.end, line_numbers, out);
            }
        }
        try stdout.flush();
        return 0;
    }

    const stdout = runtime.stdoutWriter();
    if (filters.items.len > 0) {
        if (refs.items.len > 0) return error.InvalidArgument;
        const items = try s.list(allocator, list_opts);
        var i: usize = 0;
        while (i < items.items.len) : (i += 1) {
            const idx = if (reverse) i else items.items.len - 1 - i;
            if (matchesFilters(&items.items[idx], filters.items)) try s.catId(allocator, items.items[idx].id, stdout);
        }
    } else if (refs.items.len == 0) {
        const id = try s.resolve(allocator, "", list_opts);
        try s.catId(allocator, id, stdout);
    } else {
        var i: usize = 0;
        while (i < refs.items.len) : (i += 1) {
            const idx = if (reverse) refs.items.len - 1 - i else i;
            const id = try s.resolve(allocator, refs.items[idx], list_opts);
            try s.catId(allocator, id, stdout);
        }
    }
    return 0;
}

fn parseRefsAndFilters(
    allocator: Allocator,
    raw_args: []const [:0]const u8,
    refs: *std.ArrayList([]const u8),
    filters: *std.ArrayList(AttrFilter),
    reverse: *bool,
    allow_reverse: bool,
) !void {
    const spec = if (allow_reverse) cat_spec else cli.CommandSpec{ .name = "cat", .description = cat_spec.description, .usage = cat_spec.usage, .flags = &ref_filter_flags, .arguments = &ref_arguments };
    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, spec);
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "attr")) {
            try appendFilter(allocator, filters, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "pocket")) {
            try filters.append(allocator, .{ .key = types.pocket_attr, .value = flag.value.? });
        } else if (std.mem.eql(u8, flag.name, "reverse")) {
            reverse.* = true;
        }
    }
    for (parsed.positionals.items) |ref| try refs.append(allocator, ref);
}

fn appendFilter(allocator: Allocator, filters: *std.ArrayList(AttrFilter), value: []const u8) !void {
    if (value.len == 0 or std.mem.indexOfScalar(u8, value, ',') != null) return error.InvalidArgument;
    if (std.mem.indexOfScalar(u8, value, '=')) |pos| {
        try filters.append(allocator, .{ .key = value[0..pos], .value = value[pos + 1 ..] });
    } else {
        try filters.append(allocator, .{ .key = value, .value = null });
    }
}

fn matchesFilters(meta: *const Meta, filters: []const AttrFilter) bool {
    for (filters) |filter| {
        const value = meta.attr(filter.key) orelse return false;
        if (filter.value) |wanted| {
            if (!std.mem.eql(u8, value, wanted)) return false;
        }
    }
    return true;
}

fn shortIdSlice(id: []const u8) []const u8 {
    if (id.len <= types.short_id_len) return id;
    return id[id.len - types.short_id_len ..];
}

const GrepContext = struct {
    ids_only: bool,
    id_mode: IdMode,
    id: []const u8,
    out: *std.Io.Writer,
    json: ?*GrepJson,
    has_context: bool = false,
    max_count: usize = 0,
    match_count: usize = 0,
    last_line_no: usize = 0,
    matched: bool = false,
};

const GrepJson = struct {
    out: *std.Io.Writer,
    first: bool = true,

    fn beginMatch(self: *GrepJson, id: []const u8) !void {
        if (!self.first) try self.out.writeByte(',');
        self.first = false;
        try self.out.writeAll("\n  {\"id\": ");
        try display.printJsonString(self.out, id);
        try self.out.writeAll(", \"short_id\": ");
        try display.printJsonString(self.out, shortIdSlice(id));
    }
};

fn grepEmitId(ctx: *GrepContext) !void {
    if (ctx.json) |json| {
        try json.beginMatch(ctx.id);
        try json.out.writeByte('}');
    } else {
        const id_str = if (ctx.id_mode == .full) ctx.id else shortIdSlice(ctx.id);
        try ctx.out.print("{s}\n", .{id_str});
    }
}

fn grepEmitLine(ctx: *GrepContext, line_no: usize, line: []const u8, is_match: bool) !void {
    if (ctx.json) |json| {
        try json.beginMatch(ctx.id);
        try json.out.print(", \"line_no\": {d}, \"line\": ", .{line_no});
        try display.printJsonString(json.out, line);
        if (!is_match) try json.out.writeAll(", \"context\": true");
        try json.out.writeByte('}');
    } else {
        if (ctx.has_context and ctx.last_line_no > 0 and line_no > ctx.last_line_no + 1) {
            try ctx.out.writeAll("--\n");
        }
        const id_str = if (ctx.id_mode == .full) ctx.id else shortIdSlice(ctx.id);
        const sep: u8 = if (is_match) ':' else '-';
        try ctx.out.print("{s}{c}{d}{c}", .{ id_str, sep, line_no, sep });
        try ctx.out.writeAll(line);
        try ctx.out.writeByte('\n');
    }
    ctx.last_line_no = line_no;
}

fn grepOnMatch(ctx: *GrepContext, line_no: usize, line: []const u8) !bool {
    if (ctx.ids_only) {
        if (!ctx.matched) {
            ctx.matched = true;
            try grepEmitId(ctx);
        }
        return false; // one match is enough to report the id
    }
    ctx.matched = true;
    ctx.match_count += 1;
    try grepEmitLine(ctx, line_no, line, true);
    if (ctx.max_count > 0 and ctx.match_count >= ctx.max_count) return false;
    return true;
}

fn grepOnContextLine(ctx: *GrepContext, line_no: usize, line: []const u8, is_match: bool) !bool {
    if (is_match) ctx.matched = true;
    try grepEmitLine(ctx, line_no, line, is_match);
    return true;
}

const GrepWorker = struct {
    data_dir: std.Io.Dir,
    ids: []const []const u8,
    search_patterns: []const []const u8,
    ignore_case: bool,
    ids_only: bool,
    before_ctx: usize,
    after_ctx: usize,
    max_count: usize,
    id_mode: IdMode,
    json: bool,
    arena: std.heap.ArenaAllocator = undefined,
    output: std.Io.Writer.Allocating = undefined,
    any_match: bool = false,
    oom: bool = false,

    fn run(self: *GrepWorker) void {
        self.arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const alloc = self.arena.allocator();
        self.output = std.Io.Writer.Allocating.init(alloc);
        var scanner = store.DataScanner{ .data_dir = self.data_dir };
        var json_out = GrepJson{ .out = &self.output.writer };
        const use_ctx = !self.ids_only and (self.before_ctx > 0 or self.after_ctx > 0);

        for (self.ids) |id| {
            var ctx = GrepContext{
                .ids_only = self.ids_only,
                .id_mode = self.id_mode,
                .id = id,
                .out = &self.output.writer,
                .json = if (self.json) &json_out else null,
                .has_context = use_ctx,
                .max_count = self.max_count,
            };
            const scan_res = if (use_ctx)
                scanner.grepEntryWithContext(alloc, id, self.search_patterns, self.ignore_case, self.before_ctx, self.after_ctx, self.max_count, &ctx, grepOnContextLine)
            else
                scanner.grepEntry(alloc, id, self.search_patterns, self.ignore_case, self.ids_only, &ctx, grepOnMatch);
            scan_res catch |err| {
                if (err == error.OutOfMemory) {
                    self.oom = true;
                    return;
                }
                continue;
            };
            if (ctx.matched) self.any_match = true;
        }
    }
};

fn cmdGrep(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var filters: std.ArrayList(AttrFilter) = .empty;
    var raw_patterns: std.ArrayList([]const u8) = .empty;
    var ignore_case = false;
    var ids_only = false;
    var json = false;
    var id_mode: IdMode = .short;
    var number: usize = 0;
    var max_count: usize = 0;
    var before_ctx: usize = 0;
    var after_ctx: usize = 0;

    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, grep_spec);
    for (parsed.positionals.items) |pos| try raw_patterns.append(allocator, pos);
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "after-context")) {
            after_ctx = try parseUsize(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "attr")) {
            try appendFilter(allocator, &filters, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "before-context")) {
            before_ctx = try parseUsize(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "context")) {
            const n = try parseUsize(flag.value.?);
            before_ctx = n;
            after_ctx = n;
        } else if (std.mem.eql(u8, flag.name, "pattern")) {
            try raw_patterns.append(allocator, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "pocket")) {
            try filters.append(allocator, .{ .key = types.pocket_attr, .value = flag.value.? });
        } else if (std.mem.eql(u8, flag.name, "id")) {
            const m = try parseIdMode(flag.value.?);
            if (m == .pos) return error.InvalidArgument;
            id_mode = m;
        } else if (std.mem.eql(u8, flag.name, "ids")) {
            ids_only = true;
        } else if (std.mem.eql(u8, flag.name, "ignore-case")) {
            ignore_case = true;
        } else if (std.mem.eql(u8, flag.name, "json")) {
            json = true;
        } else if (std.mem.eql(u8, flag.name, "max-count")) {
            max_count = try parseUsize(flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "number")) {
            number = try parseUsize(flag.value.?);
        }
    }
    if (raw_patterns.items.len == 0) return error.InvalidArgument;

    // Filter out patterns containing '\n' (can never match a single line) and pre-lowercase for -i.
    var search_patterns_list: std.ArrayList([]const u8) = .empty;
    for (raw_patterns.items) |pat| {
        if (std.mem.indexOfScalar(u8, pat, '\n') != null) continue;
        if (ignore_case) {
            const lower = try allocator.alloc(u8, pat.len);
            for (pat, 0..) |b, idx| lower[idx] = std.ascii.toLower(b);
            try search_patterns_list.append(allocator, lower);
        } else {
            try search_patterns_list.append(allocator, pat);
        }
    }
    const search_patterns = search_patterns_list.items;

    const s = try store.Store.open(allocator, .{});
    const pocket = store.activePocket(allocator);
    const target_ids: []const []const u8 = if (filters.items.len == 0 and pocket == null)
        try s.listIds(allocator)
    else blk: {
        const items = try s.list(allocator, .{ .pocket = pocket });
        var filtered: std.ArrayList([]const u8) = .empty;
        try filtered.ensureTotalCapacity(allocator, items.items.len);
        for (items.items) |*meta| {
            if (matchesFilters(meta, filters.items)) filtered.appendAssumeCapacity(meta.id);
        }
        break :blk filtered.items;
    };

    var buffer: [16384]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(runtime.process_io, &buffer);
    const out = &stdout.interface;
    var output = GrepJson{ .out = out };

    var any_match = false;
    var matched_entries: usize = 0;
    if (json) try output.out.writeByte('[');

    if (search_patterns.len > 0 and target_ids.len > 0) {
        if (runtime.cwd().openDir(runtime.process_io, s.paths.data, .{})) |data_dir_val| {
            var data_dir = data_dir_val;
            defer data_dir.close(runtime.process_io);

            const max_workers: usize = 6;
            const cpu_count = std.Thread.getCpuCount() catch 4;
            const want_workers: usize = if (number == 0 and target_ids.len >= 64)
                @min(max_workers, @min(cpu_count, target_ids.len / 32))
            else
                1;

            if (want_workers > 1) {
                var workers: [max_workers]GrepWorker = undefined;
                var threads: [max_workers]std.Thread = undefined;
                var spawned: usize = 0;

                for (0..want_workers) |w| {
                    const start = (w * target_ids.len) / want_workers;
                    const end = ((w + 1) * target_ids.len) / want_workers;
                    workers[w] = .{
                        .data_dir = data_dir,
                        .ids = target_ids[start..end],
                        .search_patterns = search_patterns,
                        .ignore_case = ignore_case,
                        .ids_only = ids_only,
                        .before_ctx = before_ctx,
                        .after_ctx = after_ctx,
                        .max_count = max_count,
                        .id_mode = id_mode,
                        .json = json,
                    };
                }

                for (1..want_workers) |w| {
                    threads[w] = std.Thread.spawn(.{}, GrepWorker.run, .{&workers[w]}) catch {
                        // Fall back to running remaining slices on the main thread if spawn fails.
                        break;
                    };
                    spawned += 1;
                }

                workers[0].run();
                for (1 + spawned..want_workers) |w| workers[w].run();
                for (1..1 + spawned) |w| threads[w].join();

                defer for (0..want_workers) |w| workers[w].arena.deinit();

                for (0..want_workers) |w| {
                    if (workers[w].oom) return error.OutOfMemory;
                    const bytes = workers[w].output.written();
                    if (bytes.len > 0) {
                        if (json) {
                            if (!output.first) try out.writeByte(',');
                            output.first = false;
                        }
                        try out.writeAll(bytes);
                    }
                    if (workers[w].any_match) any_match = true;
                }
            } else {
                var scanner = store.DataScanner{ .data_dir = data_dir };
                const use_ctx = !ids_only and (before_ctx > 0 or after_ctx > 0);
                for (target_ids) |id| {
                    if (number > 0 and matched_entries >= number) break;

                    var ctx = GrepContext{
                        .ids_only = ids_only,
                        .id_mode = id_mode,
                        .id = id,
                        .out = out,
                        .json = if (json) &output else null,
                        .has_context = use_ctx,
                        .max_count = max_count,
                    };
                    const scan_res = if (use_ctx)
                        scanner.grepEntryWithContext(allocator, id, search_patterns, ignore_case, before_ctx, after_ctx, max_count, &ctx, grepOnContextLine)
                    else
                        scanner.grepEntry(allocator, id, search_patterns, ignore_case, ids_only, &ctx, grepOnMatch);
                    scan_res catch |err| {
                        // Skip unreadable entries, but never silently drop a failed stdout write.
                        if (stdout.err) |write_err| return write_err;
                        if (err == error.OutOfMemory) return err;
                        continue;
                    };
                    if (ctx.matched) {
                        any_match = true;
                        matched_entries += 1;
                    }
                }
            }
        } else |err| {
            if (err != error.FileNotFound) return err;
        }
    }

    if (json) {
        if (!output.first) try output.out.writeAll("\n");
        try output.out.writeAll("]\n");
    }
    try stdout.flush();
    return if (any_match) 0 else 1;
}

fn confirmationAnswer(input: []const u8) bool {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    return trimmed.len > 0 and (trimmed[0] == 'y' or trimmed[0] == 'Y');
}

fn confirmRemoval(allocator: Allocator, items: []const Meta) !bool {
    if (items.len == 0) return false;
    const out = runtime.stderrWriter();
    const selection = MetaSelection{};
    try display.printLsTable(allocator, out, items, .short, .ls, false, false, .none, false, true, false, 0, true, &selection);
    try out.print("Remove {d} {s}? [y/N] ", .{ items.len, if (items.len == 1) "entry" else "entries" });
    var buf: [16]u8 = undefined;
    const n = try runtime.fileRead(std.Io.File.stdin(), &buf);
    return confirmationAnswer(buf[0..n]);
}

fn requireConfirmation(allocator: Allocator, items: []const Meta, force: bool) !bool {
    if (items.len == 0) return false;
    if (force) return true;
    if (!runtime.stdinIsTty()) return error.ConfirmationRequired;
    return confirmRemoval(allocator, items);
}

fn cmdPath(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var want_attr = false;
    var want_dir = false;
    var ref: ?[]const u8 = null;
    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, path_spec);
    if (parsed.positionals.items.len == 1) ref = parsed.positionals.items[0];
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "attr")) want_attr = true else if (std.mem.eql(u8, flag.name, "dir")) want_dir = true;
    }
    const s = try store.Store.open(allocator, .{});
    const out = runtime.stdoutWriter();
    if (ref) |r| {
        const id = try s.resolve(allocator, r, .{ .pocket = store.activePocket(allocator) });
        if (want_dir) {
            try out.print("{s}\n", .{s.paths.base});
        } else if (want_attr) {
            try out.print("{s}\n", .{try s.attrPath(allocator, id)});
        } else {
            try out.print("{s}\n", .{try s.dataPath(allocator, id)});
        }
    } else {
        if (want_dir) try out.print("{s}\n", .{s.paths.base}) else if (want_attr) try out.print("{s}\n", .{s.paths.attr}) else try out.print("{s}\n", .{s.paths.data});
    }
    return 0;
}

fn cmdAttr(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var json = false;
    var preview = false;
    var separator: []const u8 = "\t";
    var unset: std.ArrayList([]const u8) = .empty;
    var items: std.ArrayList([]const u8) = .empty;

    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, attr_spec);
    const s = try store.Store.open(allocator, .{});
    var meta = try s.resolveMeta(allocator, parsed.positionals.items[0], .{ .pocket = store.activePocket(allocator) });
    const id = meta.id;
    for (parsed.positionals.items[1..]) |item| try items.append(allocator, item);
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "json")) {
            json = true;
        } else if (std.mem.eql(u8, flag.name, "preview")) {
            preview = true;
        } else if (std.mem.eql(u8, flag.name, "separator")) {
            separator = flag.value.?;
        } else if (std.mem.eql(u8, flag.name, "unset")) {
            try unset.append(allocator, flag.value.?);
        }
    }

    if (unset.items.len > 0) {
        if (items.items.len > 0) return error.InvalidArgument;
        for (unset.items) |key| {
            if (!display.writableAttrKey(key)) return error.ReadOnlyAttr;
            meta.unsetAttr(key);
        }
        try s.writeMeta(allocator, id, &meta);
        return 0;
    }

    var has_write = false;
    var has_read = false;
    for (items.items) |item| {
        if (std.mem.indexOfScalar(u8, item, '=') != null) {
            has_write = true;
        } else {
            has_read = true;
        }
    }
    if (has_write and has_read) return error.InvalidArgument;
    if (has_write) {
        for (items.items) |pair| {
            const pos = std.mem.indexOfScalar(u8, pair, '=') orelse return error.InvalidArgument;
            if (!display.writableAttrKey(pair[0..pos])) return error.ReadOnlyAttr;
            try meta.setAttr(allocator, pair[0..pos], pair[pos + 1 ..]);
        }
        try s.writeMeta(allocator, id, &meta);
        return 0;
    }

    var out_buf: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(runtime.process_io, &out_buf);
    const out = &stdout.interface;
    if (json) {
        try display.printAttrJson(out, &meta, items.items, preview);
        try stdout.flush();
        return 0;
    }
    if (items.items.len == 1) {
        const value = display.attrValue(&meta, items.items[0], preview) orelse return error.NotFound;
        try display.printEscapedDisplay(out, value);
        try out.writeByte('\n');
        try stdout.flush();
        return 0;
    }
    if (items.items.len > 0) {
        for (items.items) |key| {
            const value = display.attrValue(&meta, key, preview) orelse return error.NotFound;
            try out.print("{s}{s}", .{ key, separator });
            try display.printEscapedDisplay(out, value);
            try out.writeByte('\n');
        }
        try stdout.flush();
        return 0;
    }
    try out.print("id{s}{s}\nts{s}{s}\nsize{s}{}\n", .{ separator, meta.id, separator, meta.ts, separator, meta.size });
    for (meta.attrs.items) |item| {
        try out.print("{s}{s}", .{ item.key, separator });
        try display.printEscapedDisplay(out, item.value);
        try out.writeByte('\n');
    }
    if (preview and meta.preview.len > 0) {
        try out.print("preview{s}", .{separator});
        try display.printEscapedDisplay(out, meta.preview);
        try out.writeByte('\n');
    }
    try stdout.flush();
    return 0;
}

fn cmdAttrs(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var key: ?[]const u8 = null;
    var count = false;
    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, attrs_spec);
    if (parsed.positionals.items.len == 1) key = parsed.positionals.items[0];
    count = parsed.present("count");
    const items = try store.visibleList(allocator);
    var counts = std.StringHashMap(usize).init(allocator);
    if (items.items.len > 0) {
        const cap: u32 = @intCast(@min(items.items.len, if (key != null) items.items.len else 64));
        try counts.ensureTotalCapacity(cap);
    }
    for (items.items) |*meta| {
        if (key) |wanted| {
            if (meta.attr(wanted)) |value| {
                const entry = try counts.getOrPut(value);
                if (!entry.found_existing) entry.value_ptr.* = 0;
                entry.value_ptr.* += 1;
            }
        } else {
            for (meta.attrs.items) |attr| {
                const entry = try counts.getOrPut(attr.key);
                if (!entry.found_existing) entry.value_ptr.* = 0;
                entry.value_ptr.* += 1;
            }
        }
    }
    var names: std.ArrayList([]const u8) = .empty;
    var it = counts.iterator();
    while (it.next()) |entry| try names.append(allocator, entry.key_ptr.*);
    std.mem.sort([]const u8, names.items, {}, ascSlices);
    var out_buf: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(runtime.process_io, &out_buf);
    const out = &stdout.interface;
    for (names.items) |name| {
        if (count) try out.print("{s}\t{}\n", .{ name, counts.get(name).? }) else try out.print("{s}\n", .{name});
    }
    try stdout.flush();
    return 0;
}

fn cmdLsFromOptions(allocator: Allocator, opts: *const LsCliOptions) !void {
    const id_mode = opts.id;
    var date_mode: ?DateMode = if (opts.date) .ls else null;
    var show_size = opts.size;
    const show_bytes = opts.bytes;
    var attrs_mode: AttrsMode = opts.attrs;
    var show_preview = opts.preview;
    var selection = MetaSelection{};

    if (opts.long) {
        date_mode = .ls;
        show_size = true;
        if (attrs_mode == .none) attrs_mode = .flag;
        show_preview = true;
    }
    if (attrs_mode == .list) selection.show_all = true;

    for (opts.attr) |value| {
        try parseMetaSelectionArg(allocator, &selection, value);
    }
    for (opts.pocket) |value| {
        try selection.filter_values.append(allocator, .{ .key = types.pocket_attr, .value = value });
    }
    const s = try store.Store.open(allocator, .{});
    const items = try s.query(allocator, .{
        .list = .{ .pocket = store.activePocket(allocator) },
        .before = opts.before,
        .after = opts.after,
        .reverse = opts.reverse,
        .number = opts.number,
        .selection = &selection,
    });

    if (opts.json and opts.format != null) return error.InvalidArgument;

    var buffer: [16384]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(runtime.process_io, &buffer);
    const out = &stdout.interface;
    if (opts.format) |format| {
        try display.printLsFormat(allocator, out, items.items, format, opts.width);
    } else if (opts.json) {
        try display.printLsJson(allocator, out, items.items, date_mode orelse .ls);
    } else {
        try display.printLsTable(allocator, out, items.items, id_mode, date_mode, show_size, show_bytes, attrs_mode, opts.name, show_preview, opts.headers, opts.width, opts.color, &selection);
    }
    try stdout.flush();
}

fn cmdRm(allocator: Allocator, raw_args: []const [:0]const u8) !u8 {
    var refs: std.ArrayList([]const u8) = .empty;
    var filters: std.ArrayList(AttrFilter) = .empty;
    var before_ref: ?[]const u8 = null;
    var after_ref: ?[]const u8 = null;
    var force = false;
    const parsed = try cli.parseCommand(allocator, runtime.stderrWriter(), raw_args, rm_spec);
    for (parsed.positionals.items) |ref| try refs.append(allocator, ref);
    for (parsed.flags.items) |flag| {
        if (std.mem.eql(u8, flag.name, "after")) {
            after_ref = flag.value.?;
        } else if (std.mem.eql(u8, flag.name, "attr")) {
            try appendFilter(allocator, &filters, flag.value.?);
        } else if (std.mem.eql(u8, flag.name, "before")) {
            before_ref = flag.value.?;
        } else if (std.mem.eql(u8, flag.name, "force")) {
            force = true;
        }
    }
    if (before_ref != null and after_ref != null) return error.InvalidArgument;
    if (filters.items.len > 0) {
        if (refs.items.len > 0 or before_ref != null or after_ref != null) return error.InvalidArgument;
        const items = try store.visibleList(allocator);
        var matched: std.ArrayList(Meta) = .empty;
        for (items.items) |meta| if (matchesFilters(&meta, filters.items)) try matched.append(allocator, meta);
        if (!try requireConfirmation(allocator, matched.items, force)) return 0;
        var to_remove: std.ArrayList([]const u8) = .empty;
        for (matched.items) |meta| try to_remove.append(allocator, meta.id);
        try store.removeIds(allocator, to_remove.items);
        return 0;
    }
    if (before_ref) |reference| {
        if (refs.items.len > 0) return error.InvalidArgument;
        const s = try store.Store.open(allocator, .{});
        const items = try s.query(allocator, .{
            .list = .{ .pocket = store.activePocket(allocator) },
            .before = reference,
        });
        if (!try requireConfirmation(allocator, items.items, force)) return 0;
        var to_remove: std.ArrayList([]const u8) = .empty;
        for (items.items) |meta| try to_remove.append(allocator, meta.id);
        try store.removeIds(allocator, to_remove.items);
        return 0;
    }
    if (after_ref) |reference| {
        if (refs.items.len > 0) return error.InvalidArgument;
        const s = try store.Store.open(allocator, .{});
        const items = try s.query(allocator, .{
            .list = .{ .pocket = store.activePocket(allocator) },
            .after = reference,
        });
        if (!try requireConfirmation(allocator, items.items, force)) return 0;
        var to_remove: std.ArrayList([]const u8) = .empty;
        for (items.items) |meta| try to_remove.append(allocator, meta.id);
        try store.removeIds(allocator, to_remove.items);
        return 0;
    }
    if (refs.items.len == 0) return error.InvalidArgument;
    if (refs.items.len == 1) {
        try store.removeId(allocator, try store.resolve(allocator, refs.items[0]));
        return 0;
    }
    var remaining = try store.visibleList(allocator);
    var to_remove: std.ArrayList([]const u8) = .empty;
    for (refs.items) |r| {
        const idx = try store.resolveInItemsIndex(allocator, remaining.items, r);
        try to_remove.append(allocator, remaining.items[idx].id);
        _ = remaining.orderedRemove(idx);
    }
    try store.removeIds(allocator, to_remove.items);
    return 0;
}

fn parseMetaSelectionArg(allocator: Allocator, sel: *MetaSelection, value: []const u8) !void {
    if (std.mem.startsWith(u8, value, "++")) {
        const rest = value[2..];
        if (std.mem.indexOfScalar(u8, rest, '=')) |pos| {
            try sel.display_tags.append(allocator, rest[0..pos]);
            try sel.filter_values.append(allocator, .{ .key = rest[0..pos], .value = rest[pos + 1 ..] });
        } else {
            try sel.display_tags.append(allocator, rest);
            try sel.filter_tags.append(allocator, rest);
        }
    } else if (std.mem.startsWith(u8, value, "+")) {
        try sel.display_tags.append(allocator, value[1..]);
    } else if (std.mem.indexOfScalar(u8, value, '=')) |pos| {
        try sel.filter_values.append(allocator, .{ .key = value[0..pos], .value = value[pos + 1 ..] });
    } else {
        try sel.filter_tags.append(allocator, value);
    }
}

fn ascSlices(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const testing = std.testing;

test "confirmationAnswer accepts only y/Y as confirmation" {
    try testing.expect(confirmationAnswer("y"));
    try testing.expect(confirmationAnswer("Y\n"));
    try testing.expect(confirmationAnswer("yes"));
    try testing.expect(!confirmationAnswer("n"));
    try testing.expect(!confirmationAnswer(""));
    try testing.expect(!confirmationAnswer("\n"));
    try testing.expect(!confirmationAnswer("no"));
}

test "inheritAttrs copies user attrs, skips partial, and is overridable" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const allocator = arena_state.allocator();

    var original = Meta.init();
    try original.setAttr(allocator, "name", "prefs");
    try original.setAttr(allocator, "partial", "true");
    try original.setAttr(allocator, "pocket", "memory");

    var attrs: std.ArrayList(Attr) = .empty;
    try inheritAttrs(allocator, &attrs, &original);
    try testing.expectEqual(@as(usize, 2), attrs.items.len);
    try testing.expect(hasAttr(attrs.items, "name"));
    try testing.expect(hasAttr(attrs.items, "pocket"));
    try testing.expect(!hasAttr(attrs.items, "partial"));

    // CLI flags applied after inheritance overwrite inherited values.
    try setAttrList(allocator, &attrs, "name", "prefs2");
    try testing.expectEqual(@as(usize, 2), attrs.items.len);
    for (attrs.items) |item| {
        if (std.mem.eql(u8, item.key, "name")) try testing.expectEqualStrings("prefs2", item.value);
    }
}

test "indexOfIgnoreCaseAscii respects case sensitivity" {
    try testing.expect(std.mem.indexOf(u8, "BETA needle here", "needle") != null);
    try testing.expect(std.mem.indexOf(u8, "BETA NEEDLE here", "needle") == null);
    try testing.expect(stash_format.indexOfIgnoreCaseAscii("BETA NEEDLE here", "needle") != null);
    try testing.expect(std.mem.indexOf(u8, "anything", "") != null);
    try testing.expect(std.mem.indexOf(u8, "", "x") == null);
}

test "grep JSON separates matches and escapes lines and IDs" {
    var buffer: [512]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    var json = GrepJson{ .out = &writer };
    var id = "0123456789".*;
    var ctx = GrepContext{
        .ids_only = false,
        .id_mode = .short,
        .id = &id,
        .out = &writer,
        .json = &json,
    };
    try testing.expect(try grepOnMatch(&ctx, 2, "hit\t\"x\""));
    try testing.expect(try grepOnMatch(&ctx, 3, "hit"));
    try testing.expectEqualStrings(
        "\n  {\"id\": \"0123456789\", \"short_id\": \"23456789\", \"line_no\": 2, \"line\": \"hit\\t\\\"x\\\"\"}," ++
            "\n  {\"id\": \"0123456789\", \"short_id\": \"23456789\", \"line_no\": 3, \"line\": \"hit\"}",
        writer.buffered(),
    );
    writer.end = 0;
    json.first = true;
    ctx.ids_only = true;
    ctx.matched = false;
    try testing.expect(!try grepOnMatch(&ctx, 2, "hit"));
    try testing.expectEqualStrings("\n  {\"id\": \"0123456789\", \"short_id\": \"23456789\"}", writer.buffered());
}

test "parseLineRange parses inclusive, open-ended, and single-line ranges" {
    const r1 = try parseLineRange("390:440");
    try testing.expectEqual(@as(usize, 390), r1.start);
    try testing.expectEqual(@as(?usize, 440), r1.end);

    const r2 = try parseLineRange("10:");
    try testing.expectEqual(@as(usize, 10), r2.start);
    try testing.expectEqual(@as(?usize, null), r2.end);

    const r3 = try parseLineRange(":20");
    try testing.expectEqual(@as(usize, 1), r3.start);
    try testing.expectEqual(@as(?usize, 20), r3.end);

    const r4 = try parseLineRange("42");
    try testing.expectEqual(@as(usize, 42), r4.start);
    try testing.expectEqual(@as(?usize, 42), r4.end);

    try testing.expectError(error.InvalidArgument, parseLineRange(""));
    try testing.expectError(error.InvalidArgument, parseLineRange(":"));
    try testing.expectError(error.InvalidArgument, parseLineRange("0:5"));
    try testing.expectError(error.InvalidArgument, parseLineRange("10:5"));
}
