const std = @import("std");
const build_options = @import("build_options");
const stash = @import("stash");
const zooi = @import("zooi");

const Allocator = std.mem.Allocator;
const Store = stash.store.Store;
const Meta = stash.types.Meta;
const version = build_options.version;

const max_reader_bytes: usize = 4 * 1024 * 1024;
const max_events_per_frame: usize = 64;

pub const panic = std.debug.FullPanic(struct {
    fn f(msg: []const u8, first_trace_addr: ?usize) noreturn {
        zooi.restore();
        std.debug.defaultPanic(msg, first_trace_addr);
    }
}.f);

pub const KindFilter = enum {
    context,
    transcript,
    all,

    pub fn next(self: KindFilter) KindFilter {
        return switch (self) {
            .context => .transcript,
            .transcript => .all,
            .all => .context,
        };
    }

    pub fn label(self: KindFilter) []const u8 {
        return switch (self) {
            .context => "context",
            .transcript => "transcript",
            .all => "all",
        };
    }
};

pub const StatusFilter = enum {
    all,
    parked,
    reference,
    abandoned,

    pub fn next(self: StatusFilter) StatusFilter {
        return switch (self) {
            .all => .parked,
            .parked => .reference,
            .reference => .abandoned,
            .abandoned => .all,
        };
    }

    pub fn label(self: StatusFilter) []const u8 {
        return switch (self) {
            .all => "all",
            .parked => "parked",
            .reference => "reference",
            .abandoned => "abandoned",
        };
    }
};

pub const Mode = enum {
    list,
    search,
    reader,
    confirm_delete,
    pick_status,
};

pub const Entry = struct {
    id: []u8,
    ts: []u8,
    age: []u8,
    pocket: []u8,
    kind: []u8,
    status: []u8,
    name: []u8,
    agent: []u8,
    preview: []u8,
    size: i64,

    pub fn shortId(self: *const Entry) []const u8 {
        return stash.types.shortIdSlice(self.id);
    }

    pub fn displayName(self: *const Entry) []const u8 {
        if (self.name.len > 0) return self.name;
        if (self.preview.len > 0) return self.preview;
        return self.shortId();
    }

    pub fn deinit(self: *Entry, gpa: Allocator) void {
        gpa.free(self.id);
        gpa.free(self.ts);
        gpa.free(self.age);
        gpa.free(self.pocket);
        gpa.free(self.kind);
        gpa.free(self.status);
        gpa.free(self.name);
        gpa.free(self.agent);
        gpa.free(self.preview);
    }
};

pub const WrappedLine = struct {
    start: usize,
    end: usize,
    replacement: bool = false,
};

pub const Action = union(enum) {
    none,
    quit,
    print_short_id: []const u8,
    open_reader: usize,
    delete_entry: usize,
    set_status: struct {
        item_idx: usize,
        status: []const u8,
    },
};

