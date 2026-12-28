const std = @import("std");
const build_options = @import("build_options");
const stash = @import("stash");
const zooi = @import("zooi");

const Allocator = std.mem.Allocator;
const Store = stash.store.Store;
const version = build_options.version;

const max_reader_bytes: usize = 4 * 1024 * 1024;
const max_events_per_frame: usize = 64;
const split_min_cols: u16 = 100;
const max_editorial_width: u16 = 82;

pub const panic = std.debug.FullPanic(struct {
    fn f(msg: []const u8, first_trace_addr: ?usize) noreturn {
        zooi.restore();
        std.debug.defaultPanic(msg, first_trace_addr);
    }
}.f);

// Theme-safe ANSI 16 palette (adapts to light & dark terminal themes)
const Palette = struct {
    const accent: zooi.Style = .{ .fg = .{ .ansi = 6 }, .bold = true }; // cyan bold
    const accent_soft: zooi.Style = .{ .fg = .{ .ansi = 6 } };
    const id_style: zooi.Style = .{ .fg = .{ .ansi = 3 } }; // yellow/amber
    const id_selected: zooi.Style = .{ .fg = .{ .ansi = 3 }, .bold = true };
    const title_normal: zooi.Style = .{};
    const title_selected: zooi.Style = .{ .bold = true };
    const dim: zooi.Style = .{ .dim = true };
    const dim_italic: zooi.Style = .{ .dim = true, .italic = true };
    const rule: zooi.Style = .{ .dim = true };
    const success: zooi.Style = .{ .fg = .{ .ansi = 2 }, .bold = true };
    const err_style: zooi.Style = .{ .fg = .{ .ansi = 1 }, .bold = true };
    const query_style: zooi.Style = .{ .fg = .{ .ansi = 2 }, .bold = true };
    const h1: zooi.Style = .{ .fg = .{ .ansi = 6 }, .bold = true, .underline = true };
    const h2: zooi.Style = .{ .fg = .{ .ansi = 6 }, .bold = true };
    const h3: zooi.Style = .{ .bold = true };
    const code_block: zooi.Style = .{ .fg = .{ .ansi = 3 } };
    const code_inline: zooi.Style = .{ .fg = .{ .ansi = 3 } };
    const code_fence: zooi.Style = .{ .dim = true, .italic = true };
    const quote_text: zooi.Style = .{ .italic = true, .dim = true };
    const link_text: zooi.Style = .{ .fg = .{ .ansi = 6 }, .underline = true };
    const pill_active: zooi.Style = .{ .fg = .{ .ansi = 6 }, .bold = true };
    const pill_kind_ctx: zooi.Style = .{ .fg = .{ .ansi = 3 }, .bold = true };
    const pill_kind_tr: zooi.Style = .{ .fg = .{ .ansi = 5 }, .bold = true };
    const pill_status: zooi.Style = .{ .fg = .{ .ansi = 5 }, .bold = true };
};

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
    help,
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

pub const LineKind = enum {
    blank,
    paragraph,
    h1,
    h2,
    h3,
    bullet,
    bullet_cont,
    quote,
    code_fence,
    code,
    rule,
};

pub const MdLine = struct {
    start: usize,
    end: usize,
    kind: LineKind,
    indent: u8 = 0,
    replacement: bool = false,
};

pub const DocumentBuffer = struct {
    item_idx: ?usize = null,
    body: []u8 = &.{},
    truncated: bool = false,
    lines: std.ArrayList(MdLine) = .empty,
    wrap_cols: u16 = 0,

    pub fn deinit(self: *DocumentBuffer, gpa: Allocator) void {
        self.clear(gpa);
        self.lines.deinit(gpa);
    }

    pub fn clear(self: *DocumentBuffer, gpa: Allocator) void {
        if (self.body.len > 0) {
            gpa.free(self.body);
            self.body = &.{};
        }
        self.item_idx = null;
        self.truncated = false;
        self.lines.clearRetainingCapacity();
        self.wrap_cols = 0;
    }

    pub fn set(self: *DocumentBuffer, gpa: Allocator, item_idx: usize, body: []u8, truncated: bool, cols: u16) !void {
        self.clear(gpa);
        self.item_idx = item_idx;
        self.body = body;
        self.truncated = truncated;
        try self.ensureWrapped(gpa, cols);
    }

    pub fn ensureWrapped(self: *DocumentBuffer, gpa: Allocator, wrap_cols_in: u16) !void {
        const wrap_cols: u16 = @max(@as(u16, 8), wrap_cols_in);
        if (self.wrap_cols == wrap_cols and (self.lines.items.len > 0 or self.body.len == 0)) {
            return;
        }
        self.lines.clearRetainingCapacity();
        self.wrap_cols = wrap_cols;
        if (self.body.len == 0) return;

        try buildMarkdownLines(gpa, self.body, wrap_cols, &self.lines);
    }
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
    show_preview: bool = true,

    list_view: zooi.Viewport = .{},
    mode: Mode = .list,
    return_mode: Mode = .list,

    // Full-screen reader state
    reader: DocumentBuffer = .{},
    reader_offset: usize = 0,

    // Live split-preview cache (for wide terminals in list mode)
    preview: DocumentBuffer = .{},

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
        self.reader.deinit(self.gpa);
        self.preview.deinit(self.gpa);
        if (self.status_msg) |m| self.gpa.free(m);
        self.gpa.free(self.store_dir);
    }

    pub fn clearReader(self: *Model) void {
        self.reader.clear(self.gpa);
        self.reader_offset = 0;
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

    pub fn isInReader(self: *const Model) bool {
        return self.mode == .reader or
            (self.return_mode == .reader and (self.mode == .confirm_delete or self.mode == .pick_status or self.mode == .help));
    }

    pub fn selectedItemIndex(self: *const Model) ?usize {
        if (self.isInReader()) {
            return self.reader.item_idx;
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

    pub fn applyFilters(self: *Model, visible_items: usize) !void {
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
                    self.list_view.setCursor(filtered_pos, self.filtered.items.len, visible_items);
                    return;
                }
            }
        }
        self.list_view.normalize(self.filtered.items.len, visible_items);
    }

    pub fn setReaderContent(self: *Model, item_idx: usize, body: []u8, truncated: bool, cols: u16) !void {
        const wrap_cols = readerContentWidth(cols);
        try self.reader.set(self.gpa, item_idx, body, truncated, wrap_cols);
        self.reader_offset = 0;
        self.mode = .reader;
        self.return_mode = .list;
    }

    pub fn ensureReaderWrapped(self: *Model, cols: u16) !void {
        try self.reader.ensureWrapped(self.gpa, readerContentWidth(cols));
        if (self.reader_offset >= self.reader.lines.items.len and self.reader.lines.items.len > 0) {
            self.reader_offset = self.reader.lines.items.len - 1;
        }
    }

    pub fn setPreviewContent(self: *Model, item_idx: usize, body: []u8, truncated: bool, cols: u16) !void {
        const wrap_cols = previewContentWidth(cols);
        try self.preview.set(self.gpa, item_idx, body, truncated, wrap_cols);
    }

    pub fn ensurePreviewWrapped(self: *Model, cols: u16) !void {
        try self.preview.ensureWrapped(self.gpa, previewContentWidth(cols));
    }

    pub fn updateEntryStatus(self: *Model, item_idx: usize, new_status: []const u8, visible_items: usize) !void {
        if (item_idx >= self.items.items.len) return;
        const duped = try self.gpa.dupe(u8, new_status);
        self.gpa.free(self.items.items[item_idx].status);
        self.items.items[item_idx].status = duped;
        try self.applyFilters(visible_items);
    }

    pub fn removeEntryAt(self: *Model, item_idx: usize, preferred_pocket: ?[]const u8, visible_items: usize) !void {
        if (item_idx >= self.items.items.len) return;
        var removed = self.items.orderedRemove(item_idx);
        removed.deinit(self.gpa);

        if (self.reader.item_idx) |ridx| {
            if (ridx == item_idx) {
                self.clearReader();
                self.mode = .list;
                self.return_mode = .list;
            } else if (ridx > item_idx) {
                self.reader.item_idx = ridx - 1;
            }
        }
        if (self.preview.item_idx) |pidx| {
            if (pidx == item_idx) {
                self.preview.clear(self.gpa);
            } else if (pidx > item_idx) {
                self.preview.item_idx = pidx - 1;
            }
        }
        try self.rebuildPockets(preferred_pocket);
        try self.applyFilters(visible_items);
    }
};

