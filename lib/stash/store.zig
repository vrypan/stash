const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime.zig");
const types = @import("types.zig");
const format = @import("format.zig");

const darwin_clone = if (builtin.os.tag == .macos) struct {
    extern "c" fn clonefile(src: [*:0]const u8, dst: [*:0]const u8, flags: u32) c_int;
} else struct {};

const Allocator = std.mem.Allocator;
const Attr = types.Attr;
const Meta = types.Meta;
const Paths = types.Paths;

const list_cache_name = "list.z.cache";
const list_delta_name = "list.z.delta";
const list_cache_magic = "stash-list-z-cache-v3\n";
const list_delta_op_put: u8 = 1;
const list_delta_op_del: u8 = 2;
const delta_compact_ops: usize = 64;
const delta_compact_bytes: usize = 32 * 1024;

pub const PushResult = struct {
    id: []u8,
    interrupted: bool = false,
};

pub const StoreOptions = struct {
    stash_dir: ?[]const u8 = null,
};

pub const ListOptions = struct {
    pocket: ?[]const u8 = null,
};

pub const QueryOptions = struct {
    list: ListOptions = .{},
    before: ?[]const u8 = null,
    after: ?[]const u8 = null,
    reverse: bool = false,
    number: usize = 0,
    selection: ?*const types.MetaSelection = null,
};

pub const Store = struct {
    paths: Paths,

    pub fn open(allocator: Allocator, options: StoreOptions) !Store {
        return .{ .paths = try pathsFromOptions(allocator, options) };
    }

    pub fn dataPath(self: *const Store, allocator: Allocator, id: []const u8) ![]u8 {
        return std.fs.path.join(allocator, &.{ self.paths.data, id });
    }

    pub fn attrPath(self: *const Store, allocator: Allocator, id: []const u8) ![]u8 {
        return std.fs.path.join(allocator, &.{ self.paths.attr, id });
    }

    pub fn list(self: *const Store, allocator: Allocator, options: ListOptions) !std.ArrayList(Meta) {
        return listWithPaths(allocator, &self.paths, options.pocket);
    }

    pub fn listIds(self: *const Store, allocator: Allocator) ![]const []const u8 {
        if (readListCacheIds(allocator, &self.paths)) |ids| {
            return ids;
        } else |_| {
            const rebuilt = try listAll(allocator, &self.paths);
            writeListCache(allocator, &self.paths, rebuilt.items) catch {};
            const ids = try allocator.alloc([]const u8, rebuilt.items.len);
            for (rebuilt.items, 0..) |meta, idx| ids[idx] = meta.id;
            return ids;
        }
    }

    pub fn query(self: *const Store, allocator: Allocator, options: QueryOptions) !std.ArrayList(Meta) {
        if (options.before != null and options.after != null) return error.InvalidArgument;

        const has_filters = if (options.selection) |sel|
            sel.filter_tags.items.len > 0 or sel.filter_values.items.len > 0
        else
            false;
        const early_limit: ?usize = if (options.number > 0 and options.before == null and options.after == null and !options.reverse and options.list.pocket == null and !has_filters)
            options.number
        else
            null;

        var items = try listWithPathsLimit(allocator, &self.paths, options.list.pocket, early_limit);
        if (options.before) |reference| {
            const id = try resolveInItems(allocator, items.items, reference);
            keepOlderThan(&items, id);
        } else if (options.after) |reference| {
            const id = try resolveInItems(allocator, items.items, reference);
            keepNewerThan(&items, id);
        }
        if (options.selection) |selection| filterItems(&items, selection);
        if (options.reverse) std.mem.reverse(Meta, items.items);
        if (options.number > 0 and items.items.len > options.number) items.items.len = options.number;
        return items;
    }

    pub fn resolve(self: *const Store, allocator: Allocator, input: []const u8, options: ListOptions) ![]u8 {
        return resolveWithListOptions(allocator, self, input, options);
    }

    pub fn resolveMeta(self: *const Store, allocator: Allocator, input: []const u8, options: ListOptions) !Meta {
        return resolveMetaWithListOptions(allocator, self, input, options);
    }

    pub fn getMeta(self: *const Store, allocator: Allocator, id: []const u8) !Meta {
        const path = try self.attrPath(allocator, id);
        const data = try runtime.cwd().readFileAlloc(runtime.process_io, path, allocator, .limited(16 * 1024 * 1024));
        return parseAttrFile(allocator, data);
    }

    pub fn writeMeta(self: *const Store, allocator: Allocator, id: []const u8, meta: *const Meta) !void {
        const fresh = cacheIsFreshForMutation(allocator, &self.paths);
        try writeMetaFile(allocator, try std.fs.path.join(allocator, &.{ self.paths.attr, id }), meta);
        if (fresh) {
            appendDeltaPut(allocator, &self.paths, meta) catch {
                invalidateCacheWithPaths(allocator, &self.paths);
            };
        } else {
            invalidateCacheWithPaths(allocator, &self.paths);
        }
    }

    pub fn setAttr(self: *const Store, allocator: Allocator, id: []const u8, key: []const u8, value: []const u8) !void {
        var meta = try self.getMeta(allocator, id);
        try meta.setAttr(allocator, key, value);
        try self.writeMeta(allocator, id, &meta);
    }

    pub fn catId(self: *const Store, allocator: Allocator, id: []const u8, writer: anytype) !void {
        var file = try runtime.cwd().openFile(runtime.process_io, try self.dataPath(allocator, id), .{});
        defer file.close(runtime.process_io);
        var buf: [262144]u8 = undefined;
        while (true) {
            const n = try runtime.fileRead(file, &buf);
            if (n == 0) break;
            try writer.writeAll(buf[0..n]);
        }
    }

    pub fn catIdLines(
        self: *const Store,
        allocator: Allocator,
        id: []const u8,
        start_line: usize,
        end_line: ?usize,
        line_numbers: bool,
        writer: anytype,
    ) !void {
        var file = try runtime.cwd().openFile(runtime.process_io, try self.dataPath(allocator, id), .{});
        defer file.close(runtime.process_io);
        var buf: [65536]u8 = undefined;
        var line_no: usize = 1;
        var at_line_start = true;

        while (true) {
            if (end_line) |end| if (line_no > end) break;
            const n = try runtime.fileRead(file, &buf);
            if (n == 0) break;
            const data = buf[0..n];

            // SIMD fast-skip entire chunks before start_line.
            if (line_no < start_line) {
                const nl_count = format.countByteFast(data, '\n');
                if (line_no + nl_count < start_line) {
                    line_no += nl_count;
                    continue;
                }
            }

            var pos: usize = 0;
            while (pos < data.len) {
                if (end_line) |end| if (line_no > end) return;
                const nl = std.mem.indexOfScalarPos(u8, data, pos, '\n');
                const seg_end = if (nl) |idx| idx + 1 else data.len;
                if (line_no >= start_line) {
                    if (line_numbers and at_line_start) {
                        try writer.print("{d}:", .{line_no});
                    }
                    try writer.writeAll(data[pos..seg_end]);
                }
                if (nl != null) {
                    line_no += 1;
                    at_line_start = true;
                } else {
                    at_line_start = false;
                }
                pos = seg_end;
            }
        }
    }

    pub fn openDataScanner(self: *const Store) !DataScanner {
        const dir = try runtime.cwd().openDir(runtime.process_io, self.paths.data, .{});
        return .{ .data_dir = dir };
    }

    pub fn scanDataLines(
        self: *const Store,
        allocator: Allocator,
        id: []const u8,
        context: anytype,
        comptime onLine: fn (@TypeOf(context), usize, []const u8) anyerror!bool,
    ) !void {
        var file = try runtime.cwd().openFile(runtime.process_io, try self.dataPath(allocator, id), .{});
        defer file.close(runtime.process_io);

        var line_buf: std.ArrayList(u8) = .empty;
        var read_buf: [65536]u8 = undefined;
        var line_no: usize = 1;
        while (true) {
            const n = try runtime.fileRead(file, &read_buf);
            if (n == 0) break;
            const data = read_buf[0..n];
            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, data, start, '\n')) |end| {
                const part = data[start..end];
                const line = if (line_buf.items.len > 0) blk: {
                    try line_buf.appendSlice(allocator, part);
                    const value = std.mem.trim(u8, line_buf.items, "\r");
                    break :blk value;
                } else std.mem.trim(u8, part, "\r");

                const keep_going = try onLine(context, line_no, line);
                line_buf.clearRetainingCapacity();
                line_no += 1;
                if (!keep_going) return;
                start = end + 1;
            }
            if (start < data.len) try line_buf.appendSlice(allocator, data[start..]);
        }

        if (line_buf.items.len > 0) {
            const line = std.mem.trim(u8, line_buf.items, "\r");
            _ = try onLine(context, line_no, line);
        }
    }
};