pub const Model = struct {
    gpa: Allocator,
    store_dir: []u8,
    items: std.ArrayList(Entry) = .empty,
    pockets: std.ArrayList([]u8) = .empty,
    filtered: std.ArrayList(usize) = .empty,

    kind_filter: KindFilter = .all,
    status_filter: StatusFilter = .all,
    /// null means all pockets; otherwise index into `pockets`.
    pocket_index: ?usize = null,
    query: std.ArrayList(u8) = .empty,

    list_view: zooi.Viewport = .{},
    mode: Mode = .list,
    return_mode: Mode = .list,

    // Reader state
    reader_item_idx: ?usize = null,
    reader_body: []u8 = &.{},
    reader_truncated: bool = false,
    reader_lines: std.ArrayList(WrappedLine) = .empty,
    reader_wrap_cols: u16 = 0,
    reader_offset: usize = 0,

    // Transient status message shown in footer
    status_msg: ?[]u8 = null,
    status_is_error: bool = false,

    pub fn init(gpa: Allocator, store_dir: []const u8) !Model {
        return .{
            .gpa = gpa,
            .store_dir = try gpa.dupe(u8, store_dir),
        };
    }

    pub fn deinit(self: *Model) void {
        for (self.items.items) |*entry| entry.deinit(self.gpa);
        self.items.deinit(self.gpa);
        for (self.pockets.items) |p| self.gpa.free(p);
        self.pockets.deinit(self.gpa);
        self.filtered.deinit(self.gpa);
        self.query.deinit(self.gpa);
        self.clearReader();
        self.reader_lines.deinit(self.gpa);
        if (self.status_msg) |m| self.gpa.free(m);
        self.gpa.free(self.store_dir);
    }

    pub fn clearReader(self: *Model) void {
        if (self.reader_body.len > 0) {
            self.gpa.free(self.reader_body);
            self.reader_body = &.{};
        }
        self.reader_truncated = false;
        self.reader_lines.clearRetainingCapacity();
        self.reader_wrap_cols = 0;
        self.reader_offset = 0;
        self.reader_item_idx = null;
    }

    pub fn setStatusMessage(self: *Model, is_error: bool, comptime fmt: []const u8, args: anytype) void {
        if (self.status_msg) |m| self.gpa.free(m);
        self.status_msg = std.fmt.allocPrint(self.gpa, fmt, args) catch null;
        self.status_is_error = is_error;
    }

    pub fn clearStatusMessage(self: *Model) void {
        if (self.status_msg) |m| {
            self.gpa.free(m);
            self.status_msg = null;
        }
        self.status_is_error = false;
    }

    pub fn activePocketName(self: *const Model) ?[]const u8 {
        const idx = self.pocket_index orelse return null;
        if (idx >= self.pockets.items.len) return null;
        return self.pockets.items[idx];
    }

    pub fn selectedItemIndex(self: *const Model) ?usize {
        if (self.mode == .reader or (self.return_mode == .reader and (self.mode == .confirm_delete or self.mode == .pick_status))) {
            return self.reader_item_idx;
        }
        if (self.filtered.items.len == 0) return null;
        if (self.list_view.cursor >= self.filtered.items.len) return null;
        return self.filtered.items[self.list_view.cursor];
    }

    pub fn selectedEntry(self: *const Model) ?*const Entry {
        const idx = self.selectedItemIndex() orelse return null;
        if (idx >= self.items.items.len) return null;
        return &self.items.items[idx];
    }

    pub fn rebuildPockets(self: *Model, preferred_pocket: ?[]const u8) !void {
        const current_name: ?[]u8 = if (self.activePocketName()) |name|
            try self.gpa.dupe(u8, name)
        else
            null;
        defer if (current_name) |n| self.gpa.free(n);

        for (self.pockets.items) |p| self.gpa.free(p);
        self.pockets.clearRetainingCapacity();

        for (self.items.items) |*entry| {
            if (entry.pocket.len == 0) continue;
            var found = false;
            for (self.pockets.items) |existing| {
                if (std.mem.eql(u8, existing, entry.pocket)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try self.pockets.append(self.gpa, try self.gpa.dupe(u8, entry.pocket));
            }
        }

        std.mem.sort([]u8, self.pockets.items, preferred_pocket, struct {
            fn less(pref: ?[]const u8, a: []u8, b: []u8) bool {
                if (pref) |p| {
                    const a_pref = std.mem.eql(u8, a, p);
                    const b_pref = std.mem.eql(u8, b, p);
                    if (a_pref != b_pref) return a_pref;
                }
                return std.mem.lessThan(u8, a, b);
            }
        }.less);

        if (current_name) |name| {
            self.pocket_index = null;
            for (self.pockets.items, 0..) |p, idx| {
                if (std.mem.eql(u8, p, name)) {
                    self.pocket_index = idx;
                    break;
                }
            }
        }
    }

    pub fn selectPocketByName(self: *Model, name: []const u8) void {
        for (self.pockets.items, 0..) |p, idx| {
            if (std.mem.eql(u8, p, name)) {
                self.pocket_index = idx;
                return;
            }
        }
        self.pocket_index = null;
    }

    pub fn applyFilters(self: *Model, visible_rows: usize) !void {
        const prev_id: ?[]u8 = if (self.filtered.items.len > 0 and self.list_view.cursor < self.filtered.items.len)
            try self.gpa.dupe(u8, self.items.items[self.filtered.items[self.list_view.cursor]].id)
        else
            null;
        defer if (prev_id) |id| self.gpa.free(id);

        self.filtered.clearRetainingCapacity();
        const pocket_filter = self.activePocketName();

        for (self.items.items, 0..) |*entry, idx| {
            if (pocket_filter) |pf| {
                if (!std.mem.eql(u8, entry.pocket, pf)) continue;
            }
            switch (self.kind_filter) {
                .all => {},
                .context => if (!std.mem.eql(u8, entry.kind, "context")) continue,
                .transcript => if (!std.mem.eql(u8, entry.kind, "transcript")) continue,
            }
            switch (self.status_filter) {
                .all => {},
                .parked => if (!std.mem.eql(u8, entry.status, "parked")) continue,
                .reference => if (!std.mem.eql(u8, entry.status, "reference")) continue,
                .abandoned => if (!std.mem.eql(u8, entry.status, "abandoned")) continue,
            }
            if (self.query.items.len > 0 and !entryMatchesQuery(entry, self.query.items)) {
                continue;
            }
            try self.filtered.append(self.gpa, idx);
        }

        if (prev_id) |id| {
            for (self.filtered.items, 0..) |item_idx, filtered_pos| {
                if (std.mem.eql(u8, self.items.items[item_idx].id, id)) {
                    self.list_view.setCursor(filtered_pos, self.filtered.items.len, visible_rows);
                    return;
                }
            }
        }
        self.list_view.normalize(self.filtered.items.len, visible_rows);
    }

    pub fn setReaderContent(self: *Model, item_idx: usize, body: []u8, truncated: bool, cols: u16) !void {
        self.clearReader();
        self.reader_item_idx = item_idx;
        self.reader_body = body;
        self.reader_truncated = truncated;
        self.reader_offset = 0;
        self.mode = .reader;
        self.return_mode = .list;
        try self.ensureReaderWrapped(cols);
    }

    pub fn ensureReaderWrapped(self: *Model, cols: u16) !void {
        const wrap_cols: u16 = if (cols > 2) cols - 2 else 1;
        if (self.reader_wrap_cols == wrap_cols and (self.reader_lines.items.len > 0 or self.reader_body.len == 0)) {
            return;
        }
        self.reader_lines.clearRetainingCapacity();
        self.reader_wrap_cols = wrap_cols;

        if (self.reader_body.len == 0) {
            self.reader_offset = 0;
            return;
        }

        var iter = try zooi.wrap.iterator(self.reader_body, wrap_cols, .word);
        while (iter.next()) |frag| {
            try self.reader_lines.append(self.gpa, .{
                .start = frag.start,
                .end = frag.end,
                .replacement = frag.kind == .replacement,
            });
        }
        if (self.reader_offset >= self.reader_lines.items.len and self.reader_lines.items.len > 0) {
            self.reader_offset = self.reader_lines.items.len - 1;
        }
    }

    pub fn updateEntryStatus(self: *Model, item_idx: usize, new_status: []const u8, visible_rows: usize) !void {
        if (item_idx >= self.items.items.len) return;
        const duped = try self.gpa.dupe(u8, new_status);
        self.gpa.free(self.items.items[item_idx].status);
        self.items.items[item_idx].status = duped;
        try self.applyFilters(visible_rows);
    }

    pub fn removeEntryAt(self: *Model, item_idx: usize, preferred_pocket: ?[]const u8, visible_rows: usize) !void {
        if (item_idx >= self.items.items.len) return;
        var removed = self.items.orderedRemove(item_idx);
        removed.deinit(self.gpa);
        if (self.reader_item_idx) |ridx| {
            if (ridx == item_idx) {
                self.clearReader();
                self.mode = .list;
                self.return_mode = .list;
            } else if (ridx > item_idx) {
                self.reader_item_idx = ridx - 1;
            }
        }
        try self.rebuildPockets(preferred_pocket);
        try self.applyFilters(visible_rows);
    }
};

pub fn listVisibleRows(size: zooi.Size) usize {
    // Row 0: header, Row 1: divider, Row 2: col header, Row rows-2: divider, Row rows-1: footer
    if (size.rows <= 5) return 0;
    return size.rows - 5;
}

pub fn readerVisibleRows(size: zooi.Size) usize {
    // Row 0: title, Row 1: meta, Row 2: divider, Row rows-2: divider, Row rows-1: footer
    if (size.rows <= 5) return 0;
    return size.rows - 5;
}

pub fn update(model: *Model, event: zooi.Event, size: zooi.Size) !Action {
    switch (event) {
        .resize => |new_size| {
            model.list_view.normalize(model.filtered.items.len, listVisibleRows(new_size));
            if (model.mode == .reader) {
                try model.ensureReaderWrapped(new_size.cols);
            }
            return .none;
        },
        .key => |key| {
            if (key == .ctrl_c) return .quit;

            switch (model.mode) {
                .list => return handleListKey(model, key, size),
                .search => return handleSearchKey(model, key, size),
                .reader => return handleReaderKey(model, key, size),
                .confirm_delete => return handleConfirmDeleteKey(model, key),
                .pick_status => return handlePickStatusKey(model, key),
            }
        },
    }
}

fn handleListKey(model: *Model, key: zooi.Key, size: zooi.Size) !Action {
    model.clearStatusMessage();
    const visible = listVisibleRows(size);
    const count = model.filtered.items.len;
    const page_step: isize = @intCast(@max(@as(usize, 1), visible));

    switch (key) {
        .up => model.list_view.move(-1, count, visible),
        .down => model.list_view.move(1, count, visible),
        .page_up => model.list_view.move(-page_step, count, visible),
        .page_down => model.list_view.move(page_step, count, visible),
        .home => model.list_view.setCursor(0, count, visible),
        .end => if (count > 0) model.list_view.setCursor(count - 1, count, visible),
        .enter, .right => {
            if (model.selectedItemIndex()) |idx| {
                return .{ .open_reader = idx };
            }
        },
        .escape => {
            if (model.query.items.len > 0) {
                model.query.clearRetainingCapacity();
                try model.applyFilters(visible);
            }
        },
        .character => |c| switch (c) {
            'q' => return .quit,
            'j' => model.list_view.move(1, count, visible),
            'k' => model.list_view.move(-1, count, visible),
            'g' => model.list_view.setCursor(0, count, visible),
            'G' => if (count > 0) model.list_view.setCursor(count - 1, count, visible),
            '/' => {
                model.mode = .search;
            },
            'p' => {
                if (model.pockets.items.len > 0) {
                    if (model.pocket_index) |idx| {
                        if (idx + 1 < model.pockets.items.len) {
                            model.pocket_index = idx + 1;
                        } else {
                            model.pocket_index = null;
                        }
                    } else {
                        model.pocket_index = 0;
                    }
                    try model.applyFilters(visible);
                }
            },
            't' => {
                model.kind_filter = model.kind_filter.next();
                try model.applyFilters(visible);
            },
            'f' => {
                model.status_filter = model.status_filter.next();
                try model.applyFilters(visible);
            },
            's' => {
                if (model.selectedItemIndex() != null) {
                    model.return_mode = .list;
                    model.mode = .pick_status;
                }
            },
            'd' => {
                if (model.selectedItemIndex() != null) {
                    model.return_mode = .list;
                    model.mode = .confirm_delete;
                }
            },
            'c' => {
                if (model.selectedEntry()) |entry| {
                    return .{ .print_short_id = entry.shortId() };
                }
            },
            else => {},
        },
        else => {},
    }
    return .none;
}

fn handleSearchKey(model: *Model, key: zooi.Key, size: zooi.Size) !Action {
    const visible = listVisibleRows(size);
    switch (key) {
        .enter => {
            model.mode = .list;
        },
        .escape => {
            model.query.clearRetainingCapacity();
            try model.applyFilters(visible);
            model.mode = .list;
        },
        .backspace => {
            popLastUtf8Codepoint(&model.query);
            try model.applyFilters(visible);
        },
        .character => |c| {
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(c, &buf) catch return .none;
            try model.query.appendSlice(model.gpa, buf[0..len]);
            try model.applyFilters(visible);
        },
        else => {},
    }
    return .none;
}

fn handleReaderKey(model: *Model, key: zooi.Key, size: zooi.Size) !Action {
    model.clearStatusMessage();
    const visible = readerVisibleRows(size);
    const total = model.reader_lines.items.len;
    const max_offset = if (total > visible) total - visible else 0;
    const page_step = @max(@as(usize, 1), visible);

    switch (key) {
        .escape, .backspace, .left => {
            model.clearReader();
            model.mode = .list;
        },
        .up => model.reader_offset -|= 1,
        .down => model.reader_offset = @min(model.reader_offset + 1, max_offset),
        .page_up => model.reader_offset -|= page_step,
        .page_down => model.reader_offset = @min(model.reader_offset + page_step, max_offset),
        .home => model.reader_offset = 0,
        .end => model.reader_offset = max_offset,
        .character => |c| switch (c) {
            'q' => {
                model.clearReader();
                model.mode = .list;
            },
            'j' => model.reader_offset = @min(model.reader_offset + 1, max_offset),
            'k' => model.reader_offset -|= 1,
            'g' => model.reader_offset = 0,
            'G' => model.reader_offset = max_offset,
            's' => {
                if (model.reader_item_idx != null) {
                    model.return_mode = .reader;
                    model.mode = .pick_status;
                }
            },
            'd' => {
                if (model.reader_item_idx != null) {
                    model.return_mode = .reader;
                    model.mode = .confirm_delete;
                }
            },
            'c' => {
                if (model.selectedEntry()) |entry| {
                    return .{ .print_short_id = entry.shortId() };
                }
            },
            else => {},
        },
        else => {},
    }
    return .none;
}

fn handleConfirmDeleteKey(model: *Model, key: zooi.Key) !Action {
    switch (key) {
        .character => |c| {
            if (c == 'y' or c == 'Y') {
                const idx = model.selectedItemIndex();
                model.mode = model.return_mode;
                if (idx) |item_idx| {
                    return .{ .delete_entry = item_idx };
                }
                return .none;
            }
            model.mode = model.return_mode;
        },
        else => {
            model.mode = model.return_mode;
        },
    }
    return .none;
}

fn handlePickStatusKey(model: *Model, key: zooi.Key) !Action {
    const new_status: ?[]const u8 = switch (key) {
        .character => |c| switch (c) {
            'p', 'P' => "parked",
            'r', 'R' => "reference",
            'a', 'A' => "abandoned",
            else => null,
        },
        else => null,
    };

    const idx = model.selectedItemIndex();
    model.mode = model.return_mode;
    if (new_status) |st| {
        if (idx) |item_idx| {
            return .{ .set_status = .{ .item_idx = item_idx, .status = st } };
        }
    }
    return .none;
}

pub fn render(screen: *zooi.Screen, model: *const Model) void {
    screen.begin();
    const size = screen.size;
    if (size.rows == 0 or size.cols == 0) return;

    if (size.rows < 6 or size.cols < 24) {
        screen.move(0, 0);
        screen.writeStyled("Terminal too small", .{ .dim = true });
        return;
    }

    const in_reader = model.mode == .reader or
        (model.return_mode == .reader and (model.mode == .confirm_delete or model.mode == .pick_status));

    if (in_reader) {
        renderReader(screen, model);
    } else {
        renderList(screen, model);
    }

    drawHorizontalRule(screen, size.rows - 2, size.cols);
    renderFooter(screen, model);
}

fn renderList(screen: *zooi.Screen, model: *const Model) void {
    const size = screen.size;

    // Row 0: Header bar
    screen.move(0, 0);
    screen.writeStyled(" stash-context", .{ .bold = true });

    var badge_buf: [128]u8 = undefined;
    const pocket_label = model.activePocketName() orelse "all";
    const pocket_str = std.fmt.bufPrint(&badge_buf, "  pocket:{s}", .{pocket_label}) catch "";
    screen.writeStyled(pocket_str, if (model.pocket_index != null) .{ .fg = .{ .ansi = 6 }, .bold = true } else .{ .dim = true });

    var kind_buf: [64]u8 = undefined;
    const kind_str = std.fmt.bufPrint(&kind_buf, "  kind:{s}", .{model.kind_filter.label()}) catch "";
    screen.writeStyled(kind_str, if (model.kind_filter != .all) .{ .fg = .{ .ansi = 3 } } else .{ .dim = true });

    if (model.status_filter != .all) {
        var st_buf: [64]u8 = undefined;
        const st_str = std.fmt.bufPrint(&st_buf, "  status:{s}", .{model.status_filter.label()}) catch "";
        screen.writeStyled(st_str, .{ .fg = .{ .ansi = 5 } });
    }

    if (model.query.items.len > 0) {
        screen.writeStyled("  /", .{ .fg = .{ .ansi = 2 }, .bold = true });
        screen.writeStyled(model.query.items, .{ .fg = .{ .ansi = 2 } });
    }

    // Right-aligned item count and total size
    var total_bytes: i64 = 0;
    for (model.items.items) |*entry| total_bytes += entry.size;
    var filtered_bytes: i64 = 0;
    for (model.filtered.items) |idx| filtered_bytes += model.items.items[idx].size;

    var total_size_buf: [16]u8 = undefined;
    var filtered_size_buf: [16]u8 = undefined;
    const total_size_str = formatHumanSize(&total_size_buf, total_bytes);
    const filtered_size_str = formatHumanSize(&filtered_size_buf, filtered_bytes);

    var count_buf: [96]u8 = undefined;
    const count_str = if (model.filtered.items.len == model.items.items.len)
        std.fmt.bufPrint(&count_buf, "{d} items · {s} ", .{ model.items.items.len, total_size_str }) catch ""
    else
        std.fmt.bufPrint(&count_buf, "{d}/{d} items · {s}/{s} ", .{
            model.filtered.items.len,
            model.items.items.len,
            filtered_size_str,
            total_size_str,
        }) catch "";
    const count_w = zooi.displayWidth(count_str);
    if (count_w < size.cols) {
        screen.move(0, @intCast(size.cols - count_w));
        screen.writeStyled(count_str, .{ .dim = true });
    }

    // Row 1: Rule
    drawHorizontalRule(screen, 1, size.cols);

    // Compute responsive column widths
    const show_size = size.cols >= 50;
    const show_pocket = model.pocket_index == null and size.cols >= 66;
    const show_agent = size.cols >= 82;
    const id_w: usize = 8;
    const age_w: usize = 5;
    const size_w: usize = if (show_size) 6 else 0;
    const pocket_w: usize = if (show_pocket) 12 else 0;
    const status_w: usize = 9;
    const agent_w: usize = if (show_agent) 10 else 0;

    // Row 2: Column headers
    screen.move(2, 0);
    const hdr_style: zooi.Style = .{ .dim = true, .bold = true };
    screen.writeStyled("   ", hdr_style);
    writePadded(screen, "ID", id_w, hdr_style);
    screen.writeStyled("  ", hdr_style);
    writePadded(screen, "AGE", age_w, hdr_style);
    if (show_size) {
        screen.writeStyled("  ", hdr_style);
        writeRightAligned(screen, "SIZE", size_w, hdr_style);
    }
    if (show_pocket) {
        screen.writeStyled("  ", hdr_style);
        writePadded(screen, "POCKET", pocket_w, hdr_style);
    }
    screen.writeStyled("  ", hdr_style);
    writePadded(screen, "STATUS", status_w, hdr_style);
    screen.writeStyled("  ", hdr_style);

    var fixed_cols: usize = 3 + id_w + 2 + age_w + 2 + status_w + 2;
    if (show_size) fixed_cols += 2 + size_w;
    if (show_pocket) fixed_cols += 2 + pocket_w;
    if (show_agent) fixed_cols += 2 + agent_w + 1;
    const name_w: usize = if (size.cols > fixed_cols + 4) size.cols - fixed_cols else 8;

    writePadded(screen, "NAME", name_w, hdr_style);
    if (show_agent) {
        screen.writeStyled("  ", hdr_style);
        writePadded(screen, "AGENT", agent_w, hdr_style);
    }

    // Rows 3 .. size.rows - 3: List items
    const visible = listVisibleRows(size);
    if (model.filtered.items.len == 0) {
        if (visible > 0) {
            screen.move(4, 3);
            if (model.items.items.len == 0) {
                screen.writeStyled("No stashed items found.", .{ .dim = true });
            } else {
                screen.writeStyled("No items match the current filters.", .{ .dim = true });
            }
        }
        return;
    }

    const range = model.list_view.visibleRange(model.filtered.items.len, visible);
    var row: u16 = 3;
    for (range.start..range.end) |filtered_pos| {
        const entry = &model.items.items[model.filtered.items[filtered_pos]];
        const selected = filtered_pos == model.list_view.cursor;
        const base_style: zooi.Style = if (selected) .{ .reverse = true } else .{};
        const status_style = styleForStatus(entry.status, selected);
        const dim_style: zooi.Style = if (selected) .{ .reverse = true } else .{ .dim = true };

        screen.move(row, 0);
        if (selected) {
            screen.writeStyled(" > ", .{ .reverse = true, .bold = true });
        } else {
            screen.writeStyled("   ", .{});
        }
        writePadded(screen, entry.shortId(), id_w, if (selected) .{ .reverse = true, .bold = true } else .{ .fg = .{ .ansi = 3 } });
        screen.writeStyled("  ", base_style);
        writePadded(screen, entry.age, age_w, dim_style);
        if (show_size) {
            var entry_size_buf: [16]u8 = undefined;
            const entry_size_str = formatHumanSize(&entry_size_buf, entry.size);
            screen.writeStyled("  ", base_style);
            writeRightAligned(screen, entry_size_str, size_w, dim_style);
        }
        if (show_pocket) {
            screen.writeStyled("  ", base_style);
            writePadded(screen, if (entry.pocket.len > 0) entry.pocket else "-", pocket_w, base_style);
        }
        screen.writeStyled("  ", base_style);
        const st_label = if (entry.status.len > 0) entry.status else entry.kind;
        writePadded(screen, if (st_label.len > 0) st_label else "-", status_w, status_style);
        screen.writeStyled("  ", base_style);
        writePadded(screen, entry.displayName(), name_w, base_style);
        if (show_agent) {
            screen.writeStyled("  ", base_style);
            writePadded(screen, if (entry.agent.len > 0) entry.agent else "-", agent_w, dim_style);
        }
        if (selected) {
            screen.fillToEndOfLine(base_style);
        }
        row += 1;
    }
}

fn renderReader(screen: *zooi.Screen, model: *const Model) void {
    const size = screen.size;
    const entry = model.selectedEntry() orelse return;

    // Row 0: Title bar
    screen.move(0, 0);
    screen.writeStyled(" ", .{});
    screen.writeStyled(entry.shortId(), .{ .fg = .{ .ansi = 3 }, .bold = true });
    screen.writeStyled(" · ", .{ .dim = true });
    screen.writeStyled(entry.displayName(), .{ .bold = true });

    const visible = readerVisibleRows(size);
    const total = model.reader_lines.items.len;
    var pos_buf: [64]u8 = undefined;
    const pos_str = if (total == 0)
        "empty "
    else
        std.fmt.bufPrint(&pos_buf, "L{d}-{d}/{d} ", .{
            model.reader_offset + 1,
            @min(model.reader_offset + visible, total),
            total,
        }) catch "";
    const pos_w = zooi.displayWidth(pos_str);
    if (pos_w < size.cols) {
        screen.move(0, @intCast(size.cols - pos_w));
        screen.writeStyled(pos_str, .{ .dim = true });
    }

    // Row 1: Metadata strip
    screen.move(1, 0);
    var entry_size_buf: [16]u8 = undefined;
    const entry_size_str = formatHumanSize(&entry_size_buf, entry.size);
    var meta_buf: [256]u8 = undefined;
    const meta_str = std.fmt.bufPrint(&meta_buf, " pocket:{s}  kind:{s}  status:{s}  size:{s}  agent:{s}  saved:{s}", .{
        if (entry.pocket.len > 0) entry.pocket else "-",
        if (entry.kind.len > 0) entry.kind else "-",
        if (entry.status.len > 0) entry.status else "-",
        entry_size_str,
        if (entry.agent.len > 0) entry.agent else "-",
        if (entry.ts.len > 0) entry.ts else "-",
    }) catch "";
    screen.writeStyled(meta_str, .{ .dim = true });

    // Row 2: Rule
    drawHorizontalRule(screen, 2, size.cols);

    // Rows 3 .. size.rows - 3: Wrapped body
    if (total == 0) {
        if (visible > 0) {
            screen.move(3, 1);
            screen.writeStyled("(empty entry)", .{ .dim = true });
        }
        return;
    }

    const end = @min(model.reader_offset + visible, total);
    var row: u16 = 3;
    for (model.reader_offset..end) |line_idx| {
        const line = model.reader_lines.items[line_idx];
        screen.move(row, 1);
        if (line.replacement) {
            screen.writeStyled("?", .{});
        } else {
            const slice = model.reader_body[line.start..line.end];
            if (std.mem.startsWith(u8, slice, "#")) {
                screen.writeStyled(slice, .{ .bold = true, .fg = .{ .ansi = 6 } });
            } else {
                screen.writeStyled(slice, .{});
            }
        }
        row += 1;
    }

    if (model.reader_truncated and end == total and row < size.rows - 2) {
        screen.move(row, 1);
        screen.writeStyled("[truncated at 4 MiB]", .{ .dim = true, .italic = true });
    }
}

const KeyHint = struct {
    key: []const u8,
    label: []const u8,
};

const list_hints = [_]KeyHint{
    .{ .key = "↑↓", .label = "move" },
    .{ .key = "Enter/→", .label = "read" },
    .{ .key = "/", .label = "search" },
    .{ .key = "p", .label = "pocket" },
    .{ .key = "t", .label = "kind" },
    .{ .key = "f", .label = "filter" },
    .{ .key = "s", .label = "status" },
    .{ .key = "d", .label = "delete" },
    .{ .key = "c", .label = "print id" },
    .{ .key = "q", .label = "quit" },
};

const reader_hints = [_]KeyHint{
    .{ .key = "↑↓", .label = "scroll" },
    .{ .key = "PgUp/Dn", .label = "page" },
    .{ .key = "g/G", .label = "top/end" },
    .{ .key = "s", .label = "status" },
    .{ .key = "d", .label = "delete" },
    .{ .key = "c", .label = "print id" },
    .{ .key = "Esc/←", .label = "back" },
};

fn drawHintBar(screen: *zooi.Screen, row: u16, cols: u16, hints: []const KeyHint) void {
    const key_style: zooi.Style = .{ .fg = .{ .ansi = 6 }, .bold = true };
    const label_style: zooi.Style = .{ .dim = true };

    screen.move(row, 0);
    screen.writeStyled(" ", .{});
    var used: usize = 1;

    for (hints, 0..) |hint, idx| {
        const sep_w: usize = if (idx == 0) 0 else 2;
        const item_w = sep_w + zooi.displayWidth(hint.key) + 1 + zooi.displayWidth(hint.label);
        if (used + item_w > cols) break;

        if (idx > 0) screen.writeStyled("  ", .{});
        screen.writeStyled(hint.key, key_style);
        screen.writeStyled(" ", .{});
        screen.writeStyled(hint.label, label_style);
        used += item_w;
    }
}

fn renderFooter(screen: *zooi.Screen, model: *const Model) void {
    const size = screen.size;
    const footer_row = size.rows - 1;
    screen.move(footer_row, 0);

    switch (model.mode) {
        .search => {
            screen.writeStyled(" /", .{ .bold = true, .fg = .{ .ansi = 2 } });
            screen.writeStyled(model.query.items, .{});
            const query_end = 2 + zooi.displayWidth(model.query.items);
            const right_hint = "Enter apply  Esc clear ";
            const right_w = zooi.displayWidth(right_hint);
            if (query_end + 3 + right_w <= size.cols) {
                screen.move(footer_row, @intCast(size.cols - right_w));
                screen.writeStyled("Enter", .{ .fg = .{ .ansi = 6 }, .bold = true });
                screen.writeStyled(" apply  ", .{ .dim = true });
                screen.writeStyled("Esc", .{ .fg = .{ .ansi = 6 }, .bold = true });
                screen.writeStyled(" clear ", .{ .dim = true });
            }
            const cursor_col: u16 = @intCast(@min(query_end, size.cols - 1));
            screen.showCursor(footer_row, cursor_col);
        },
        .confirm_delete => {
            if (model.selectedEntry()) |entry| {
                screen.writeStyled(" Delete ", .{ .fg = .{ .ansi = 1 }, .bold = true });
                screen.writeStyled(entry.shortId(), .{ .fg = .{ .ansi = 3 }, .bold = true });
                var name_buf: [128]u8 = undefined;
                const name_part = std.fmt.bufPrint(&name_buf, " ({s})?  ", .{entry.displayName()}) catch "?  ";
                screen.writeStyled(name_part, .{});
                screen.writeStyled("y", .{ .fg = .{ .ansi = 1 }, .bold = true });
                screen.writeStyled(" yes  ", .{ .dim = true });
                screen.writeStyled("n", .{ .fg = .{ .ansi = 6 }, .bold = true });
                screen.writeStyled(" no", .{ .dim = true });
            }
        },
        .pick_status => {
            if (model.selectedEntry()) |entry| {
                screen.writeStyled(" Status ", .{ .bold = true });
                screen.writeStyled(entry.shortId(), .{ .fg = .{ .ansi = 3 }, .bold = true });
                screen.writeStyled(":  ", .{ .dim = true });
                screen.writeStyled("p", .{ .fg = .{ .ansi = 3 }, .bold = true });
                screen.writeStyled(" parked  ", .{ .dim = true });
                screen.writeStyled("r", .{ .fg = .{ .ansi = 6 }, .bold = true });
                screen.writeStyled(" reference  ", .{ .dim = true });
                screen.writeStyled("a", .{ .bold = true });
                screen.writeStyled(" abandoned  ", .{ .dim = true });
                screen.writeStyled("Esc", .{ .fg = .{ .ansi = 6 }, .bold = true });
                screen.writeStyled(" cancel", .{ .dim = true });
            }
        },
        .list => {
            if (model.status_msg) |msg| {
                screen.writeStyled(" ", .{});
                screen.writeStyled(msg, if (model.status_is_error) .{ .fg = .{ .ansi = 1 }, .bold = true } else .{ .fg = .{ .ansi = 2 } });
            } else {
                drawHintBar(screen, footer_row, size.cols, &list_hints);
            }
        },
        .reader => {
            if (model.status_msg) |msg| {
                screen.writeStyled(" ", .{});
                screen.writeStyled(msg, if (model.status_is_error) .{ .fg = .{ .ansi = 1 }, .bold = true } else .{ .fg = .{ .ansi = 2 } });
            } else {
                drawHintBar(screen, footer_row, size.cols, &reader_hints);
            }
        },
    }
}

fn styleForStatus(status: []const u8, selected: bool) zooi.Style {
    if (selected) return .{ .reverse = true, .bold = true };
    if (std.mem.eql(u8, status, "parked")) return .{ .fg = .{ .ansi = 3 } };
    if (std.mem.eql(u8, status, "reference")) return .{ .fg = .{ .ansi = 6 } };
    if (std.mem.eql(u8, status, "abandoned")) return .{ .dim = true };
    return .{};
}

fn drawHorizontalRule(screen: *zooi.Screen, row: u16, cols: u16) void {
    screen.move(row, 0);
    const style: zooi.Style = .{ .dim = true };
    var c: u16 = 0;
    while (c < cols) : (c += 1) {
        screen.writeStyled("─", style);
    }
}

fn writePadded(screen: *zooi.Screen, text: []const u8, width: usize, style: zooi.Style) void {
    if (width == 0) return;
    const text_w = zooi.displayWidth(text);
    if (text_w <= width) {
        screen.writeStyled(text, style);
        var pad = width - text_w;
        while (pad > 0) : (pad -= 1) {
            screen.writeStyled(" ", style);
        }
        return;
    }

    // Truncate cleanly with ellipsis when wider than column width.
    const target_w = if (width > 1) width - 1 else width;
    var iter = zooi.wrap.iterator(text, target_w, .cell) catch {
        screen.writeStyled(text[0..@min(text.len, width)], style);
        return;
    };
    var written_w: usize = 0;
    if (iter.next()) |frag| {
        if (frag.kind == .replacement) {
            screen.writeStyled("?", style);
            written_w = 1;
        } else {
            const slice = text[frag.start..frag.end];
            screen.writeStyled(slice, style);
            written_w = frag.columns;
        }
    }
    if (width > 1 and written_w < width) {
        screen.writeStyled("…", style);
        written_w += 1;
    }
    while (written_w < width) : (written_w += 1) {
        screen.writeStyled(" ", style);
    }
}

fn writeRightAligned(screen: *zooi.Screen, text: []const u8, width: usize, style: zooi.Style) void {
    if (width == 0) return;
    const text_w = zooi.displayWidth(text);
    if (text_w < width) {
        var pad = width - text_w;
        while (pad > 0) : (pad -= 1) {
            screen.writeStyled(" ", style);
        }
        screen.writeStyled(text, style);
        return;
    }
    writePadded(screen, text, width, style);
}

fn formatHumanSize(buf: []u8, n_in: i64) []const u8 {
    const n: u64 = if (n_in > 0) @intCast(n_in) else 0;
    if (n < 1024) return std.fmt.bufPrint(buf, "{d}B", .{n}) catch "";
    if (n < 1024 * 1024) return formatScaledSize(buf, n, 1024, 'K');
    if (n < 1024 * 1024 * 1024) return formatScaledSize(buf, n, 1024 * 1024, 'M');
    return formatScaledSize(buf, n, 1024 * 1024 * 1024, 'G');
}

fn formatScaledSize(buf: []u8, n: u64, unit: u64, suffix: u8) []const u8 {
    const tenths = (n * 10 + unit / 2) / unit;
    const whole = tenths / 10;
    const frac = tenths % 10;
    if (whole >= 10 or frac == 0) {
        return std.fmt.bufPrint(buf, "{d}{c}", .{ whole, suffix }) catch "";
    }
    return std.fmt.bufPrint(buf, "{d}.{d}{c}", .{ whole, frac, suffix }) catch "";
}

fn entryMatchesQuery(entry: *const Entry, query: []const u8) bool {
    const fields = [_][]const u8{
        entry.id,
        entry.name,
        entry.pocket,
        entry.kind,
        entry.status,
        entry.agent,
        entry.preview,
    };
    for (fields) |field| {
        if (field.len > 0 and stash.format.indexOfIgnoreCaseAscii(field, query) != null) {
            return true;
        }
    }
    return false;
}

fn popLastUtf8Codepoint(list: *std.ArrayList(u8)) void {
    if (list.items.len == 0) return;
    var i = list.items.len - 1;
    while (i > 0 and (list.items[i] & 0b1100_0000) == 0b1000_0000) {
        i -= 1;
    }
    list.items.len = i;
}

fn formatRelativeAge(allocator: Allocator, ts: []const u8, now_secs: i64) ![]u8 {
    const parsed = parseRfc3339Unix(ts) orelse {
        const d = stash.format.dateOnly(ts);
        return allocator.dupe(u8, if (d.len > 0) d else "-");
    };
    const diff = now_secs - parsed;
    if (diff < 60) return allocator.dupe(u8, "now");
    if (diff < 3600) return std.fmt.allocPrint(allocator, "{d}m", .{@divFloor(diff, 60)});
    if (diff < 86400) return std.fmt.allocPrint(allocator, "{d}h", .{@divFloor(diff, 3600)});
    const days = @divFloor(diff, 86400);
    if (days < 14) return std.fmt.allocPrint(allocator, "{d}d", .{days});
    if (days < 60) return std.fmt.allocPrint(allocator, "{d}w", .{@divFloor(days, 7)});
    if (days < 365) return std.fmt.allocPrint(allocator, "{d}mo", .{@divFloor(days, 30)});
    return std.fmt.allocPrint(allocator, "{d}y", .{@divFloor(days, 365)});
}

fn parseRfc3339Unix(ts: []const u8) ?i64 {
    if (ts.len < 19) return null;
    if (ts[4] != '-' or ts[7] != '-' or (ts[10] != 'T' and ts[10] != ' ') or ts[13] != ':' or ts[16] != ':') {
        return null;
    }
    const year = std.fmt.parseInt(i64, ts[0..4], 10) catch return null;
    const month = std.fmt.parseInt(u32, ts[5..7], 10) catch return null;
    const day = std.fmt.parseInt(u32, ts[8..10], 10) catch return null;
    const hour = std.fmt.parseInt(i64, ts[11..13], 10) catch return null;
    const min = std.fmt.parseInt(i64, ts[14..16], 10) catch return null;
    const sec = std.fmt.parseInt(i64, ts[17..19], 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;

    const days = daysFromCivil(year, month, day);
    return days * 86400 + hour * 3600 + min * 60 + sec;
}

fn daysFromCivil(y_in: i64, m: u32, d: u32) i64 {
    const y = y_in - @as(i64, if (m <= 2) 1 else 0);
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe: u64 = @intCast(y - era * 400);
    const mp: u64 = if (m > 2) m - 3 else m + 9;
    const doy: u64 = (153 * mp + 2) / 5 + d - 1;
    const doe: u64 = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + @as(i64, @intCast(doe)) - 719468;
}

fn resolveAgentStoreDir(allocator: Allocator, dir_override: ?[]const u8) ![]u8 {
    if (dir_override) |d| return allocator.dupe(u8, d);
    if (stash.runtime.env("STASH_AGENTS_DIR")) |d| {
        const trimmed = std.mem.trim(u8, d, " \t\r\n");
        if (trimmed.len > 0) return allocator.dupe(u8, trimmed);
    }
    const home = stash.runtime.env("HOME") orelse return error.MissingHome;
    return std.fs.path.join(allocator, &.{ home, ".local", "share", "stash-agents" });
}

fn detectGitPocket(allocator: Allocator) ?[]u8 {
    // Walk up from cwd looking for a `.git` entry; use that directory's basename.
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd_len = stash.runtime.cwd().realPath(stash.runtime.process_io, &path_buf) catch return null;
    var current: []const u8 = path_buf[0..cwd_len];

    while (true) {
        const git_path = std.fs.path.join(allocator, &.{ current, ".git" }) catch return null;
        defer allocator.free(git_path);
        if (stash.runtime.cwd().statFile(stash.runtime.process_io, git_path, .{})) |_| {
            const base = std.fs.path.basename(current);
            if (base.len > 0) return allocator.dupe(u8, base) catch null;
            return null;
        } else |_| {}

        const parent = std.fs.path.dirname(current) orelse return null;
        if (parent.len == current.len) return null;
        current = parent;
    }
}

fn loadEntries(model: *Model, store: *const Store, preferred_pocket: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(model.gpa);
    defer arena.deinit();
    const tmp = arena.allocator();

    const metas = store.list(tmp, .{}) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };

    const now_secs: i64 = @intCast(@divFloor(stash.format.nowNs(), std.time.ns_per_s));
    var has_context = false;

    for (metas.items) |*meta| {
        const kind = meta.attr("kind") orelse "";
        if (std.mem.eql(u8, kind, "context")) has_context = true;
        try model.items.append(model.gpa, .{
            .id = try model.gpa.dupe(u8, meta.id),
            .ts = try model.gpa.dupe(u8, meta.ts),
            .age = try formatRelativeAge(model.gpa, meta.ts, now_secs),
            .pocket = try model.gpa.dupe(u8, meta.attr("pocket") orelse ""),
            .kind = try model.gpa.dupe(u8, kind),
            .status = try model.gpa.dupe(u8, meta.attr("status") orelse ""),
            .name = try model.gpa.dupe(u8, meta.attr("name") orelse ""),
            .agent = try model.gpa.dupe(u8, meta.attr("agent") orelse ""),
            .preview = try model.gpa.dupe(u8, meta.preview),
            .size = meta.size,
        });
    }

    if (has_context) {
        model.kind_filter = .context;
    } else {
        model.kind_filter = .all;
    }
    try model.rebuildPockets(preferred_pocket);
}

fn readEntryBody(gpa: Allocator, store: *const Store, id: []const u8) !struct { body: []u8, truncated: bool } {
    const path = try store.dataPath(gpa, id);
    defer gpa.free(path);

    var file = try stash.runtime.cwd().openFile(stash.runtime.process_io, path, .{});
    defer file.close(stash.runtime.process_io);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    var buf: [65536]u8 = undefined;
    var truncated = false;
    while (true) {
        const remaining = max_reader_bytes - out.items.len;
        if (remaining == 0) {
            // Check if there is at least 1 more byte.
            const extra = try stash.runtime.fileRead(file, buf[0..1]);
            if (extra > 0) truncated = true;
            break;
        }
        const chunk_len = @min(buf.len, remaining);
        const n = try stash.runtime.fileRead(file, buf[0..chunk_len]);
        if (n == 0) break;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return .{ .body = try out.toOwnedSlice(gpa), .truncated = truncated };
}

fn usage() u8 {
    const stderr = stash.runtime.stderrWriter();
    stderr.writeAll(
        \\usage: stash-context-tui [options]
        \\
        \\options:
        \\  --dir <path>      Override agent stash directory (default: $STASH_AGENTS_DIR or ~/.local/share/stash-agents)
        \\  --pocket <name>   Start filtered to a specific pocket
        \\  --all             Start showing all kinds (context + transcript)
        \\  -h, --help        Show this help
        \\  -V, --version     Show version
        \\
    ) catch {};
    return 1;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    stash.runtime.process_env = init.minimal.environ;
    stash.runtime.process_io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var dir_override: ?[]const u8 = null;
    var pocket_override: ?[]const u8 = null;
    var show_all_kinds = false;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            _ = usage();
            return;
        }
        if (std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "--version")) {
            try stash.runtime.stdoutWriter().print("stash-context-tui {s}\n", .{version});
            return;
        }
        if (std.mem.eql(u8, arg, "--dir")) {
            if (i + 1 >= args.len) std.process.exit(usage());
            i += 1;
            dir_override = args[i];
            continue;
        }
        if (std.mem.eql(u8, arg, "--pocket")) {
            if (i + 1 >= args.len) std.process.exit(usage());
            i += 1;
            pocket_override = args[i];
            continue;
        }
        if (std.mem.eql(u8, arg, "--all")) {
            show_all_kinds = true;
            continue;
        }
        std.process.exit(usage());
    }

    const store_dir = resolveAgentStoreDir(gpa, dir_override) catch |err| {
        try stash.runtime.stderrWriter().print("error: cannot resolve agent stash directory: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    defer gpa.free(store_dir);

    const store = try Store.open(init.arena.allocator(), .{ .stash_dir = store_dir });
    const detected_pocket = detectGitPocket(gpa);
    defer if (detected_pocket) |p| gpa.free(p);

    var model = try Model.init(gpa, store_dir);
    defer model.deinit();

    try loadEntries(&model, &store, pocket_override orelse detected_pocket);
    if (show_all_kinds) model.kind_filter = .all;
    if (pocket_override) |p| model.selectPocketByName(p);

    var output_short_id: ?[]u8 = null;
    defer if (output_short_id) |id| gpa.free(id);

    {
        var ui = try zooi.Ui.init(gpa, .{});
        defer ui.deinit();

        try model.applyFilters(listVisibleRows(ui.size()));
        render(ui.screen(), &model);
        try ui.screen().present();

        var running = true;
        while (running) {
            const first = (try ui.nextEvent()) orelse break;
            var pending: ?zooi.Event = first;
            var handled: usize = 0;
            while (pending) |event| {
                const action = try update(&model, event, ui.size());
                switch (action) {
                    .none => {},
                    .quit => {
                        running = false;
                    },
                    .print_short_id => |short_id| {
                        output_short_id = try gpa.dupe(u8, short_id);
                        running = false;
                    },
                    .open_reader => |item_idx| {
                        if (item_idx < model.items.items.len) {
                            const id = model.items.items[item_idx].id;
                            if (readEntryBody(gpa, &store, id)) |res| {
                                try model.setReaderContent(item_idx, res.body, res.truncated, ui.size().cols);
                            } else |err| {
                                model.setStatusMessage(true, "Read failed: {s}", .{@errorName(err)});
                            }
                        }
                    },
                    .delete_entry => |item_idx| {
                        if (item_idx < model.items.items.len) {
                            const id = model.items.items[item_idx].id;
                            const short_id = try gpa.dupe(u8, model.items.items[item_idx].shortId());
                            defer gpa.free(short_id);

                            var op_arena = std.heap.ArenaAllocator.init(gpa);
                            defer op_arena.deinit();
                            if (store.removeId(op_arena.allocator(), id)) |_| {
                                try model.removeEntryAt(item_idx, detected_pocket, listVisibleRows(ui.size()));
                                model.setStatusMessage(false, "Deleted {s}", .{short_id});
                            } else |err| {
                                model.setStatusMessage(true, "Delete failed: {s}", .{@errorName(err)});
                            }
                        }
                    },
                    .set_status => |req| {
                        if (req.item_idx < model.items.items.len) {
                            const id = model.items.items[req.item_idx].id;
                            const short_id = model.items.items[req.item_idx].shortId();

                            var op_arena = std.heap.ArenaAllocator.init(gpa);
                            defer op_arena.deinit();
                            if (store.setAttr(op_arena.allocator(), id, "status", req.status)) |_| {
                                try model.updateEntryStatus(req.item_idx, req.status, listVisibleRows(ui.size()));
                                model.setStatusMessage(false, "{s} -> {s}", .{ short_id, req.status });
                            } else |err| {
                                model.setStatusMessage(true, "Status update failed: {s}", .{@errorName(err)});
                            }
                        }
                    },
                }

                handled += 1;
                if (!running or handled == max_events_per_frame) break;
                pending = try ui.pollEvent();
            }

            if (running) {
                if (model.mode == .reader) {
                    try model.ensureReaderWrapped(ui.size().cols);
                }
                render(ui.screen(), &model);
                try ui.screen().present();
            }
        }
    }

    if (output_short_id) |short_id| {
        try stash.runtime.stdoutWriter().print("{s}\n", .{short_id});
    }
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

fn makeTestEntry(
    gpa: Allocator,
    id: []const u8,
    pocket: []const u8,
    kind: []const u8,
    status: []const u8,
    name: []const u8,
    agent: []const u8,
) !Entry {
    return .{
        .id = try gpa.dupe(u8, id),
        .ts = try gpa.dupe(u8, "2026-12-28T20:00:00Z"),
        .age = try gpa.dupe(u8, "2h"),
        .pocket = try gpa.dupe(u8, pocket),
        .kind = try gpa.dupe(u8, kind),
        .status = try gpa.dupe(u8, status),
        .name = try gpa.dupe(u8, name),
        .agent = try gpa.dupe(u8, agent),
        .preview = try gpa.dupe(u8, name),
        .size = 128,
    };
}

fn makeTestModel(gpa: Allocator) !Model {
    var model = try Model.init(gpa, "/tmp/test-stash-agents");
    errdefer model.deinit();

    try model.items.append(gpa, try makeTestEntry(gpa, "01TEST000000000000WVE1PGSD", "stash", "context", "parked", "in-place-mutations", "claude"));
    try model.items.append(gpa, try makeTestEntry(gpa, "01TEST0000000000009K2M0X1A", "stash", "context", "reference", "ulid-prefix-index", "gemini"));
    try model.items.append(gpa, try makeTestEntry(gpa, "01TEST0000000000004F8C1P2Q", "zooi", "transcript", "", "session-log", "claude"));
    model.kind_filter = .context;
    try model.rebuildPockets("stash");
    try model.applyFilters(10);
    return model;
}

test "list navigation, filtering, and print short id" {
    const gpa = testing.allocator;
    var model = try makeTestModel(gpa);
    defer model.deinit();

    const size: zooi.Size = .{ .rows = 20, .cols = 90 };
    try testing.expectEqual(@as(usize, 2), model.filtered.items.len);

    // Move down to second item and press 'c' to print short ID
    _ = try update(&model, .{ .key = .down }, size);
    const open_act = try update(&model, .{ .key = .right }, size);
    switch (open_act) {
        .open_reader => |idx| try testing.expectEqual(@as(usize, 1), idx),
        else => return error.TestUnexpectedResult,
    }
    try model.setReaderContent(1, try gpa.dupe(u8, "body"), false, size.cols);
    try testing.expectEqual(Mode.reader, model.mode);
    _ = try update(&model, .{ .key = .left }, size);
    try testing.expectEqual(Mode.list, model.mode);

    const act = try update(&model, .{ .key = .{ .character = 'c' } }, size);
    switch (act) {
        .print_short_id => |sid| try testing.expectEqualStrings("9K2M0X1A", sid),
        else => return error.TestUnexpectedResult,
    }

    // Cycle kind filter: context -> transcript -> all
    _ = try update(&model, .{ .key = .{ .character = 't' } }, size);
    try testing.expectEqual(KindFilter.transcript, model.kind_filter);
    try testing.expectEqual(@as(usize, 1), model.filtered.items.len);

    _ = try update(&model, .{ .key = .{ .character = 't' } }, size);
    try testing.expectEqual(KindFilter.all, model.kind_filter);
    try testing.expectEqual(@as(usize, 3), model.filtered.items.len);
}

test "search filter matches and clears on escape" {
    const gpa = testing.allocator;
    var model = try makeTestModel(gpa);
    defer model.deinit();

    const size: zooi.Size = .{ .rows = 20, .cols = 90 };
    _ = try update(&model, .{ .key = .{ .character = '/' } }, size);
    try testing.expectEqual(Mode.search, model.mode);

    for ("ulid") |ch| {
        _ = try update(&model, .{ .key = .{ .character = ch } }, size);
    }
    try testing.expectEqual(@as(usize, 1), model.filtered.items.len);
    try testing.expectEqualStrings("ulid-prefix-index", model.selectedEntry().?.name);

    _ = try update(&model, .{ .key = .escape }, size);
    try testing.expectEqual(Mode.list, model.mode);
    try testing.expectEqual(@as(usize, 2), model.filtered.items.len);
}

test "delete confirmation and status picker actions" {
    const gpa = testing.allocator;
    var model = try makeTestModel(gpa);
    defer model.deinit();

    const size: zooi.Size = .{ .rows = 20, .cols = 90 };

    // Cancel delete with 'n'
    _ = try update(&model, .{ .key = .{ .character = 'd' } }, size);
    try testing.expectEqual(Mode.confirm_delete, model.mode);
    const cancel_act = try update(&model, .{ .key = .{ .character = 'n' } }, size);
    try testing.expectEqual(Action.none, cancel_act);
    try testing.expectEqual(Mode.list, model.mode);

    // Confirm delete with 'y'
    _ = try update(&model, .{ .key = .{ .character = 'd' } }, size);
    const del_act = try update(&model, .{ .key = .{ .character = 'y' } }, size);
    switch (del_act) {
        .delete_entry => |idx| try testing.expectEqual(@as(usize, 0), idx),
        else => return error.TestUnexpectedResult,
    }

    // Pick status -> reference
    _ = try update(&model, .{ .key = .{ .character = 's' } }, size);
    try testing.expectEqual(Mode.pick_status, model.mode);
    const st_act = try update(&model, .{ .key = .{ .character = 'r' } }, size);
    switch (st_act) {
        .set_status => |req| {
            try testing.expectEqual(@as(usize, 0), req.item_idx);
            try testing.expectEqualStrings("reference", req.status);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "render list and reader frames into zooi.Screen" {
    const gpa = testing.allocator;
    var model = try makeTestModel(gpa);
    defer model.deinit();

    const fd = try std.posix.openatZ(std.posix.AT.FDCWD, "/dev/null", .{ .ACCMODE = .WRONLY }, 0);
    defer _ = std.posix.system.close(fd);

    var screen = zooi.Screen.init(gpa, fd, .{ .rows = 12, .cols = 80 });
    defer screen.deinit();

    render(&screen, &model);
    try screen.present();

    // First row should start with " stash-context"
    const cell = zooi.testing.inspectCell(&screen, 0, 1).?;
    try testing.expectEqualStrings("s", cell.text);
    try testing.expect(cell.style.bold);

    // Selected row (row 3) should be reverse-highlighted; row 4 leading spaces must not inherit reverse
    const sel_cell = zooi.testing.inspectCell(&screen, 3, 1).?;
    try testing.expectEqualStrings(">", sel_cell.text);
    try testing.expect(sel_cell.style.reverse);
    const next_row_cell = zooi.testing.inspectCell(&screen, 4, 1).?;
    try testing.expect(!next_row_cell.style.reverse);

    // Switch to reader and render
    const body = try gpa.dupe(u8, "# Heading\nFirst line of body text.");
    try model.setReaderContent(0, body, false, 80);
    render(&screen, &model);
    try screen.present();

    const h_cell = zooi.testing.inspectCell(&screen, 3, 1).?;
    try testing.expectEqualStrings("#", h_cell.text);
    try testing.expect(h_cell.style.bold);
    const body_cell = zooi.testing.inspectCell(&screen, 4, 1).?;
    try testing.expectEqualStrings("F", body_cell.text);
    try testing.expect(!body_cell.style.bold);
}

test "formatRelativeAge handles timestamps" {
    const gpa = testing.allocator;
    const now = parseRfc3339Unix("2026-12-28T22:00:00Z").?;
    const a1 = try formatRelativeAge(gpa, "2026-12-28T20:00:00Z", now);
    defer gpa.free(a1);
    try testing.expectEqualStrings("2h", a1);

    const a2 = try formatRelativeAge(gpa, "2026-12-25T22:00:00Z", now);
    defer gpa.free(a2);
    try testing.expectEqualStrings("3d", a2);
}

test "formatHumanSize formats bytes, KiB, MiB, and GiB" {
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("0B", formatHumanSize(&buf, 0));
    try testing.expectEqualStrings("512B", formatHumanSize(&buf, 512));
    try testing.expectEqualStrings("1K", formatHumanSize(&buf, 1024));
    try testing.expectEqualStrings("1.5K", formatHumanSize(&buf, 1536));
    try testing.expectEqualStrings("12K", formatHumanSize(&buf, 12 * 1024 + 400));
    try testing.expectEqualStrings("2.5M", formatHumanSize(&buf, 2 * 1024 * 1024 + 512 * 1024));
    try testing.expectEqualStrings("1G", formatHumanSize(&buf, 1024 * 1024 * 1024));
}