// ---------------------------------------------------------------------------
// Layout geometry
// ---------------------------------------------------------------------------

pub fn splitPreviewActive(model: *const Model, size: zooi.Size) bool {
    return model.show_preview and size.cols >= split_min_cols;
}

pub fn splitLeftWidth(cols: u16) u16 {
    const raw: u16 = @intCast((@as(usize, cols) * 44) / 100);
    return std.math.clamp(raw, 42, 58);
}

pub fn previewContentWidth(cols: u16) u16 {
    if (cols < split_min_cols) return 20;
    const left_w = splitLeftWidth(cols);
    const right_w = cols - left_w - 1; // 1 col for vertical divider
    // 2 cols left padding + 2 cols right margin
    return if (right_w > 4) @min(right_w - 4, max_editorial_width) else 12;
}

pub fn readerContentWidth(cols: u16) u16 {
    // Leave margin on left + right + 1 col scrollbar
    const avail: u16 = if (cols > 6) cols - 6 else if (cols > 2) cols - 2 else 1;
    return @min(avail, max_editorial_width);
}

pub fn readerLeftMargin(cols: u16, content_w: u16) u16 {
    if (cols <= content_w + 4) return 2;
    const extra = cols - content_w - 2; // reserve right col for scrollbar
    return @max(@as(u16, 2), extra / 2);
}

pub fn cardPitch(size: zooi.Size) usize {
    // 2 content rows + 1 breathing row on comfortable terminals; compact 2 rows on short panes
    return if (size.rows >= 16) 3 else 2;
}

pub fn listVisibleRows(size: zooi.Size) usize {
    // Row 0: header, Row 1: rule, Rows 2..rows-3: cards, Row rows-2: rule, Row rows-1: footer
    if (size.rows <= 5) return 0;
    const avail: usize = size.rows - 4; // rows 2 .. rows-3 inclusive
    const pitch = cardPitch(size);
    if (pitch == 3) {
        // Last visible card doesn't need a trailing blank line
        return (avail + 1) / 3;
    }
    return avail / 2;
}

pub fn readerVisibleRows(size: zooi.Size) usize {
    // Row 0: title, Row 1: meta subtitle, Row 2: rule, Rows 3..rows-3: body, Row rows-2: rule, Row rows-1: footer
    if (size.rows <= 5) return 0;
    return size.rows - 5;
}

// ---------------------------------------------------------------------------
// Update / input handling
// ---------------------------------------------------------------------------