pub const DataScanner = struct {
    data_dir: std.Io.Dir,
    read_buf: [65536]u8 = undefined,
    line_buf: std.ArrayList(u8) = .empty,

    pub fn deinit(self: *DataScanner) void {
        self.data_dir.close(runtime.process_io);
    }

    fn findPattern(haystack: []const u8, pattern: []const u8, ignore_case: bool) ?usize {
        if (ignore_case) return format.indexOfIgnoreCaseAsciiLower(haystack, pattern);
        return format.indexOfFast(haystack, pattern);
    }

    fn findAnyPattern(haystack: []const u8, patterns: []const []const u8, ignore_case: bool) ?usize {
        if (patterns.len == 1) return findPattern(haystack, patterns[0], ignore_case);
        var best: ?usize = null;
        for (patterns) |pat| {
            const limit = if (best) |b| @min(haystack.len, b + pat.len) else haystack.len;
            if (findPattern(haystack[0..limit], pat, ignore_case)) |pos| {
                if (best == null or pos < best.?) {
                    best = pos;
                    if (pos == 0) return 0;
                }
            }
        }
        return best;
    }

    fn matchesAnyPattern(line: []const u8, patterns: []const []const u8, ignore_case: bool) bool {
        for (patterns) |pat| {
            if (findPattern(line, pat, ignore_case) != null) return true;
        }
        return false;
    }

    /// Open `id` once via `openat`, skip binary entries (NUL in first 4 KiB),
    /// and scan chunks for any of `patterns` (must already be ASCII-lowercased when `ignore_case` is true).
    /// Only splits and invokes `onMatch` for lines that actually match.
    pub fn grepEntry(
        self: *DataScanner,
        allocator: Allocator,
        id: []const u8,
        patterns: []const []const u8,
        ignore_case: bool,
        ids_only: bool,
        context: anytype,
        comptime onMatch: fn (@TypeOf(context), usize, []const u8) anyerror!bool,
    ) !void {
        var file = try self.data_dir.openFile(runtime.process_io, id, .{});
        defer file.close(runtime.process_io);

        self.line_buf.clearRetainingCapacity();
        var line_no: usize = 1;
        var first_chunk = true;

        while (true) {
            const n = try runtime.fileRead(file, &self.read_buf);
            if (n == 0) break;
            const data = self.read_buf[0..n];

            if (first_chunk) {
                first_chunk = false;
                if (std.mem.indexOfScalar(u8, data[0..@min(n, 4096)], 0) != null) return;
            }

            var start: usize = 0;
            if (self.line_buf.items.len > 0) {
                if (std.mem.indexOfScalar(u8, data, '\n')) |end| {
                    try self.line_buf.appendSlice(allocator, data[0..end]);
                    const line = std.mem.trim(u8, self.line_buf.items, "\r");
                    if (matchesAnyPattern(line, patterns, ignore_case)) {
                        const keep_going = try onMatch(context, line_no, line);
                        if (!keep_going) return;
                    }
                    self.line_buf.clearRetainingCapacity();
                    line_no += 1;
                    start = end + 1;
                } else {
                    try self.line_buf.appendSlice(allocator, data);
                    continue;
                }
            }

            if (start >= data.len) continue;
            const rem = data[start..];
            const last_nl = std.mem.lastIndexOfScalar(u8, rem, '\n') orelse {
                try self.line_buf.appendSlice(allocator, rem);
                continue;
            };

            const complete = rem[0 .. last_nl + 1];
            const tail = rem[last_nl + 1 ..];

            var scan_pos: usize = 0;
            while (scan_pos < complete.len) {
                const rel_hit = findAnyPattern(complete[scan_pos..], patterns, ignore_case) orelse break;
                const hit = scan_pos + rel_hit;
                const line_start = if (std.mem.lastIndexOfScalar(u8, complete[scan_pos..hit], '\n')) |nl|
                    scan_pos + nl + 1
                else
                    scan_pos;
                if (!ids_only) {
                    line_no += format.countByteFast(complete[scan_pos..line_start], '\n');
                }
                const line_end = std.mem.indexOfScalarPos(u8, complete, hit, '\n').?;
                const line = std.mem.trim(u8, complete[line_start..line_end], "\r");
                if (matchesAnyPattern(line, patterns, ignore_case)) {
                    const keep_going = try onMatch(context, line_no, line);
                    if (!keep_going) return;
                }
                line_no += 1;
                scan_pos = line_end + 1;
            }
            if (!ids_only and scan_pos < complete.len) {
                line_no += format.countByteFast(complete[scan_pos..], '\n');
            }
            if (tail.len > 0) try self.line_buf.appendSlice(allocator, tail);
        }

        if (self.line_buf.items.len > 0) {
            const line = std.mem.trim(u8, self.line_buf.items, "\r");
            if (matchesAnyPattern(line, patterns, ignore_case)) {
                _ = try onMatch(context, line_no, line);
            }
        }
    }

    /// Context-aware grep scanner (used only when before_ctx > 0 or after_ctx > 0).
    /// Maintains a bounded ring buffer of the last `before_ctx` lines and emits
    /// matches + non-overlapping context lines via `onLine(context, line_no, line, is_match)`.
    pub fn grepEntryWithContext(
        self: *DataScanner,
        allocator: Allocator,
        id: []const u8,
        patterns: []const []const u8,
        ignore_case: bool,
        before_ctx: usize,
        after_ctx: usize,
        max_count: usize,
        context: anytype,
        comptime onLine: fn (@TypeOf(context), usize, []const u8, bool) anyerror!bool,
    ) !void {
        var file = try self.data_dir.openFile(runtime.process_io, id, .{});
        defer file.close(runtime.process_io);

        self.line_buf.clearRetainingCapacity();
        var line_no: usize = 1;
        var first_chunk = true;

        const RingSlot = struct {
            line_no: usize = 0,
            buf: std.ArrayList(u8) = .empty,
        };
        const ring: []RingSlot = if (before_ctx > 0) try allocator.alloc(RingSlot, before_ctx) else &.{};
        for (ring) |*slot| slot.* = .{};
        var ring_count: usize = 0;
        var ring_head: usize = 0; // next write slot
        var last_emitted: usize = 0;
        var after_remaining: usize = 0;
        var match_count: usize = 0;

        const processLine = struct {
            fn call(
                alloc: Allocator,
                lno: usize,
                line: []const u8,
                pats: []const []const u8,
                icase: bool,
                b_ctx: usize,
                a_ctx: usize,
                m_cap: usize,
                ring_slice: []RingSlot,
                r_count: *usize,
                r_head: *usize,
                last_emit: *usize,
                a_rem: *usize,
                m_cnt: *usize,
                ctx: @TypeOf(context),
            ) !bool {
                const cap_reached = m_cap > 0 and m_cnt.* >= m_cap;
                const matched = !cap_reached and matchesAnyPattern(line, pats, icase);
                if (matched) {
                    if (b_ctx > 0 and r_count.* > 0) {
                        const start_idx = if (r_count.* == b_ctx) r_head.* else 0;
                        var k: usize = 0;
                        while (k < r_count.*) : (k += 1) {
                            const slot = &ring_slice[(start_idx + k) % b_ctx];
                            if (slot.line_no > last_emit.*) {
                                if (!try onLine(ctx, slot.line_no, slot.buf.items, false)) return false;
                                last_emit.* = slot.line_no;
                            }
                        }
                        r_count.* = 0;
                        r_head.* = 0;
                    }
                    const keep = try onLine(ctx, lno, line, true);
                    last_emit.* = lno;
                    m_cnt.* += 1;
                    a_rem.* = a_ctx;
                    if (!keep) return false;
                    if (m_cap > 0 and m_cnt.* >= m_cap and a_rem.* == 0) return false;
                    return true;
                }
                if (a_rem.* > 0) {
                    a_rem.* -= 1;
                    if (lno > last_emit.*) {
                        if (!try onLine(ctx, lno, line, false)) return false;
                        last_emit.* = lno;
                    }
                    if (cap_reached and a_rem.* == 0) return false;
                    return true;
                }
                if (cap_reached) return false;
                if (b_ctx > 0) {
                    const slot = &ring_slice[r_head.*];
                    slot.line_no = lno;
                    slot.buf.clearRetainingCapacity();
                    try slot.buf.appendSlice(alloc, line);
                    r_head.* = (r_head.* + 1) % b_ctx;
                    if (r_count.* < b_ctx) r_count.* += 1;
                }
                return true;
            }
        }.call;

        while (true) {
            const n = try runtime.fileRead(file, &self.read_buf);
            if (n == 0) break;
            const data = self.read_buf[0..n];
            if (first_chunk) {
                first_chunk = false;
                if (std.mem.indexOfScalar(u8, data[0..@min(n, 4096)], 0) != null) return;
            }
            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, data, start, '\n')) |end| {
                const part = data[start..end];
                const line = if (self.line_buf.items.len > 0) blk: {
                    try self.line_buf.appendSlice(allocator, part);
                    break :blk std.mem.trim(u8, self.line_buf.items, "\r");
                } else std.mem.trim(u8, part, "\r");

                const keep = try processLine(
                    allocator,
                    line_no,
                    line,
                    patterns,
                    ignore_case,
                    before_ctx,
                    after_ctx,
                    max_count,
                    ring,
                    &ring_count,
                    &ring_head,
                    &last_emitted,
                    &after_remaining,
                    &match_count,
                    context,
                );
                self.line_buf.clearRetainingCapacity();
                line_no += 1;
                if (!keep) return;
                start = end + 1;
            }
            if (start < data.len) try self.line_buf.appendSlice(allocator, data[start..]);
        }

        if (self.line_buf.items.len > 0) {
            const line = std.mem.trim(u8, self.line_buf.items, "\r");
            _ = try processLine(
                allocator,
                line_no,
                line,
                patterns,
                ignore_case,
                before_ctx,
                after_ctx,
                max_count,
                ring,
                &ring_count,
                &ring_head,
                &last_emitted,
                &after_remaining,
                &match_count,
                context,
            );
        }
    }
};

fn pathsFromOptions(allocator: Allocator, options: StoreOptions) !Paths {
    const base = if (options.stash_dir) |dir|
        try allocator.dupe(u8, dir)
    else if (runtime.env("STASH_DIR")) |dir|
        try allocator.dupe(u8, dir)
    else blk: {
        const home = runtime.env("HOME") orelse return error.InvalidArgument;
        break :blk try std.fs.path.join(allocator, &.{ home, ".stash" });
    };
    return .{
        .base = base,
        .data = try std.fs.path.join(allocator, &.{ base, "data" }),
        .attr = try std.fs.path.join(allocator, &.{ base, "attr" }),
        .tmp = try std.fs.path.join(allocator, &.{ base, "tmp" }),
        .cache = try std.fs.path.join(allocator, &.{ base, "cache" }),
    };
}

pub fn basePaths(allocator: Allocator) !Paths {
    return pathsFromOptions(allocator, .{});
}

fn ensureStoreDirs(p: *const Paths) !void {
    try runtime.cwd().createDirPath(runtime.process_io, p.data);
    try runtime.cwd().createDirPath(runtime.process_io, p.attr);
    try runtime.cwd().createDirPath(runtime.process_io, p.tmp);
    try runtime.cwd().createDirPath(runtime.process_io, p.cache);
}

fn invalidateCacheWithPaths(allocator: Allocator, p: *const Paths) void {
    if (std.fs.path.join(allocator, &.{ p.cache, list_cache_name })) |path| {
        runtime.cwd().deleteFile(runtime.process_io, path) catch {};
    } else |_| {}
    if (std.fs.path.join(allocator, &.{ p.cache, list_delta_name })) |path| {
        runtime.cwd().deleteFile(runtime.process_io, path) catch {};
    } else |_| {}
}

pub fn dataPath(allocator: Allocator, id: []const u8) ![]u8 {
    const p = try basePaths(allocator);
    return std.fs.path.join(allocator, &.{ p.data, id });
}

pub fn attrPath(allocator: Allocator, id: []const u8) ![]u8 {
    const p = try basePaths(allocator);
    return std.fs.path.join(allocator, &.{ p.attr, id });
}

pub fn activePocket(allocator: Allocator) ?[]const u8 {
    _ = allocator;
    const value = runtime.env(types.pocket_env) orelse return null;
    const trimmed = std.mem.trim(u8, value, " \t\r\n");
    if (trimmed.len == 0) return null;
    return trimmed;
}

fn visible(meta: *const Meta, pocket: ?[]const u8) bool {
    if (pocket) |pocket_value| {
        return if (meta.attr(types.pocket_attr)) |value| std.mem.eql(u8, value, pocket_value) else false;
    }
    return true;
}

fn filterItems(items: *std.ArrayList(Meta), selection: *const types.MetaSelection) void {
    var write: usize = 0;
    for (items.items) |item| {
        if (matchesMetaSelection(&item, selection)) {
            items.items[write] = item;
            write += 1;
        }
    }
    items.items.len = write;
}

fn keepOlderThan(items: *std.ArrayList(Meta), id: []const u8) void {
    if (findMetaIndex(items.items, id)) |idx| {
        const older = items.items[idx + 1 ..];
        std.mem.copyForwards(Meta, items.items[0..older.len], older);
        items.items.len = older.len;
        return;
    }
    items.items.len = 0;
}

fn keepNewerThan(items: *std.ArrayList(Meta), id: []const u8) void {
    if (findMetaIndex(items.items, id)) |idx| {
        items.items.len = idx;
        return;
    }
    items.items.len = 0;
}

fn matchesMetaSelection(meta: *const Meta, selection: *const types.MetaSelection) bool {
    for (selection.filter_tags.items) |key| if (meta.attr(key) == null) return false;
    for (selection.filter_values.items) |filter| {
        const value = meta.attr(filter.key) orelse return false;
        if (!std.mem.eql(u8, value, filter.value.?)) return false;
    }
    return true;
}

fn tryCloneFile(p: *const Paths, src: []const u8, dst: []const u8) bool {
    if (comptime builtin.os.tag != .macos) return false;
    var src_buf: [4096]u8 = undefined;
    var dst_buf: [4096]u8 = undefined;
    if (src.len >= src_buf.len or dst.len >= dst_buf.len) return false;
    @memcpy(src_buf[0..src.len], src);
    src_buf[src.len] = 0;
    @memcpy(dst_buf[0..dst.len], dst);
    dst_buf[dst.len] = 0;
    const src_z: [*:0]const u8 = src_buf[0..src.len :0];
    const dst_z: [*:0]const u8 = dst_buf[0..dst.len :0];
    if (darwin_clone.clonefile(src_z, dst_z, 0) == 0) return true;
    ensureStoreDirs(p) catch return false;
    return darwin_clone.clonefile(src_z, dst_z, 0) == 0;
}

fn tryCopyFileRange(in_fd: std.posix.fd_t, out_fd: std.posix.fd_t) i64 {
    if (comptime builtin.os.tag != .linux) return 0;
    var copied: i64 = 0;
    while (true) {
        const rc = std.os.linux.copy_file_range(in_fd, null, out_fd, null, 2 * 1024 * 1024, 0);
        switch (std.os.linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return copied;
                copied += @intCast(rc);
            },
            else => return copied,
        }
    }
}