pub fn update(model: *Model, event: zooi.Event, size: zooi.Size) !Action {
    switch (event) {
        .resize => |new_size| {
            model.list_view.normalize(model.filtered.items.len, listVisibleRows(new_size));
            if (model.isInReader()) {
                try model.ensureReaderWrapped(new_size.cols);
            } else if (splitPreviewActive(model, new_size) and model.preview.item_idx != null) {
                try model.ensurePreviewWrapped(new_size.cols);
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
                .help => {
                    model.mode = model.return_mode;
                    return .none;
                },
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
                model.setStatusMessage(false, "search cleared", .{});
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
            '?' => {
                model.return_mode = .list;
                model.mode = .help;
            },
            'v' => {
                model.show_preview = !model.show_preview;
                if (size.cols < split_min_cols) {
                    model.setStatusMessage(false, "preview requires >= {d} cols", .{split_min_cols});
                } else {
                    model.setStatusMessage(false, "preview {s}", .{if (model.show_preview) "on" else "off"});
                }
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
    const total = model.reader.lines.items.len;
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
            '?' => {
                model.return_mode = .reader;
                model.mode = .help;
            },
            's' => {
                if (model.reader.item_idx != null) {
                    model.return_mode = .reader;
                    model.mode = .pick_status;
                }
            },
            'd' => {
                if (model.reader.item_idx != null) {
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

// ---------------------------------------------------------------------------
// Markdown pre-processor & inline renderer
// ---------------------------------------------------------------------------

fn isHorizontalRuleLine(trimmed: []const u8) bool {
    if (trimmed.len < 3) return false;
    const ch = trimmed[0];
    if (ch != '-' and ch != '*' and ch != '_') return false;
    var count: usize = 0;
    for (trimmed) |c| {
        if (c == ch) {
            count += 1;
        } else if (c != ' ' and c != '\t') {
            return false;
        }
    }
    return count >= 3;
}

fn buildMarkdownLines(gpa: Allocator, body: []const u8, wrap_cols: u16, out: *std.ArrayList(MdLine)) !void {
    var in_code = false;
    var pos: usize = 0;

    while (pos <= body.len) {
        const line_start = pos;
        const nl = std.mem.indexOfScalarPos(u8, body, pos, '\n');
        var line_end = nl orelse body.len;
        if (line_end > line_start and body[line_end - 1] == '\r') {
            line_end -= 1;
        }
        const raw = body[line_start..line_end];
        const trimmed = std.mem.trim(u8, raw, " \t");

        if (std.mem.startsWith(u8, trimmed, "```")) {
            in_code = !in_code;
            // Emit opening fence only if it has a language label; skip bare closing fences for cleanliness
            if (in_code and trimmed.len > 3) {
                const label_off = line_start + (std.mem.indexOf(u8, raw, "```") orelse 0) + 3;
                try out.append(gpa, .{ .start = label_off, .end = line_end, .kind = .code_fence });
            } else if (!in_code) {
                try out.append(gpa, .{ .start = line_start, .end = line_start, .kind = .blank });
            }
        } else if (in_code) {
            const code_cols: u16 = if (wrap_cols > 3) wrap_cols - 3 else 1;
            if (raw.len == 0) {
                try out.append(gpa, .{ .start = line_start, .end = line_start, .kind = .code });
            } else {
                var iter = try zooi.wrap.iterator(raw, code_cols, .cell);
                while (iter.next()) |frag| {
                    try out.append(gpa, .{
                        .start = line_start + frag.start,
                        .end = line_start + frag.end,
                        .kind = .code,
                        .replacement = frag.kind == .replacement,
                    });
                }
            }
        } else if (trimmed.len == 0) {
            try out.append(gpa, .{ .start = line_start, .end = line_start, .kind = .blank });
        } else if (isHorizontalRuleLine(trimmed)) {
            try out.append(gpa, .{ .start = line_start, .end = line_end, .kind = .rule });
        } else if (std.mem.startsWith(u8, trimmed, "### ")) {
            const text_start = line_start + (std.mem.indexOf(u8, raw, "### ") orelse 0) + 4;
            try appendWrappedKind(gpa, body, text_start, line_end, wrap_cols, .h3, .h3, 0, out);
        } else if (std.mem.startsWith(u8, trimmed, "## ")) {
            const text_start = line_start + (std.mem.indexOf(u8, raw, "## ") orelse 0) + 3;
            try appendWrappedKind(gpa, body, text_start, line_end, wrap_cols, .h2, .h2, 0, out);
        } else if (std.mem.startsWith(u8, trimmed, "# ")) {
            const text_start = line_start + (std.mem.indexOf(u8, raw, "# ") orelse 0) + 2;
            try appendWrappedKind(gpa, body, text_start, line_end, wrap_cols, .h1, .h1, 0, out);
        } else if (std.mem.startsWith(u8, trimmed, "> ")) {
            const text_start = line_start + (std.mem.indexOf(u8, raw, "> ") orelse 0) + 2;
            const q_cols: u16 = if (wrap_cols > 3) wrap_cols - 3 else 1;
            try appendWrappedKind(gpa, body, text_start, line_end, q_cols, .quote, .quote, 0, out);
        } else if (std.mem.startsWith(u8, trimmed, "- ") or std.mem.startsWith(u8, trimmed, "* ")) {
            var leading: usize = 0;
            while (leading < raw.len and (raw[leading] == ' ' or raw[leading] == '\t')) : (leading += 1) {}
            const indent_u8: u8 = @intCast(@min(leading, 8));
            const text_start = line_start + leading + 2;
            const b_cols: u16 = if (wrap_cols > indent_u8 + 3) wrap_cols - indent_u8 - 3 else 1;
            try appendWrappedKind(gpa, body, text_start, line_end, b_cols, .bullet, .bullet_cont, indent_u8, out);
        } else {
            try appendWrappedKind(gpa, body, line_start, line_end, wrap_cols, .paragraph, .paragraph, 0, out);
        }

        if (nl) |idx| {
            pos = idx + 1;
            if (pos == body.len) break;
        } else {
            break;
        }
    }
}

fn appendWrappedKind(
    gpa: Allocator,
    body: []const u8,
    start: usize,
    end: usize,
    wrap_cols: u16,
    first_kind: LineKind,
    cont_kind: LineKind,
    indent: u8,
    out: *std.ArrayList(MdLine),
) !void {
    const slice = body[start..end];
    if (slice.len == 0) {
        try out.append(gpa, .{ .start = start, .end = start, .kind = first_kind, .indent = indent });
        return;
    }
    var iter = try zooi.wrap.iterator(slice, wrap_cols, .word);
    var first = true;
    while (iter.next()) |frag| {
        try out.append(gpa, .{
            .start = start + frag.start,
            .end = start + frag.end,
            .kind = if (first) first_kind else cont_kind,
            .indent = indent,
            .replacement = frag.kind == .replacement,
        });
        first = false;
    }
}

fn writeInlineMarkdown(screen: *zooi.Screen, text: []const u8, base: zooi.Style, max_cols: usize) void {
    var i: usize = 0;
    var used: usize = 0;

    while (i < text.len and used < max_cols) {
        // Inline code: `...`
        if (text[i] == '`') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '`')) |close| {
                const inner = text[i + 1 .. close];
                if (inner.len > 0) {
                    used += writeClipped(screen, inner, Palette.code_inline, max_cols - used);
                    i = close + 1;
                    continue;
                }
            }
        }
        // Bold: **...**
        if (i + 3 < text.len and text[i] == '*' and text[i + 1] == '*') {
            if (std.mem.indexOfPos(u8, text, i + 2, "**")) |close| {
                const inner = text[i + 2 .. close];
                if (inner.len > 0) {
                    var bold_st = base;
                    bold_st.bold = true;
                    used += writeClipped(screen, inner, bold_st, max_cols - used);
                    i = close + 2;
                    continue;
                }
            }
        }
        // Markdown link: [label](url)
        if (text[i] == '[') {
            if (std.mem.indexOfPos(u8, text, i + 1, "](")) |mid| {
                if (std.mem.indexOfScalarPos(u8, text, mid + 2, ')')) |close| {
                    const label = text[i + 1 .. mid];
                    if (label.len > 0) {
                        used += writeClipped(screen, label, Palette.link_text, max_cols - used);
                        i = close + 1;
                        continue;
                    }
                }
            }
        }
        // Italic: *...* (not followed by space)
        if (text[i] == '*' and i + 2 < text.len and text[i + 1] != ' ' and text[i + 1] != '*') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '*')) |close| {
                const inner = text[i + 1 .. close];
                if (inner.len > 0 and inner[inner.len - 1] != ' ') {
                    var it_st = base;
                    it_st.italic = true;
                    used += writeClipped(screen, inner, it_st, max_cols - used);
                    i = close + 1;
                    continue;
                }
            }
        }

        // Plain run until next potential marker
        var next = i + 1;
        while (next < text.len and text[next] != '`' and text[next] != '*' and text[next] != '[') : (next += 1) {}
        used += writeClipped(screen, text[i..next], base, max_cols - used);
        i = next;
    }
}

fn renderMarkdownLine(screen: *zooi.Screen, row: u16, col: u16, max_cols: u16, body: []const u8, line: MdLine) void {
    screen.move(row, col);
    if (line.replacement) {
        screen.writeStyled("?", Palette.dim);
        return;
    }
    const slice = body[line.start..line.end];
    switch (line.kind) {
        .blank => {},
        .rule => {
            var c: u16 = 0;
            const rule_w = @min(max_cols, 48);
            while (c < rule_w) : (c += 1) screen.writeStyled("─", Palette.rule);
        },
        .h1 => {
            _ = writeClipped(screen, slice, Palette.h1, max_cols);
        },
        .h2 => {
            _ = writeClipped(screen, slice, Palette.h2, max_cols);
        },
        .h3 => {
            _ = writeClipped(screen, slice, Palette.h3, max_cols);
        },
        .code_fence => {
            screen.writeStyled("┌ ", Palette.rule);
            _ = writeClipped(screen, slice, Palette.code_fence, if (max_cols > 2) max_cols - 2 else 0);
        },
        .code => {
            screen.writeStyled("│ ", Palette.rule);
            _ = writeClipped(screen, slice, Palette.code_block, if (max_cols > 2) max_cols - 2 else 0);
        },
        .quote => {
            screen.writeStyled("▎ ", Palette.accent_soft);
            writeInlineMarkdown(screen, slice, Palette.quote_text, if (max_cols > 2) max_cols - 2 else 0);
        },
        .bullet => {
            var sp: u8 = 0;
            while (sp < line.indent) : (sp += 1) screen.writeStyled(" ", .{});
            screen.writeStyled("• ", Palette.accent_soft);
            const used_prefix: usize = @as(usize, line.indent) + 2;
            if (max_cols > used_prefix) {
                writeInlineMarkdown(screen, slice, .{}, max_cols - used_prefix);
            }
        },
        .bullet_cont => {
            const used_prefix: usize = @as(usize, line.indent) + 2;
            var sp: usize = 0;
            while (sp < used_prefix) : (sp += 1) screen.writeStyled(" ", .{});
            if (max_cols > used_prefix) {
                writeInlineMarkdown(screen, slice, .{}, max_cols - used_prefix);
            }
        },
        .paragraph => {
            writeInlineMarkdown(screen, slice, .{}, max_cols);
        },
    }
}

// ---------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------

pub fn render(screen: *zooi.Screen, model: *const Model) void {
    screen.begin();
    const size = screen.size;
    if (size.rows == 0 or size.cols == 0) return;

    if (size.rows < 6 or size.cols < 28) {
        screen.move(0, 0);
        screen.writeStyled("Terminal too small", Palette.dim);
        return;
    }

    if (model.isInReader()) {
        renderReader(screen, model);
    } else {
        renderList(screen, model);
    }

    drawHorizontalRule(screen, size.rows - 2, 0, size.cols);
    renderFooter(screen, model);

    if (model.mode == .help) {
        renderHelpOverlay(screen, size);
    }
}

fn statusGlyph(entry: *const Entry) struct { glyph: []const u8, style: zooi.Style } {
    if (std.mem.eql(u8, entry.status, "parked")) return .{ .glyph = "●", .style = .{ .fg = .{ .ansi = 3 }, .bold = true } };
    if (std.mem.eql(u8, entry.status, "reference")) return .{ .glyph = "◆", .style = .{ .fg = .{ .ansi = 6 }, .bold = true } };
    if (std.mem.eql(u8, entry.status, "abandoned")) return .{ .glyph = "○", .style = Palette.dim };
    if (std.mem.eql(u8, entry.kind, "transcript")) return .{ .glyph = "≡", .style = .{ .fg = .{ .ansi = 5 } } };
    return .{ .glyph = "·", .style = Palette.dim };
}

fn renderList(screen: *zooi.Screen, model: *const Model) void {
    const size = screen.size;

    // Row 0: Header bar with clean filter pills
    screen.move(0, 0);
    screen.writeStyled(" stash-ctx", Palette.accent);

    var pill_buf: [128]u8 = undefined;
    if (model.activePocketName()) |pname| {
        const s = std.fmt.bufPrint(&pill_buf, "  [{s}]", .{pname}) catch "";
        screen.writeStyled(s, Palette.pill_active);
    } else {
        screen.writeStyled("  [all]", Palette.dim);
    }

    switch (model.kind_filter) {
        .context => screen.writeStyled("  context", Palette.pill_kind_ctx),
        .transcript => screen.writeStyled("  transcript", Palette.pill_kind_tr),
        .all => screen.writeStyled("  all", Palette.dim),
    }

    if (model.status_filter != .all) {
        var st_buf: [64]u8 = undefined;
        const st_str = std.fmt.bufPrint(&st_buf, "  · {s}", .{model.status_filter.label()}) catch "";
        screen.writeStyled(st_str, Palette.pill_status);
    }

    if (model.query.items.len > 0) {
        screen.writeStyled("  /", Palette.query_style);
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
        std.fmt.bufPrint(&count_buf, "{d} · {s} ", .{ model.items.items.len, total_size_str }) catch ""
    else
        std.fmt.bufPrint(&count_buf, "{d}/{d} · {s}/{s} ", .{
            model.filtered.items.len,
            model.items.items.len,
            filtered_size_str,
            total_size_str,
        }) catch "";
    const count_w = zooi.displayWidth(count_str);
    if (count_w < size.cols) {
        screen.move(0, @intCast(size.cols - count_w));
        screen.writeStyled(count_str, Palette.dim);
    }

    // Row 1: Rule
    drawHorizontalRule(screen, 1, 0, size.cols);

    const has_split = splitPreviewActive(model, size);
    const list_w: u16 = if (has_split) splitLeftWidth(size.cols) else size.cols;

    // Empty state
    const visible_items = listVisibleRows(size);
    if (model.filtered.items.len == 0) {
        if (size.rows > 6) {
            screen.move(3, 2);
            if (model.items.items.len == 0) {
                screen.writeStyled("No stashed items found.", Palette.dim);
            } else {
                screen.writeStyled("No items match the current filters.", Palette.dim);
            }
        }
        if (has_split) {
            drawVerticalRule(screen, list_w, 2, size.rows - 2);
        }
        return;
    }

    // 2-line cards in the list pane
    const pitch = cardPitch(size);
    const range = model.list_view.visibleRange(model.filtered.items.len, visible_items);
    const show_pocket_in_card = model.pocket_index == null;
    const content_bottom: u16 = size.rows - 2;

    var row: u16 = 2;
    for (range.start..range.end) |filtered_pos| {
        if (row + 1 >= content_bottom) break;
        const entry = &model.items.items[model.filtered.items[filtered_pos]];
        const selected = filtered_pos == model.list_view.cursor;
        renderCard(screen, row, list_w, entry, selected, show_pocket_in_card);
        row += @intCast(pitch);
    }

    // Thin scrollbar on list pane if scrollable and not split
    if (!has_split and model.filtered.items.len > visible_items) {
        drawScrollbar(screen, size.cols - 1, 2, content_bottom - 2, model.list_view.offset, visible_items, model.filtered.items.len);
    }

    // Right-hand live split preview pane on wide terminals
    if (has_split) {
        drawVerticalRule(screen, list_w, 2, content_bottom);
        renderPreviewPane(screen, model, list_w + 1, size.cols - list_w - 1, 2, content_bottom);
    }
}

fn renderCard(
    screen: *zooi.Screen,
    row: u16,
    width: u16,
    entry: *const Entry,
    selected: bool,
    show_pocket: bool,
) void {
    const glyph = statusGlyph(entry);
    const is_abandoned = std.mem.eql(u8, entry.status, "abandoned");

    // --- Line 1: [rail] [glyph] [title] ... [age · size] ---
    screen.move(row, 0);
    if (selected) {
        screen.writeStyled("▎ ", Palette.accent);
    } else {
        screen.writeStyled("  ", .{});
    }
    screen.writeStyled(glyph.glyph, glyph.style);
    screen.writeStyled(" ", .{});

    var size_buf: [16]u8 = undefined;
    var right_buf: [48]u8 = undefined;
    const right_str = std.fmt.bufPrint(&right_buf, "{s} · {s}", .{
        entry.age,
        formatHumanSize(&size_buf, entry.size),
    }) catch "";
    const right_w = zooi.displayWidth(right_str);

    const prefix_w: usize = 4; // "▎ ● "
    const right_reserve: usize = right_w + 3; // 2 space gap + 1 right margin
    const title_w: usize = if (width > prefix_w + right_reserve + 4)
        width - prefix_w - right_reserve
    else if (width > prefix_w + 2)
        width - prefix_w - 2
    else
        4;

    const title_style: zooi.Style = if (selected)
        Palette.title_selected
    else if (is_abandoned)
        Palette.dim
    else
        Palette.title_normal;
    writePadded(screen, entry.displayName(), title_w, title_style);

    if (width > prefix_w + title_w + right_w + 1) {
        const right_col: u16 = @intCast(width - right_w - 1);
        screen.move(row, right_col);
        screen.writeStyled(right_str, if (selected) .{} else Palette.dim);
    }

    // --- Line 2: [rail]   [shortId] · [pocket] · [agent] · [preview] ---
    screen.move(row + 1, 0);
    if (selected) {
        screen.writeStyled("▎ ", Palette.accent);
    } else {
        screen.writeStyled("  ", .{});
    }
    screen.writeStyled("  ", .{}); // align under title

    const meta_avail: usize = if (width > 5) width - 5 else 0;
    var used: usize = 0;

    // Short ID
    used += writeClipped(screen, entry.shortId(), if (selected) Palette.id_selected else Palette.id_style, meta_avail -| used);

    // Pocket (when viewing all pockets)
    if (show_pocket and entry.pocket.len > 0 and used + 4 < meta_avail) {
        used += writeClipped(screen, " · ", Palette.dim, meta_avail -| used);
        used += writeClipped(screen, entry.pocket, if (selected) Palette.accent_soft else Palette.dim, meta_avail -| used);
    }

    // Agent
    if (entry.agent.len > 0 and used + 4 < meta_avail) {
        used += writeClipped(screen, " · ", Palette.dim, meta_avail -| used);
        used += writeClipped(screen, entry.agent, Palette.dim, meta_avail -| used);
    }

    // Preview snippet (skip if identical to displayName)
    if (entry.preview.len > 0 and !std.mem.eql(u8, entry.preview, entry.displayName()) and used + 6 < meta_avail) {
        used += writeClipped(screen, " · ", Palette.dim, meta_avail -| used);
        writeTruncated(screen, entry.preview, meta_avail -| used, Palette.dim_italic);
    }
}

fn renderPreviewPane(
    screen: *zooi.Screen,
    model: *const Model,
    start_col: u16,
    pane_w: u16,
    top_row: u16,
    bottom_row: u16,
) void {
    const entry = model.selectedEntry() orelse return;
    if (pane_w < 12 or bottom_row <= top_row + 3) return;

    const pad_col = start_col + 2;
    const inner_w: u16 = if (pane_w > 4) pane_w - 4 else 8;
    const glyph = statusGlyph(entry);

    // Preview header: glyph + displayName
    screen.move(top_row, pad_col);
    screen.writeStyled(glyph.glyph, glyph.style);
    screen.writeStyled(" ", .{});
    writeTruncated(screen, entry.displayName(), if (inner_w > 2) inner_w - 2 else 4, Palette.title_selected);

    // Preview metadata subtitle
    renderMetaSubtitle(screen, top_row + 1, pad_col, inner_w, entry);

    // Thin divider inside preview pane
    drawHorizontalRule(screen, top_row + 2, pad_col, inner_w);

    const body_top = top_row + 3;
    const body_rows: usize = bottom_row - body_top;
    if (body_rows == 0) return;

    const sel_idx = model.selectedItemIndex() orelse return;
    if (model.preview.item_idx != sel_idx) {
        screen.move(body_top, pad_col);
        screen.writeStyled("Loading preview…", Palette.dim_italic);
        return;
    }

    const total = model.preview.lines.items.len;
    if (total == 0) {
        screen.move(body_top, pad_col);
        screen.writeStyled("(empty entry)", Palette.dim_italic);
        return;
    }

    const draw_count = @min(body_rows, total);
    const wrap_w = @min(inner_w, max_editorial_width);
    for (0..draw_count) |i| {
        renderMarkdownLine(screen, body_top + @as(u16, @intCast(i)), pad_col, wrap_w, model.preview.body, model.preview.lines.items[i]);
    }

    if (total > body_rows and bottom_row > body_top) {
        // Subtle indicator on the bottom-right of preview pane
        const more = total - body_rows;
        var more_buf: [48]u8 = undefined;
        const more_str = std.fmt.bufPrint(&more_buf, " +{d} lines · Enter to read ", .{more}) catch "";
        const more_w = zooi.displayWidth(more_str);
        if (more_w < pane_w) {
            screen.move(bottom_row - 1, @intCast(start_col + pane_w - more_w));
            screen.writeStyled(more_str, Palette.dim_italic);
        }
    }
}

fn renderMetaSubtitle(screen: *zooi.Screen, row: u16, col: u16, max_w: usize, entry: *const Entry) void {
    screen.move(row, col);
    var used: usize = 0;

    used += writeClipped(screen, entry.shortId(), Palette.id_style, max_w -| used);
    if (entry.pocket.len > 0 and used + 4 < max_w) {
        used += writeClipped(screen, " · ", Palette.dim, max_w -| used);
        used += writeClipped(screen, entry.pocket, Palette.accent_soft, max_w -| used);
    }
    const status_or_kind = if (entry.status.len > 0) entry.status else entry.kind;
    if (status_or_kind.len > 0 and used + 4 < max_w) {
        used += writeClipped(screen, " · ", Palette.dim, max_w -| used);
        used += writeClipped(screen, status_or_kind, statusGlyph(entry).style, max_w -| used);
    }
    if (entry.agent.len > 0 and used + 4 < max_w) {
        used += writeClipped(screen, " · ", Palette.dim, max_w -| used);
        used += writeClipped(screen, entry.agent, Palette.dim, max_w -| used);
    }
    var size_buf: [16]u8 = undefined;
    const size_str = formatHumanSize(&size_buf, entry.size);
    if (used + 4 < max_w) {
        used += writeClipped(screen, " · ", Palette.dim, max_w -| used);
        used += writeClipped(screen, size_str, Palette.dim, max_w -| used);
    }
    if (entry.age.len > 0 and used + 4 < max_w) {
        used += writeClipped(screen, " · ", Palette.dim, max_w -| used);
        _ = writeClipped(screen, entry.age, Palette.dim, max_w -| used);
    }
}

fn renderReader(screen: *zooi.Screen, model: *const Model) void {
    const size = screen.size;
    const entry = model.selectedEntry() orelse return;
    const content_w = readerContentWidth(size.cols);
    const margin = readerLeftMargin(size.cols, content_w);
    const glyph = statusGlyph(entry);

    // Row 0: Title bar (aligned with editorial margin)
    screen.move(0, margin);
    screen.writeStyled(glyph.glyph, glyph.style);
    screen.writeStyled(" ", .{});

    const visible = readerVisibleRows(size);
    const total = model.reader.lines.items.len;
    var pos_buf: [64]u8 = undefined;
    const pos_str = if (total == 0)
        "empty"
    else if (total <= visible)
        std.fmt.bufPrint(&pos_buf, "{d} lines", .{total}) catch ""
    else blk: {
        const bottom_line = @min(model.reader_offset + visible, total);
        const pct = (bottom_line * 100) / total;
        break :blk std.fmt.bufPrint(&pos_buf, "L{d}-{d}/{d} ({d}%)", .{
            model.reader_offset + 1,
            bottom_line,
            total,
            pct,
        }) catch "";
    };
    const pos_w = zooi.displayWidth(pos_str);
    const title_max: usize = if (content_w > pos_w + 4) content_w - pos_w - 4 else content_w;
    writeTruncated(screen, entry.displayName(), title_max, Palette.title_selected);

    if (margin + content_w <= size.cols and pos_w < content_w) {
        screen.move(0, @intCast(margin + content_w - pos_w));
        screen.writeStyled(pos_str, Palette.dim);
    }

    // Row 1: Clean dot-separated metadata subtitle
    renderMetaSubtitle(screen, 1, margin + 2, if (content_w > 2) content_w - 2 else content_w, entry);

    // Row 2: Rule
    drawHorizontalRule(screen, 2, 0, size.cols);

    // Rows 3 .. size.rows - 3: Rendered Markdown body
    if (total == 0) {
        if (visible > 0) {
            screen.move(3, margin);
            screen.writeStyled("(empty entry)", Palette.dim_italic);
        }
        return;
    }

    const end = @min(model.reader_offset + visible, total);
    var row: u16 = 3;
    for (model.reader_offset..end) |line_idx| {
        renderMarkdownLine(screen, row, margin, content_w, model.reader.body, model.reader.lines.items[line_idx]);
        row += 1;
    }

    if (model.reader.truncated and end == total and row < size.rows - 2) {
        screen.move(row, margin);
        screen.writeStyled("[truncated at 4 MiB]", Palette.dim_italic);
    }

    if (total > visible) {
        drawScrollbar(screen, size.cols - 1, 3, visible, model.reader_offset, visible, total);
    }
}

fn renderHelpOverlay(screen: *zooi.Screen, size: zooi.Size) void {
    const HelpRow = struct { key: []const u8, desc: []const u8 };
    const rows = [_]HelpRow{
        .{ .key = "↑↓ / j k", .desc = "Move / scroll" },
        .{ .key = "Enter / →", .desc = "Open full-screen reader" },
        .{ .key = "Esc / ←", .desc = "Back / clear search" },
        .{ .key = "/", .desc = "Filter by keyword" },
        .{ .key = "p", .desc = "Cycle pocket filter" },
        .{ .key = "t", .desc = "Cycle kind (context / transcript / all)" },
        .{ .key = "f", .desc = "Cycle status filter" },
        .{ .key = "v", .desc = "Toggle split preview (>= 100 cols)" },
        .{ .key = "s", .desc = "Change entry status" },
        .{ .key = "d", .desc = "Delete entry (with confirmation)" },
        .{ .key = "c", .desc = "Print short ID and exit" },
        .{ .key = "g / G", .desc = "Jump to top / bottom" },
        .{ .key = "q / ?", .desc = "Quit / close help" },
    };

    const box_w: u16 = @min(@as(u16, 54), if (size.cols > 4) size.cols - 4 else size.cols);
    const box_h: u16 = @min(@as(u16, rows.len + 4), if (size.rows > 2) size.rows - 2 else size.rows);
    if (box_w < 24 or box_h < 6) return;

    const left: u16 = (size.cols - box_w) / 2;
    const top: u16 = (size.rows - box_h) / 2;
    const inner_w: usize = box_w - 2;

    // Top border
    screen.move(top, left);
    screen.writeStyled("╭", Palette.accent);
    screen.writeStyled(" Keybindings ", Palette.accent);
    var c: usize = 13;
    while (c < inner_w) : (c += 1) screen.writeStyled("─", Palette.rule);
    screen.writeStyled("╮", Palette.accent);

    // Content rows
    const max_items = @min(rows.len, box_h - 3);
    for (0..max_items) |idx| {
        const r = top + 1 + @as(u16, @intCast(idx));
        screen.move(r, left);
        screen.writeStyled("│", Palette.rule);
        screen.writeStyled(" ", .{});
        writePadded(screen, rows[idx].key, 11, Palette.accent);
        screen.writeStyled(" ", .{});
        writePadded(screen, rows[idx].desc, if (inner_w > 13) inner_w - 13 else 1, .{});
        screen.writeStyled("│", Palette.rule);
    }

    // Footer hint line inside box
    if (box_h >= rows.len + 4) {
        const r = top + box_h - 2;
        screen.move(r, left);
        screen.writeStyled("│", Palette.rule);
        writePadded(screen, " Press any key to close", inner_w, Palette.dim_italic);
        screen.writeStyled("│", Palette.rule);
    }

    // Bottom border
    screen.move(top + box_h - 1, left);
    screen.writeStyled("╰", Palette.rule);
    c = 0;
    while (c < inner_w) : (c += 1) screen.writeStyled("─", Palette.rule);
    screen.writeStyled("╯", Palette.rule);
}

const KeyHint = struct {
    key: []const u8,
    label: []const u8,
};

const list_hints = [_]KeyHint{
    .{ .key = "⏎", .label = "read" },
    .{ .key = "/", .label = "search" },
    .{ .key = "p", .label = "pocket" },
    .{ .key = "t", .label = "kind" },
    .{ .key = "f", .label = "filter" },
    .{ .key = "s", .label = "status" },
    .{ .key = "d", .label = "delete" },
    .{ .key = "?", .label = "help" },
    .{ .key = "q", .label = "quit" },
};

const reader_hints = [_]KeyHint{
    .{ .key = "↑↓", .label = "scroll" },
    .{ .key = "PgUp/Dn", .label = "page" },
    .{ .key = "s", .label = "status" },
    .{ .key = "d", .label = "delete" },
    .{ .key = "c", .label = "print id" },
    .{ .key = "?", .label = "help" },
    .{ .key = "Esc", .label = "back" },
};

fn drawHintBar(screen: *zooi.Screen, row: u16, cols: u16, hints: []const KeyHint) void {
    screen.move(row, 0);
    screen.writeStyled(" ", .{});
    var used: usize = 1;

    for (hints, 0..) |hint, idx| {
        const sep_w: usize = if (idx == 0) 0 else 3; // " · "
        const item_w = sep_w + zooi.displayWidth(hint.key) + 1 + zooi.displayWidth(hint.label);
        if (used + item_w > cols) break;

        if (idx > 0) screen.writeStyled(" · ", Palette.dim);
        screen.writeStyled(hint.key, Palette.accent);
        screen.writeStyled(" ", .{});
        screen.writeStyled(hint.label, Palette.dim);
        used += item_w;
    }
}

fn renderFooter(screen: *zooi.Screen, model: *const Model) void {
    const size = screen.size;
    const footer_row = size.rows - 1;
    screen.move(footer_row, 0);

    switch (model.mode) {
        .search => {
            screen.writeStyled(" /", Palette.query_style);
            screen.writeStyled(model.query.items, .{});
            const query_end = 2 + zooi.displayWidth(model.query.items);
            const right_hint = "Enter apply · Esc clear ";
            const right_w = zooi.displayWidth(right_hint);
            if (query_end + 3 + right_w <= size.cols) {
                screen.move(footer_row, @intCast(size.cols - right_w));
                screen.writeStyled("Enter", Palette.accent);
                screen.writeStyled(" apply · ", Palette.dim);
                screen.writeStyled("Esc", Palette.accent);
                screen.writeStyled(" clear ", Palette.dim);
            }
            const cursor_col: u16 = @intCast(@min(query_end, size.cols - 1));
            screen.showCursor(footer_row, cursor_col);
        },
        .confirm_delete => {
            if (model.selectedEntry()) |entry| {
                screen.writeStyled(" Delete ", Palette.err_style);
                screen.writeStyled(entry.shortId(), Palette.id_selected);
                var name_buf: [128]u8 = undefined;
                const name_part = std.fmt.bufPrint(&name_buf, " ({s})?  ", .{entry.displayName()}) catch "?  ";
                screen.writeStyled(name_part, .{});
                screen.writeStyled("y", Palette.err_style);
                screen.writeStyled(" yes · ", Palette.dim);
                screen.writeStyled("n", Palette.accent);
                screen.writeStyled(" no", Palette.dim);
            }
        },
        .pick_status => {
            if (model.selectedEntry()) |entry| {
                screen.writeStyled(" Status ", .{ .bold = true });
                screen.writeStyled(entry.shortId(), Palette.id_selected);
                screen.writeStyled("  ", .{});
                screen.writeStyled("p", .{ .fg = .{ .ansi = 3 }, .bold = true });
                screen.writeStyled(" ● parked · ", Palette.dim);
                screen.writeStyled("r", Palette.accent);
                screen.writeStyled(" ◆ reference · ", Palette.dim);
                screen.writeStyled("a", .{ .bold = true });
                screen.writeStyled(" ○ abandoned · ", Palette.dim);
                screen.writeStyled("Esc", Palette.accent);
                screen.writeStyled(" cancel", Palette.dim);
            }
        },
        .help => {
            screen.writeStyled(" Press any key to close help", Palette.dim_italic);
        },
        .list, .reader => {
            if (model.status_msg) |msg| {
                if (model.status_is_error) {
                    screen.writeStyled(" ✗ ", Palette.err_style);
                    screen.writeStyled(msg, Palette.err_style);
                } else {
                    screen.writeStyled(" ✓ ", Palette.success);
                    screen.writeStyled(msg, .{ .fg = .{ .ansi = 2 } });
                }
                const right_hint = "? help ";
                const right_w = zooi.displayWidth(right_hint);
                const msg_end = 3 + zooi.displayWidth(msg);
                if (msg_end + 3 + right_w <= size.cols) {
                    screen.move(footer_row, @intCast(size.cols - right_w));
                    screen.writeStyled("?", Palette.accent);
                    screen.writeStyled(" help ", Palette.dim);
                }
            } else if (model.mode == .list) {
                drawHintBar(screen, footer_row, size.cols, &list_hints);
            } else {
                drawHintBar(screen, footer_row, size.cols, &reader_hints);
            }
        },
    }
}

// ---------------------------------------------------------------------------
// Drawing helpers
// ---------------------------------------------------------------------------

fn drawHorizontalRule(screen: *zooi.Screen, row: u16, start_col: u16, width: u16) void {
    screen.move(row, start_col);
    var c: u16 = 0;
    while (c < width) : (c += 1) {
        screen.writeStyled("─", Palette.rule);
    }
}

fn drawVerticalRule(screen: *zooi.Screen, col: u16, top_row: u16, bottom_row: u16) void {
    var r = top_row;
    while (r < bottom_row) : (r += 1) {
        screen.move(r, col);
        screen.writeStyled("│", Palette.rule);
    }
}

fn drawScrollbar(
    screen: *zooi.Screen,
    col: u16,
    top_row: u16,
    track_h: usize,
    offset: usize,
    visible: usize,
    total: usize,
) void {
    if (track_h == 0 or total <= visible) return;
    const thumb_h: usize = @max(@as(usize, 1), (track_h * visible) / total);
    const max_off = total - visible;
    const thumb_top: usize = if (max_off == 0) 0 else (offset * (track_h - thumb_h)) / max_off;

    for (0..track_h) |i| {
        screen.move(top_row + @as(u16, @intCast(i)), col);
        if (i >= thumb_top and i < thumb_top + thumb_h) {
            screen.writeStyled("┃", Palette.accent_soft);
        } else {
            screen.writeStyled("│", Palette.rule);
        }
    }
}

fn writeClipped(screen: *zooi.Screen, text: []const u8, style: zooi.Style, max_cols: usize) usize {
    if (max_cols == 0 or text.len == 0) return 0;
    const text_w = zooi.displayWidth(text);
    if (text_w <= max_cols) {
        screen.writeStyled(text, style);
        return text_w;
    }
    var iter = zooi.wrap.iterator(text, max_cols, .cell) catch {
        const n = @min(text.len, max_cols);
        screen.writeStyled(text[0..n], style);
        return n;
    };
    if (iter.next()) |frag| {
        if (frag.kind == .replacement) {
            screen.writeStyled("?", style);
            return 1;
        }
        screen.writeStyled(text[frag.start..frag.end], style);
        return frag.columns;
    }
    return 0;
}

fn writeTruncated(screen: *zooi.Screen, text: []const u8, width: usize, style: zooi.Style) void {
    if (width == 0 or text.len == 0) return;
    const text_w = zooi.displayWidth(text);
    if (text_w <= width) {
        screen.writeStyled(text, style);
        return;
    }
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
            screen.writeStyled(text[frag.start..frag.end], style);
            written_w = frag.columns;
        }
    }
    if (width > 1 and written_w < width) {
        screen.writeStyled("…", style);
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
            screen.writeStyled(text[frag.start..frag.end], style);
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

// ---------------------------------------------------------------------------
// Data & formatting helpers
// ---------------------------------------------------------------------------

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

fn syncSplitPreview(gpa: Allocator, store: *const Store, model: *Model, size: zooi.Size) !void {
    if (model.isInReader() or !splitPreviewActive(model, size)) return;
    const sel_idx = model.selectedItemIndex() orelse {
        model.preview.clear(gpa);
        return;
    };
    if (model.preview.item_idx == sel_idx) {
        try model.ensurePreviewWrapped(size.cols);
        return;
    }
    const id = model.items.items[sel_idx].id;
    if (readEntryBody(gpa, store, id)) |res| {
        try model.setPreviewContent(sel_idx, res.body, res.truncated, size.cols);
    } else |_| {
        model.preview.clear(gpa);
    }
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
        try syncSplitPreview(gpa, &store, &model, ui.size());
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
                                model.setStatusMessage(false, "deleted {s}", .{short_id});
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
                                model.setStatusMessage(false, "{s} → {s}", .{ short_id, req.status });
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
                if (model.isInReader()) {
                    try model.ensureReaderWrapped(ui.size().cols);
                } else {
                    try syncSplitPreview(gpa, &store, &model, ui.size());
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
        .preview = try gpa.dupe(u8, "Summary preview snippet for entry"),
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

test "list navigation, filtering, help overlay, and print short id" {
    const gpa = testing.allocator;
    var model = try makeTestModel(gpa);
    defer model.deinit();

    const size: zooi.Size = .{ .rows = 20, .cols = 90 };
    try testing.expectEqual(@as(usize, 2), model.filtered.items.len);

    // Toggle help overlay and dismiss
    _ = try update(&model, .{ .key = .{ .character = '?' } }, size);
    try testing.expectEqual(Mode.help, model.mode);
    _ = try update(&model, .{ .key = .escape }, size);
    try testing.expectEqual(Mode.list, model.mode);

    // Move down to second item and open/close reader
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

    _ = try update(&model, .{ .key = .{ .character = 'd' } }, size);
    try testing.expectEqual(Mode.confirm_delete, model.mode);
    const cancel_act = try update(&model, .{ .key = .{ .character = 'n' } }, size);
    try testing.expectEqual(Action.none, cancel_act);
    try testing.expectEqual(Mode.list, model.mode);

    _ = try update(&model, .{ .key = .{ .character = 'd' } }, size);
    const del_act = try update(&model, .{ .key = .{ .character = 'y' } }, size);
    switch (del_act) {
        .delete_entry => |idx| try testing.expectEqual(@as(usize, 0), idx),
        else => return error.TestUnexpectedResult,
    }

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

test "render 2-line cards, split preview, and editorial markdown reader" {
    const gpa = testing.allocator;
    var model = try makeTestModel(gpa);
    defer model.deinit();

    const fd = try std.posix.openatZ(std.posix.AT.FDCWD, "/dev/null", .{ .ACCMODE = .WRONLY }, 0);
    defer _ = std.posix.system.close(fd);

    // 1. Narrow screen: 2-line cards with accent rail (no reverse slab)
    {
        var screen = zooi.Screen.init(gpa, fd, .{ .rows = 16, .cols = 80 });
        defer screen.deinit();

        render(&screen, &model);
        try screen.present();

        const header_cell = zooi.testing.inspectCell(&screen, 0, 1).?;
        try testing.expectEqualStrings("s", header_cell.text);
        try testing.expect(header_cell.style.bold);

        // Selected card (row 2 & 3) has cyan accent rail '▎' and no reverse
        const rail1 = zooi.testing.inspectCell(&screen, 2, 0).?;
        try testing.expectEqualStrings("▎", rail1.text);
        try testing.expect(!rail1.style.reverse);
        const rail2 = zooi.testing.inspectCell(&screen, 3, 0).?;
        try testing.expectEqualStrings("▎", rail2.text);

        // Unselected second card starts at row 5 (pitch 3 on rows >= 16)
        const card2_rail = zooi.testing.inspectCell(&screen, 5, 0).?;
        try testing.expectEqualStrings(" ", card2_rail.text);
    }

    // 2. Wide screen (>= 100 cols): split preview renders vertical divider and markdown preview
    {
        var screen = zooi.Screen.init(gpa, fd, .{ .rows = 20, .cols = 120 });
        defer screen.deinit();

        const md = try gpa.dupe(u8, "# Title\n## Findings\n- Use `stash-ctx` for **clean** approvals\n> Quote line\n```zig\nconst x = 1;\n```\n");
        try model.setPreviewContent(0, md, false, 120);

        render(&screen, &model);
        try screen.present();

        const div_col = splitLeftWidth(120);
        const div_cell = zooi.testing.inspectCell(&screen, 3, div_col).?;
        try testing.expectEqualStrings("│", div_cell.text);
    }

    // 3. Full-screen editorial reader with Markdown + status feedback
    {
        var screen = zooi.Screen.init(gpa, fd, .{ .rows = 20, .cols = 100 });
        defer screen.deinit();

        const body = try gpa.dupe(u8, "# Main Heading\n- First **bold** bullet\n> Quoted note\n");
        try model.setReaderContent(0, body, false, 100);
        model.setStatusMessage(false, "WVE1PGSD → reference", .{});

        render(&screen, &model);
        try screen.present();

        const content_w = readerContentWidth(100);
        const margin = readerLeftMargin(100, content_w);

        // H1 strips '# ' and styles bold + underline
        const h1_cell = zooi.testing.inspectCell(&screen, 3, margin).?;
        try testing.expectEqualStrings("M", h1_cell.text);
        try testing.expect(h1_cell.style.bold);
        try testing.expect(h1_cell.style.underline);

        // Bullet renders '•'
        const bullet_cell = zooi.testing.inspectCell(&screen, 4, margin).?;
        try testing.expectEqualStrings("•", bullet_cell.text);

        // Blockquote renders '▎'
        const quote_cell = zooi.testing.inspectCell(&screen, 5, margin).?;
        try testing.expectEqualStrings("▎", quote_cell.text);

        // Footer shows ✓ status feedback
        const ok_cell = zooi.testing.inspectCell(&screen, 19, 1).?;
        try testing.expectEqualStrings("✓", ok_cell.text);
    }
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