pub fn pushInput(allocator: Allocator, file_arg: ?[]const u8, attrs: []const Attr, tee_mode: bool, save_on_error: bool) !PushResult {
    const p = try basePaths(allocator);
    const ns = format.nowNs();
    const id = try newUlidFromNs(allocator, ns);

    // Stack buffer for tmp file name suffixes: "<26-char ulid>.data" fits in 64 bytes
    var tmp_name_buf: [64]u8 = undefined;
    const tmp_data_name = std.fmt.bufPrint(&tmp_name_buf, "{s}.data", .{id}) catch return error.Overflow;
    const tmp_data = try std.fs.path.join(allocator, &.{ p.tmp, tmp_data_name });

    // Use a fixed 512-byte stack buffer for the preview sample
    var sample_buf: [512]u8 = undefined;
    var sample_len: usize = 0;
    var total: i64 = 0;
    var interrupted = false;

    if (file_arg) |path| {
        var in_file = try runtime.cwd().openFile(runtime.process_io, path, .{});
        defer in_file.close(runtime.process_io);

        while (sample_len < sample_buf.len) {
            const n = try runtime.fileRead(in_file, sample_buf[sample_len..]);
            if (n == 0) break;
            sample_len += n;
        }

        const in_stat = in_file.stat(runtime.process_io) catch null;
        const cloned = if (in_stat) |st|
            st.kind == .file and tryCloneFile(&p, path, tmp_data)
        else
            false;

        if (cloned) {
            total = @intCast(in_stat.?.size);
        } else {
            var out_file = runtime.cwd().createFile(runtime.process_io, tmp_data, .{}) catch |err| switch (err) {
                error.FileNotFound => blk: {
                    try ensureStoreDirs(&p);
                    break :blk try runtime.cwd().createFile(runtime.process_io, tmp_data, .{});
                },
                else => return err,
            };
            var out_file_open = true;
            errdefer {
                if (out_file_open) out_file.close(runtime.process_io);
                runtime.cwd().deleteFile(runtime.process_io, tmp_data) catch {};
            }

            if (sample_len > 0) {
                try out_file.writeStreamingAll(runtime.process_io, sample_buf[0..sample_len]);
                total += @intCast(sample_len);
            }
            total += tryCopyFileRange(in_file.handle, out_file.handle);
            var buf: [262144]u8 = undefined;
            while (true) {
                const n = try runtime.fileRead(in_file, &buf);
                if (n == 0) break;
                try out_file.writeStreamingAll(runtime.process_io, buf[0..n]);
                total += @intCast(n);
            }
            out_file.close(runtime.process_io);
            out_file_open = false;
        }
    } else {
        var out_file = runtime.cwd().createFile(runtime.process_io, tmp_data, .{}) catch |err| switch (err) {
            error.FileNotFound => blk: {
                try ensureStoreDirs(&p);
                break :blk try runtime.cwd().createFile(runtime.process_io, tmp_data, .{});
            },
            else => return err,
        };
        var out_file_open = true;
        errdefer {
            if (out_file_open) out_file.close(runtime.process_io);
            runtime.cwd().deleteFile(runtime.process_io, tmp_data) catch {};
        }

        var buf: [262144]u8 = undefined;
        const stdout = runtime.stdoutWriter();
        const stdin = std.Io.File.stdin();
        var signals = runtime.installInterruptHandlers();
        defer signals.deinit();
        while (true) {
            if (runtime.interrupted()) {
                interrupted = true;
                break;
            }
            const n = runtime.fileRead(stdin, &buf) catch |err| {
                if (save_on_error and total > 0) {
                    interrupted = true;
                    break;
                }
                return err;
            };
            if (n == 0) break;
            if (sample_len < sample_buf.len) {
                const need = @min(sample_buf.len - sample_len, n);
                @memcpy(sample_buf[sample_len .. sample_len + need], buf[0..need]);
                sample_len += need;
            }
            try out_file.writeStreamingAll(runtime.process_io, buf[0..n]);
            total += @intCast(n);
            if (tee_mode) stdout.writeAll(buf[0..n]) catch |err| {
                if (err == error.BrokenPipe) break;
                return err;
            };
        }
        if (interrupted and (!save_on_error or total == 0)) return error.InputInterrupted;
        out_file.close(runtime.process_io);
        out_file_open = false;
    }

    var meta = Meta.init();
    meta.id = id;
    meta.ts = try timestampFromNs(allocator, ns);
    meta.size = total;
    meta.preview = try buildPreview(allocator, sample_buf[0..sample_len], 128);
    for (attrs) |item| try meta.setAttr(allocator, item.key, item.value);
    if (interrupted) try meta.setAttr(allocator, "partial", "true");

    const cache_fresh = cacheIsFreshForMutation(allocator, &p);

    var tmp_attr_name_buf: [64]u8 = undefined;
    const tmp_attr_name = std.fmt.bufPrint(&tmp_attr_name_buf, "{s}.attr", .{id}) catch return error.Overflow;
    const tmp_attr = try std.fs.path.join(allocator, &.{ p.tmp, tmp_attr_name });
    try writeMetaFile(allocator, tmp_attr, &meta);
    const final_data = try std.fs.path.join(allocator, &.{ p.data, id });
    const final_attr = try std.fs.path.join(allocator, &.{ p.attr, id });
    runtime.cwd().rename(tmp_data, runtime.cwd(), final_data, runtime.process_io) catch |err| switch (err) {
        error.FileNotFound => {
            try ensureStoreDirs(&p);
            try runtime.cwd().rename(tmp_data, runtime.cwd(), final_data, runtime.process_io);
        },
        else => return err,
    };
    runtime.cwd().rename(tmp_attr, runtime.cwd(), final_attr, runtime.process_io) catch |err| switch (err) {
        error.FileNotFound => {
            try ensureStoreDirs(&p);
            try runtime.cwd().rename(tmp_attr, runtime.cwd(), final_attr, runtime.process_io);
        },
        else => return err,
    };
    if (cache_fresh) {
        appendDeltaPut(allocator, &p, &meta) catch {
            invalidateCacheWithPaths(allocator, &p);
        };
    } else {
        invalidateCacheWithPaths(allocator, &p);
    }
    return .{ .id = id, .interrupted = interrupted };
}

pub fn catId(allocator: Allocator, id: []const u8, writer: anytype) !void {
    const s = try Store.open(allocator, .{});
    try s.catId(allocator, id, writer);
}

pub fn removeId(allocator: Allocator, id: []const u8) !void {
    try removeIds(allocator, &.{id});
}

pub fn removeIds(allocator: Allocator, ids: []const []const u8) !void {
    if (ids.len == 0) return;
    const p = try basePaths(allocator);
    const cache_fresh = cacheIsFreshForMutation(allocator, &p);

    var data_dir = runtime.cwd().openDir(runtime.process_io, p.data, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (data_dir) |*d| d.close(runtime.process_io);

    var attr_dir = runtime.cwd().openDir(runtime.process_io, p.attr, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (attr_dir) |*d| d.close(runtime.process_io);

    for (ids) |id| {
        if (data_dir) |d| d.deleteFile(runtime.process_io, id) catch |err| if (err != error.FileNotFound) return err;
        if (attr_dir) |d| d.deleteFile(runtime.process_io, id) catch |err| if (err != error.FileNotFound) return err;
    }

    if (cache_fresh) {
        appendDeltaDel(allocator, &p, ids) catch {
            invalidateCacheWithPaths(allocator, &p);
        };
    } else {
        invalidateCacheWithPaths(allocator, &p);
    }
}

pub fn visibleList(allocator: Allocator) !std.ArrayList(Meta) {
    const pocket = activePocket(allocator);
    const s = try Store.open(allocator, .{});
    return s.list(allocator, .{ .pocket = pocket });
}

fn listWithPaths(allocator: Allocator, p: *const Paths, pocket: ?[]const u8) !std.ArrayList(Meta) {
    return listWithPathsLimit(allocator, p, pocket, null);
}

fn listWithPathsLimit(allocator: Allocator, p: *const Paths, pocket: ?[]const u8, limit: ?usize) !std.ArrayList(Meta) {
    const cache_limit = if (pocket == null) limit else null;
    var items = readListCache(allocator, p, cache_limit) catch blk: {
        const rebuilt = try listAll(allocator, p);
        writeListCache(allocator, p, rebuilt.items) catch {};
        break :blk rebuilt;
    };
    if (pocket == null) return items;

    var kept: usize = 0;
    for (items.items) |*meta| {
        if (!visible(meta, pocket)) continue;
        items.items[kept] = meta.*;
        kept += 1;
    }
    items.items.len = kept;
    return items;
}

fn listAll(allocator: Allocator, p: *const Paths) !std.ArrayList(Meta) {
    var out: std.ArrayList(Meta) = .empty;
    var dir = runtime.cwd().openDir(runtime.process_io, p.attr, .{ .iterate = true }) catch |err| {
        if (err == error.FileNotFound) return out;
        return err;
    };
    defer dir.close(runtime.process_io);
    try out.ensureTotalCapacity(allocator, 64);
    var stack_buf: [4096]u8 = undefined;
    var it = dir.iterate();
    while (try it.next(runtime.process_io)) |entry| {
        if (entry.kind != .file) continue;
        const data = readSmallOrAlloc(allocator, dir, entry.name, &stack_buf) catch continue;
        const meta = parseAttrFile(allocator, data) catch continue;
        try out.append(allocator, meta);
    }
    std.mem.sort(Meta, out.items, {}, descMeta);
    return out;
}

fn readSmallOrAlloc(allocator: Allocator, dir: std.Io.Dir, name: []const u8, stack_buf: *[4096]u8) ![]u8 {
    var file = try dir.openFile(runtime.process_io, name, .{});
    defer file.close(runtime.process_io);
    var total: usize = 0;
    while (total < stack_buf.len) {
        const n = try runtime.fileRead(file, stack_buf[total..]);
        if (n == 0) return allocator.dupe(u8, stack_buf[0..total]);
        total += n;
    }
    var list: std.ArrayList(u8) = .empty;
    try list.appendSlice(allocator, stack_buf[0..total]);
    while (true) {
        if (list.items.len >= 16 * 1024 * 1024) return error.StreamTooLong;
        const n = try runtime.fileRead(file, stack_buf);
        if (n == 0) break;
        try list.appendSlice(allocator, stack_buf[0..n]);
    }
    return list.items;
}

fn listCachePath(allocator: Allocator, p: *const Paths) ![]u8 {
    return std.fs.path.join(allocator, &.{ p.cache, list_cache_name });
}

fn listDeltaPath(allocator: Allocator, p: *const Paths) ![]u8 {
    return std.fs.path.join(allocator, &.{ p.cache, list_delta_name });
}

fn cacheIsFreshForMutation(allocator: Allocator, p: *const Paths) bool {
    const cache_path = listCachePath(allocator, p) catch return false;
    const cache_stat = runtime.cwd().statFile(runtime.process_io, cache_path, .{}) catch return false;
    var newest_stat = cache_stat;
    if (listDeltaPath(allocator, p)) |delta_path| {
        if (runtime.cwd().statFile(runtime.process_io, delta_path, .{})) |delta_stat| {
            if (statNewerThan(delta_stat, newest_stat)) newest_stat = delta_stat;
        } else |_| {}
    } else |_| {}
    const attr_dir_stat = runtime.cwd().statFile(runtime.process_io, p.attr, .{}) catch |err| switch (err) {
        error.FileNotFound => return true,
        else => return false,
    };
    return !statNewerThan(attr_dir_stat, newest_stat);
}

fn appendDeltaBytes(allocator: Allocator, p: *const Paths, bytes: []const u8) !void {
    const delta_path = try listDeltaPath(allocator, p);
    var file = try runtime.cwd().createFile(runtime.process_io, delta_path, .{ .truncate = false });
    defer file.close(runtime.process_io);
    const st = try file.stat(runtime.process_io);
    try file.writePositionalAll(runtime.process_io, bytes, st.size);
}

fn appendDeltaPut(allocator: Allocator, p: *const Paths, meta: *const Meta) !void {
    var aw = std.Io.Writer.Allocating.init(allocator);
    const writer = &aw.writer;
    try writer.writeByte(list_delta_op_put);
    try writeCacheMeta(writer, meta);
    try appendDeltaBytes(allocator, p, aw.written());
}

fn appendDeltaDel(allocator: Allocator, p: *const Paths, ids: []const []const u8) !void {
    var aw = std.Io.Writer.Allocating.init(allocator);
    const writer = &aw.writer;
    for (ids) |id| {
        try writer.writeByte(list_delta_op_del);
        try writeCacheBytes(writer, id);
    }
    try appendDeltaBytes(allocator, p, aw.written());
}

fn readDeltaFile(allocator: Allocator, p: *const Paths, cache_stat: std.Io.File.Stat) !?struct { data: []u8, stat: std.Io.File.Stat } {
    const delta_path = try listDeltaPath(allocator, p);
    var file = runtime.cwd().openFile(runtime.process_io, delta_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(runtime.process_io);
    const delta_stat = try file.stat(runtime.process_io);
    if (statNewerThan(cache_stat, delta_stat)) {
        // Stale delta left behind from an earlier snapshot; ignore it.
        return null;
    }
    if (delta_stat.size == 0) return null;
    if (delta_stat.size > 16 * 1024 * 1024) return error.InvalidCache;
    const len: usize = @intCast(delta_stat.size);
    const data = try allocator.alloc(u8, len);
    var filled: usize = 0;
    while (filled < len) {
        const n = try runtime.fileRead(file, data[filled..]);
        if (n == 0) break;
        filled += n;
    }
    return .{ .data = data[0..filled], .stat = delta_stat };
}

fn replayDelta(allocator: Allocator, out: *std.ArrayList(Meta), delta_data: []u8) !usize {
    var reader = CacheReader{ .data = delta_data };
    var ops: usize = 0;
    while (reader.pos < reader.data.len) {
        const op = try reader.readU8();
        ops += 1;
        switch (op) {
            list_delta_op_put => {
                var meta = Meta.init();
                meta.id = try reader.readBytes();
                meta.ts = try reader.readBytes();
                meta.size = try reader.readI64();
                meta.preview = try reader.readBytes();
                const attr_count = try reader.readU32();
                if (attr_count > (reader.data.len - reader.pos) / 8) return error.InvalidCache;
                if (attr_count > 0) {
                    try meta.attrs.ensureTotalCapacityPrecise(allocator, attr_count);
                    var attr_i: u32 = 0;
                    while (attr_i < attr_count) : (attr_i += 1) {
                        meta.attrs.appendAssumeCapacity(.{
                            .key = try reader.readBytes(),
                            .value = try reader.readBytes(),
                        });
                    }
                }
                if (findMetaIndex(out.items, meta.id)) |idx| {
                    out.items[idx] = meta;
                } else {
                    const pos = insertPosDesc(out.items, meta.id);
                    try out.insert(allocator, pos, meta);
                }
            },
            list_delta_op_del => {
                const id = try reader.readBytes();
                if (findMetaIndex(out.items, id)) |idx| {
                    _ = out.orderedRemove(idx);
                }
            },
            else => return error.InvalidCache,
        }
    }
    return ops;
}

fn readListCache(allocator: Allocator, p: *const Paths, limit: ?usize) !std.ArrayList(Meta) {
    const path = try listCachePath(allocator, p);
    var file = try runtime.cwd().openFile(runtime.process_io, path, .{});
    defer file.close(runtime.process_io);
    const cache_stat = try file.stat(runtime.process_io);

    const delta = try readDeltaFile(allocator, p, cache_stat);
    const newest_stat = if (delta) |d| (if (statNewerThan(d.stat, cache_stat)) d.stat else cache_stat) else cache_stat;

    // Check directory freshness before reading or deserializing the cache.
    var attr_missing = false;
    if (runtime.cwd().statFile(runtime.process_io, p.attr, .{})) |attr_dir_stat| {
        if (statNewerThan(attr_dir_stat, newest_stat)) return error.StaleCache;
    } else |err| switch (err) {
        error.FileNotFound => attr_missing = true,
        else => |e| return e,
    }

    if (cache_stat.size > 64 * 1024 * 1024) return error.InvalidCache;
    const file_len: usize = @intCast(cache_stat.size);
    const data = try allocator.alloc(u8, file_len);
    var filled: usize = 0;
    while (filled < file_len) {
        const n = try runtime.fileRead(file, data[filled..]);
        if (n == 0) break;
        filled += n;
    }

    var reader = CacheReader{ .data = data[0..filled] };
    try reader.expect(list_cache_magic);
    const count = try reader.readU32();
    const total_attrs = try reader.readU32();
    if (attr_missing and count != 0 and delta == null) return error.StaleCache;
    // Even empty fields need three lengths, a size and an attribute count.
    if (count > (reader.data.len - reader.pos) / 24) return error.InvalidCache;
    if (total_attrs > (reader.data.len - reader.pos) / 8) return error.InvalidCache;

    // If a delta exists, load the full base snapshot so PUT/DEL ops apply accurately.
    const effective_limit: ?usize = if (delta != null) null else limit;
    const target_count: u32 = if (effective_limit) |lim| @intCast(@min(@as(usize, count), lim)) else count;

    var out: std.ArrayList(Meta) = .empty;
    try out.ensureTotalCapacityPrecise(allocator, target_count);

    // For full cache loads, allocate one flat []Attr backing slice instead of N per-entry allocations.
    const flat_attrs: ?[]Attr = if (effective_limit == null and total_attrs > 0)
        try allocator.alloc(Attr, total_attrs)
    else
        null;
    var attr_cursor: usize = 0;

    var i: u32 = 0;
    while (i < target_count) : (i += 1) {
        var meta = Meta.init();
        meta.id = try reader.readBytes();
        meta.ts = try reader.readBytes();
        meta.size = try reader.readI64();
        meta.preview = try reader.readBytes();
        const attr_count = try reader.readU32();
        if (attr_count > (reader.data.len - reader.pos) / 8) return error.InvalidCache;
        if (flat_attrs) |backing| {
            if (attr_cursor + attr_count > backing.len) return error.InvalidCache;
            const slice = backing[attr_cursor .. attr_cursor + attr_count];
            attr_cursor += attr_count;
            for (slice) |*slot| {
                slot.* = .{
                    .key = try reader.readBytes(),
                    .value = try reader.readBytes(),
                };
            }
            meta.attrs = .fromOwnedSlice(slice);
        } else if (attr_count > 0) {
            try meta.attrs.ensureTotalCapacityPrecise(allocator, attr_count);
            var attr_i: u32 = 0;
            while (attr_i < attr_count) : (attr_i += 1) {
                meta.attrs.appendAssumeCapacity(.{
                    .key = try reader.readBytes(),
                    .value = try reader.readBytes(),
                });
            }
        }
        out.appendAssumeCapacity(meta);
    }
    if (target_count == count and reader.pos != reader.data.len) return error.InvalidCache;

    if (delta) |d| {
        const ops = try replayDelta(allocator, &out, d.data);
        if (attr_missing and out.items.len != 0) return error.StaleCache;
        if (ops >= delta_compact_ops or d.data.len >= delta_compact_bytes) {
            writeListCache(allocator, p, out.items) catch {};
        }
        if (limit) |lim| {
            if (out.items.len > lim) out.items.len = lim;
        }
    }
    return out;
}

fn readListCacheIds(allocator: Allocator, p: *const Paths) ![]const []const u8 {
    const path = try listCachePath(allocator, p);
    var file = try runtime.cwd().openFile(runtime.process_io, path, .{});
    defer file.close(runtime.process_io);
    const cache_stat = try file.stat(runtime.process_io);

    // If a pending delta exists, replay via readListCache (which also handles compaction).
    if (try readDeltaFile(allocator, p, cache_stat) != null) {
        const items = try readListCache(allocator, p, null);
        const ids = try allocator.alloc([]const u8, items.items.len);
        for (items.items, 0..) |meta, idx| ids[idx] = meta.id;
        return ids;
    }

    var attr_missing = false;
    if (runtime.cwd().statFile(runtime.process_io, p.attr, .{})) |attr_dir_stat| {
        if (statNewerThan(attr_dir_stat, cache_stat)) return error.StaleCache;
    } else |err| switch (err) {
        error.FileNotFound => attr_missing = true,
        else => |e| return e,
    }

    if (cache_stat.size > 64 * 1024 * 1024) return error.InvalidCache;
    const file_len: usize = @intCast(cache_stat.size);
    const data = try allocator.alloc(u8, file_len);
    var filled: usize = 0;
    while (filled < file_len) {
        const n = try runtime.fileRead(file, data[filled..]);
        if (n == 0) break;
        filled += n;
    }

    var reader = CacheReader{ .data = data[0..filled] };
    try reader.expect(list_cache_magic);
    const count = try reader.readU32();
    _ = try reader.readU32(); // total_attrs
    if (attr_missing and count != 0) return error.StaleCache;
    if (count > (reader.data.len - reader.pos) / 24) return error.InvalidCache;

    const ids = try allocator.alloc([]const u8, count);
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        ids[i] = try reader.readBytes(); // id
        try reader.skipBytes(); // ts
        try reader.skip(8); // size
        try reader.skipBytes(); // preview
        const attr_count = try reader.readU32();
        if (attr_count > (reader.data.len - reader.pos) / 8) return error.InvalidCache;
        var attr_i: u32 = 0;
        while (attr_i < attr_count) : (attr_i += 1) {
            try reader.skipBytes(); // key
            try reader.skipBytes(); // value
        }
    }
    if (reader.pos != reader.data.len) return error.InvalidCache;
    return ids;
}

fn statNewerThan(a: std.Io.File.Stat, b: std.Io.File.Stat) bool {
    return a.mtime.nanoseconds > b.mtime.nanoseconds or a.ctime.nanoseconds > b.ctime.nanoseconds;
}

fn writeListCache(allocator: Allocator, p: *const Paths, items: []const Meta) !void {
    var ulid_buf: [26]u8 = undefined;
    fillUlidFromNs(&ulid_buf, format.nowNs());
    var tmp_name_buf: [64]u8 = undefined;
    const tmp_name = std.fmt.bufPrint(&tmp_name_buf, "{s}.{s}.tmp", .{ list_cache_name, ulid_buf[0..] }) catch return error.Overflow;
    const tmp_path = try std.fs.path.join(allocator, &.{ p.tmp, tmp_name });
    const cache_path = try listCachePath(allocator, p);

    var file = runtime.cwd().createFile(runtime.process_io, tmp_path, .{}) catch |err| switch (err) {
        error.FileNotFound => blk: {
            try runtime.cwd().createDirPath(runtime.process_io, p.tmp);
            try runtime.cwd().createDirPath(runtime.process_io, p.cache);
            break :blk try runtime.cwd().createFile(runtime.process_io, tmp_path, .{});
        },
        else => return err,
    };
    var file_open = true;
    errdefer {
        if (file_open) file.close(runtime.process_io);
        runtime.cwd().deleteFile(runtime.process_io, tmp_path) catch {};
    }
    var total_attrs: usize = 0;
    for (items) |*meta| total_attrs += meta.attrs.items.len;

    var buffer: [16384]u8 = undefined;
    var output = file.writerStreaming(runtime.process_io, &buffer);
    const writer = &output.interface;
    try writer.writeAll(list_cache_magic);
    try writeCacheU32(writer, @intCast(items.len));
    try writeCacheU32(writer, @intCast(total_attrs));
    for (items) |*meta| {
        try writeCacheMeta(writer, meta);
    }
    try output.flush();
    file.close(runtime.process_io);
    file_open = false;
    runtime.cwd().rename(tmp_path, runtime.cwd(), cache_path, runtime.process_io) catch |err| switch (err) {
        error.FileNotFound => {
            try runtime.cwd().createDirPath(runtime.process_io, p.cache);
            try runtime.cwd().rename(tmp_path, runtime.cwd(), cache_path, runtime.process_io);
        },
        else => return err,
    };
    if (listDeltaPath(allocator, p)) |delta_path| {
        runtime.cwd().deleteFile(runtime.process_io, delta_path) catch {};
    } else |_| {}
}

fn writeCacheMeta(writer: anytype, meta: *const Meta) !void {
    try writeCacheBytes(writer, meta.id);
    try writeCacheBytes(writer, meta.ts);
    try writeCacheI64(writer, meta.size);
    try writeCacheBytes(writer, meta.preview);
    try writeCacheU32(writer, @intCast(meta.attrs.items.len));
    for (meta.attrs.items) |attr| {
        try writeCacheBytes(writer, attr.key);
        try writeCacheBytes(writer, attr.value);
    }
}

const CacheReader = struct {
    data: []u8,
    pos: usize = 0,

    fn expect(self: *CacheReader, expected: []const u8) !void {
        if (self.data.len < expected.len or !std.mem.eql(u8, self.data[0..expected.len], expected)) return error.InvalidCache;
        self.pos = expected.len;
    }

    fn readU8(self: *CacheReader) !u8 {
        if (self.pos + 1 > self.data.len) return error.InvalidCache;
        const value = self.data[self.pos];
        self.pos += 1;
        return value;
    }

    fn readU32(self: *CacheReader) !u32 {
        if (self.pos + 4 > self.data.len) return error.InvalidCache;
        const value = std.mem.readInt(u32, self.data[self.pos..][0..4], .little);
        self.pos += 4;
        return value;
    }

    fn readI64(self: *CacheReader) !i64 {
        if (self.pos + 8 > self.data.len) return error.InvalidCache;
        const value = std.mem.readInt(i64, self.data[self.pos..][0..8], .little);
        self.pos += 8;
        return value;
    }

    fn readBytes(self: *CacheReader) ![]u8 {
        const len = try self.readU32();
        if (self.pos + len > self.data.len) return error.InvalidCache;
        const bytes = self.data[self.pos .. self.pos + len];
        self.pos += len;
        return bytes;
    }

    fn skip(self: *CacheReader, len: usize) !void {
        if (self.pos + len > self.data.len) return error.InvalidCache;
        self.pos += len;
    }

    fn skipBytes(self: *CacheReader) !void {
        const len = try self.readU32();
        try self.skip(len);
    }
};

fn writeCacheU32(writer: anytype, value: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, value, .little);
    try writer.writeAll(&buf);
}

fn writeCacheI64(writer: anytype, value: i64) !void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(i64, &buf, value, .little);
    try writer.writeAll(&buf);
}

fn writeCacheBytes(writer: anytype, value: []const u8) !void {
    try writeCacheU32(writer, @intCast(value.len));
    try writer.writeAll(value);
}

pub fn resolve(allocator: Allocator, input: []const u8) ![]u8 {
    const s = try Store.open(allocator, .{});
    return s.resolve(allocator, input, .{ .pocket = activePocket(allocator) });
}

pub fn resolveInItemsIndex(allocator: Allocator, items: []const Meta, input: []const u8) !usize {
    const raw = std.mem.trim(u8, input, " \t\r\n");
    if (raw.len == 0) {
        if (items.len == 0) return error.StashEmpty;
        return 0;
    }
    if (raw[0] == '@') {
        const n = try std.fmt.parseInt(usize, raw[1..], 10);
        if (n == 0) return error.InvalidRef;
        if (n > items.len) return error.NotFound;
        return n - 1;
    }
    if (allDigits(raw)) {
        const n = try std.fmt.parseInt(usize, raw, 10);
        if (n == 0) return error.InvalidRef;
        if (n > items.len) return error.NotFound;
        return n - 1;
    }
    const lower = try asciiLower(allocator, raw);
    if (lower.len < types.min_id_len) return error.IdTooShort;

    // 1. O(log N) exact match on descending-sorted items.
    if (findMetaIndex(items, lower)) |idx| return idx;

    // 2. O(log N) prefix match: items starting with `lower` sit immediately before insertPosDesc(items, lower).
    const pos = insertPosDesc(items, lower);
    if (pos > 0 and std.mem.startsWith(u8, items[pos - 1].id, lower)) {
        if (pos >= 2 and std.mem.startsWith(u8, items[pos - 2].id, lower)) return error.AmbiguousId;
        return pos - 1;
    }

    // 3. Fallback suffix match (e.g. 8-char short IDs).
    var suffix: ?usize = null;
    for (items, 0..) |item, idx| {
        if (std.mem.endsWith(u8, item.id, lower)) {
            if (suffix != null) return error.AmbiguousId;
            suffix = idx;
        }
    }
    if (suffix) |idx| return idx;
    return error.NotFound;
}

fn resolveInItems(allocator: Allocator, items: []const Meta, input: []const u8) ![]u8 {
    return items[try resolveInItemsIndex(allocator, items, input)].id;
}

fn resolveMetaWithListOptions(allocator: Allocator, s: *const Store, input: []const u8, options: ListOptions) !Meta {
    const raw = std.mem.trim(u8, input, " \t\r\n");
    if (raw.len == 0) {
        const items = try listWithPathsLimit(allocator, &s.paths, options.pocket, 1);
        if (items.items.len == 0) return error.StashEmpty;
        return items.items[0];
    }
    if (raw[0] == '@' or allDigits(raw)) {
        const digits = if (raw[0] == '@') raw[1..] else raw;
        const n = try std.fmt.parseInt(usize, digits, 10);
        if (n == 0) return error.InvalidRef;
        const items = try listWithPathsLimit(allocator, &s.paths, options.pocket, n);
        if (n > items.items.len) return error.NotFound;
        return items.items[n - 1];
    }
    const items = try s.list(allocator, options);
    const idx = try resolveInItemsIndex(allocator, items.items, raw);
    return items.items[idx];
}

fn resolveWithListOptions(allocator: Allocator, s: *const Store, input: []const u8, options: ListOptions) ![]u8 {
    return (try resolveMetaWithListOptions(allocator, s, input, options)).id;
}

pub fn getMeta(allocator: Allocator, id: []const u8) !Meta {
    const s = try Store.open(allocator, .{});
    return s.getMeta(allocator, id);
}

pub fn writeMeta(allocator: Allocator, id: []const u8, meta: *const Meta) !void {
    const s = try Store.open(allocator, .{});
    try s.writeMeta(allocator, id, meta);
}

fn writeMetaFile(allocator: Allocator, path: []const u8, meta: *const Meta) !void {
    var file = try runtime.cwd().createFile(runtime.process_io, path, .{});
    defer file.close(runtime.process_io);
    var buffer: [4096]u8 = undefined;
    var output = file.writerStreaming(runtime.process_io, &buffer);
    try writeMetaLines(allocator, &output.interface, meta);
    try output.flush();
}

fn writeMetaLines(allocator: Allocator, writer: anytype, meta: *const Meta) !void {
    try writeAttrLine(allocator, writer, "id", meta.id);
    try writeAttrLine(allocator, writer, "ts", meta.ts);
    // Use a stack buffer for the size line; i64 is at most 20 digits + "size=\n" = 27 bytes
    var size_buf: [32]u8 = undefined;
    const size_line = std.fmt.bufPrint(&size_buf, "size={}\n", .{meta.size}) catch return error.Overflow;
    try writer.writeAll(size_line);
    if (std.mem.trim(u8, meta.preview, " \t\r\n").len > 0) try writeAttrLine(allocator, writer, "preview", meta.preview);
    for (meta.attrs.items) |item| try writeAttrLine(allocator, writer, item.key, item.value);
}

fn writeAttrLine(allocator: Allocator, writer: anytype, key: []const u8, value: []const u8) !void {
    _ = allocator;
    try writeEscapedAttr(writer, key);
    try writer.writeByte('=');
    try writeEscapedAttr(writer, value);
    try writer.writeByte('\n');
}

fn parseAttrFile(allocator: Allocator, input: []u8) !Meta {
    var meta = Meta.init();
    var lines = std.mem.splitScalar(u8, input, '\n');
    var needs_sort = false;
    while (lines.next()) |raw_line| {
        // The iterator borrows our mutable file buffer. Decoding only shortens a field.
        const line = @constCast(std.mem.trim(u8, raw_line, " \t\r\n"));
        if (line.len == 0) continue;
        const pos = splitAttrLine(line) orelse return error.InvalidAttr;
        const key = try unescapeAttr(line[0..pos]);
        const value = try unescapeAttr(line[pos + 1 ..]);
        if (std.mem.eql(u8, key, "id")) {
            meta.id = value;
        } else if (std.mem.eql(u8, key, "ts")) {
            meta.ts = value;
        } else if (std.mem.eql(u8, key, "size")) {
            meta.size = try std.fmt.parseInt(i64, value, 10);
        } else if (std.mem.eql(u8, key, "preview")) {
            meta.preview = value;
        } else {
            var replaced = false;
            for (meta.attrs.items) |*existing| {
                if (std.mem.eql(u8, existing.key, key)) {
                    existing.value = value;
                    replaced = true;
                    break;
                }
            }
            if (!replaced) {
                if (meta.attrs.items.len > 0 and std.mem.lessThan(u8, key, meta.attrs.items[meta.attrs.items.len - 1].key)) {
                    needs_sort = true;
                }
                try meta.attrs.append(allocator, .{ .key = key, .value = value });
            }
        }
    }
    if (needs_sort) types.sortAttrs(meta.attrs.items);
    return meta;
}

fn splitAttrLine(line: []const u8) ?usize {
    var escaped = false;
    for (line, 0..) |b, idx| {
        if (b == '\\') escaped = !escaped else if (b == '=' and !escaped) return idx else escaped = false;
    }
    return null;
}

fn writeEscapedAttr(writer: anytype, value: []const u8) !void {
    var start: usize = 0;
    for (value, 0..) |b, i| {
        const esc: ?[]const u8 = switch (b) {
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            '=' => "\\=",
            else => null,
        };
        if (esc) |s| {
            if (i > start) try writer.writeAll(value[start..i]);
            try writer.writeAll(s);
            start = i + 1;
        }
    }
    if (start < value.len) try writer.writeAll(value[start..]);
}

fn unescapeAttr(input: []u8) ![]u8 {
    var i = std.mem.indexOfScalar(u8, input, '\\') orelse return input;
    var written = i;
    while (i < input.len) : (i += 1) {
        if (input[i] != '\\') {
            input[written] = input[i];
            written += 1;
            continue;
        }
        i += 1;
        if (i >= input.len) return error.InvalidAttr;
        input[written] = switch (input[i]) {
            '\\' => '\\',
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            '=' => '=',
            else => return error.InvalidAttr,
        };
        written += 1;
    }
    return input[0..written];
}

fn fillUlidFromNs(out: *[26]u8, ns: i128) void {
    var bytes: [16]u8 = undefined;
    const millis: u64 = @intCast(@divFloor(ns, std.time.ns_per_ms));
    for (0..6) |i| bytes[i] = @intCast((millis >> @intCast(8 * (5 - i))) & 0xff);
    runtime.process_io.randomSecure(bytes[6..]) catch runtime.process_io.random(bytes[6..]);
    var value: u128 = 0;
    for (bytes) |b| value = (value << 8) | b;
    const alphabet = "0123456789abcdefghjkmnpqrstvwxyz";
    var i: usize = 26;
    while (i > 0) {
        i -= 1;
        out[i] = alphabet[@intCast(value & 0x1f)];
        value >>= 5;
    }
}

fn newUlidFromNs(allocator: Allocator, ns: i128) ![]u8 {
    const out = try allocator.alloc(u8, 26);
    fillUlidFromNs(out[0..26], ns);
    return out;
}

fn timestampFromNs(allocator: Allocator, ns: i128) ![]u8 {
    const secs = @divFloor(ns, std.time.ns_per_s);
    const nanos = @mod(ns, std.time.ns_per_s);
    const dt = format.civilFromUnix(@intCast(secs));
    return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>9}Z", .{
        @as(u32, @intCast(dt.year)),
        dt.month,
        dt.day,
        dt.hour,
        dt.min,
        dt.sec,
        @as(u32, @intCast(nanos)),
    });
}

fn buildPreview(allocator: Allocator, buf: []const u8, limit: usize) ![]u8 {
    var stack_out: [512]u8 = undefined;
    var out_len: usize = 0;
    if (std.unicode.Utf8View.init(buf)) |decoded| {
        var it = decoded.iterator();
        var count: usize = 0;
        var last_space = false;
        while (it.nextCodepoint()) |cp| {
            if (count >= limit) break;
            if (cp == '\n' or cp == '\r' or cp == '\t') {
                if (!last_space and out_len < stack_out.len) {
                    stack_out[out_len] = ' ';
                    out_len += 1;
                }
                last_space = true;
            } else if (cp < 32 or cp == 127) {
                if (out_len < stack_out.len) {
                    stack_out[out_len] = '.';
                    out_len += 1;
                }
                last_space = false;
            } else {
                var tmp: [4]u8 = undefined;
                const n = try std.unicode.utf8Encode(cp, &tmp);
                if (out_len + n <= stack_out.len) {
                    @memcpy(stack_out[out_len .. out_len + n], tmp[0..n]);
                    out_len += n;
                }
                last_space = false;
            }
            count += 1;
        }
    } else |_| {
        var count: usize = 0;
        var last_space = false;
        for (buf) |b| {
            if (count >= limit) break;
            const ch: u8 = switch (b) {
                '\n', '\r', '\t' => ' ',
                0...8, 11, 12, 14...31, 127...255 => '.',
                else => b,
            };
            if (last_space and ch == ' ') continue;
            if (out_len < stack_out.len) {
                stack_out[out_len] = ch;
                out_len += 1;
            }
            last_space = ch == ' ';
            count += 1;
        }
    }
    return allocator.dupe(u8, std.mem.trim(u8, stack_out[0..out_len], " \t\r\n"));
}

fn findMetaIndex(items: []const Meta, id: []const u8) ?usize {
    var lo: usize = 0;
    var hi: usize = items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, items[mid].id, id)) {
            .eq => return mid,
            .gt => lo = mid + 1, // descending order
            .lt => hi = mid,
        }
    }
    return null;
}

fn insertPosDesc(items: []const Meta, id: []const u8) usize {
    var lo: usize = 0;
    var hi: usize = items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (std.mem.lessThan(u8, id, items[mid].id)) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

fn asciiLower(allocator: Allocator, value: []const u8) ![]u8 {
    const out = try allocator.dupe(u8, value);
    for (out) |*b| b.* = std.ascii.toLower(b.*);
    return out;
}

fn allDigits(value: []const u8) bool {
    if (value.len == 0) return false;
    for (value) |b| if (!std.ascii.isDigit(b)) return false;
    return true;
}

fn descMeta(_: void, a: Meta, b: Meta) bool {
    return std.mem.lessThan(u8, b.id, a.id);
}

const testing = std.testing;

test "splitAttrLine finds the unescaped equals sign" {
    try testing.expectEqual(@as(?usize, 3), splitAttrLine("key=value"));
    try testing.expectEqual(@as(?usize, null), splitAttrLine("novalue"));
}

test "writeEscapedAttr and unescapeAttr round-trip special characters" {
    const allocator = testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);
    const writer = struct {
        list: *std.ArrayList(u8),
        alloc: std.mem.Allocator,
        pub fn writeAll(self: @This(), data: []const u8) !void {
            try self.list.appendSlice(self.alloc, data);
        }
        pub fn writeByte(self: @This(), b: u8) !void {
            try self.list.append(self.alloc, b);
        }
    }{ .list = &buf, .alloc = allocator };
    const original = "a=b\\c\nd\te";
    try writeEscapedAttr(writer, original);
    const round_tripped = try unescapeAttr(buf.items);
    try testing.expectEqualStrings(original, round_tripped);
}

test "allDigits rejects empty and non-numeric input" {
    try testing.expect(allDigits("12345"));
    try testing.expect(!allDigits(""));
    try testing.expect(!allDigits("12a45"));
}

test "resolveInItemsIndex handles exact, prefix, ambiguous, and suffix lookups" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var id0 = "01zzzz00000000000000000aaa".*;
    var id1 = "01abcd99999999999999999bbb".*;
    var id2 = "01abcd11111111111111111ccc".*;
    var id3 = "01000000000000000000000ddd".*;
    var m0 = Meta.init();
    m0.id = &id0;
    var m1 = Meta.init();
    m1.id = &id1;
    var m2 = Meta.init();
    m2.id = &id2;
    var m3 = Meta.init();
    m3.id = &id3;
    const items = [_]Meta{ m0, m1, m2, m3 };

    try testing.expectEqual(@as(usize, 1), try resolveInItemsIndex(alloc, &items, "01abcd99999999999999999bbb"));
    try testing.expectEqual(@as(usize, 0), try resolveInItemsIndex(alloc, &items, "01zzzz"));
    try testing.expectEqual(@as(usize, 1), try resolveInItemsIndex(alloc, &items, "01abcd9"));
    try testing.expectError(error.AmbiguousId, resolveInItemsIndex(alloc, &items, "01abcd"));
    try testing.expectEqual(@as(usize, 2), try resolveInItemsIndex(alloc, &items, "11111ccc"));
    try testing.expectError(error.NotFound, resolveInItemsIndex(alloc, &items, "999999"));
}

test "replayDelta applies PUT insert, PUT update, and DEL in order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var out: std.ArrayList(Meta) = .empty;
    var base_id = "01b00000000000000000000000".*;
    var base = Meta.init();
    base.id = &base_id;
    base.size = 10;
    try out.append(alloc, base);

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;
    // PUT newer entry
    var new_id = "01c00000000000000000000000".*;
    var newer = Meta.init();
    newer.id = &new_id;
    newer.size = 20;
    try w.writeByte(list_delta_op_put);
    try writeCacheMeta(w, &newer);
    // PUT update existing entry
    base.size = 99;
    try w.writeByte(list_delta_op_put);
    try writeCacheMeta(w, &base);
    // DEL newer entry
    try w.writeByte(list_delta_op_del);
    try writeCacheBytes(w, &new_id);

    const ops = try replayDelta(alloc, &out, aw.written());
    try testing.expectEqual(@as(usize, 3), ops);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqualStrings("01b00000000000000000000000", out.items[0].id);
    try testing.expectEqual(@as(i64, 99), out.items[0].size);
}
