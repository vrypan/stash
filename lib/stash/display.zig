const std = @import("std");
const types = @import("types.zig");
const runtime = @import("runtime.zig");
const term = @import("term.zig");
const date_format = @import("format.zig");

const Allocator = std.mem.Allocator;
const Meta = types.Meta;
const MetaSelection = types.MetaSelection;
const IdMode = types.IdMode;
const DateMode = types.DateMode;
const AttrsMode = types.AttrsMode;

pub fn attrValue(meta: *const Meta, key: []const u8, include_preview: bool) ?[]const u8 {
    if (std.mem.eql(u8, key, "id")) return meta.id;
    if (std.mem.eql(u8, key, "ts")) return meta.ts;
    if (std.mem.eql(u8, key, "size")) return null;
    if (std.mem.eql(u8, key, "preview")) return if (include_preview and meta.preview.len > 0) meta.preview else null;
    return meta.attr(key);
}

pub fn printAttrJson(writer: anytype, meta: *const Meta, keys: []const []const u8, include_preview: bool) !void {
    try writer.writeAll("{\n");
    var first = true;
    if (keys.len == 0) {
        try jsonField(writer, &first, "id", meta.id);
        try jsonField(writer, &first, "ts", meta.ts);
        try writer.print("{s}\"size\": {}\n", .{ if (first) "  " else ",\n  ", meta.size });
        first = false;
        for (meta.attrs.items) |item| try jsonField(writer, &first, item.key, item.value);
        if (include_preview and meta.preview.len > 0) try jsonField(writer, &first, "preview", meta.preview);
    } else {
        for (keys) |key| {
            const value = attrValue(meta, key, include_preview) orelse return error.NotFound;
            try jsonField(writer, &first, key, value);
        }
    }
    try writer.writeAll("\n}\n");
}

fn jsonField(writer: anytype, first: *bool, key: []const u8, value: []const u8) !void {
    try writer.writeAll(if (first.*) "  " else ",\n  ");
    first.* = false;
    try printJsonString(writer, key);
    try writer.writeAll(": ");
    try printJsonString(writer, value);
}

pub fn printLsTable(
    allocator: Allocator,
    out: anytype,
    items: []const Meta,
    id_mode: IdMode,
    date_mode: ?DateMode,
    show_size: bool,
    show_bytes: bool,
    attrs_mode: AttrsMode,
    show_name: bool,
    show_preview: bool,
    headers: bool,
    width: usize,
    color: bool,
    selection: *const MetaSelection,
) !void {
    const has_date = date_mode != null;
    const show_count = attrs_mode == .count;
    const show_flag = attrs_mode == .flag;
    const has_display_tags = selection.display_tags.items.len > 0;
    const show_all_meta = selection.show_all;
    const line_width = resolveLineWidth(width);

    const use_color = colorEnabled(color);
    const simple_ids_only = !has_date and !show_size and !show_bytes and !show_name and !show_preview and
        !show_count and !show_flag and !show_all_meta and !has_display_tags;
    if (simple_ids_only and !headers) {
        var line: std.ArrayList(u8) = .empty;
        for (items, 0..) |*meta, idx| {
            line.clearRetainingCapacity();
            try appendColorized(allocator, &line, try displayIdAlloc(allocator, meta, idx, id_mode), "1;33", use_color);
            try writeLine(out, line.items, line_width);
        }
        return;
    }

    var now_cache: ?DateNow = null;

    const LsRow = struct {
        id: []const u8,
        size_buf: [16]u8 = undefined,
        size_len: u8 = 0,
        bytes_buf: [24]u8 = undefined,
        bytes_len: u8 = 0,
        date_buf: [32]u8 = undefined,
        date_slice: []const u8 = "",
        name: []const u8 = "",
        attr_count_buf: [24]u8 = undefined,
        attr_count_len: u8 = 0,
        attr_flag: []const u8 = "",
        meta_vals: std.ArrayList([]const u8) = .empty,
        meta_inline: []const u8 = "",
        preview: []const u8 = "",
    };

    const rows = try allocator.alloc(LsRow, items.len);

    var max_id: usize = 0;
    var max_size: usize = 0;
    var max_bytes: usize = 0;
    var max_date: usize = 0;
    var max_name: usize = 0;
    var max_attr_count: usize = 0;
    var max_attr_flag: usize = 0;
    var max_inline_meta: usize = 0;
    var meta_widths: std.ArrayList(usize) = .empty;
    for (selection.display_tags.items) |_| try meta_widths.append(allocator, 0);

    for (items, 0..) |*meta, idx| {
        const row = &rows[idx];
        row.* = .{
            .id = try displayIdAlloc(allocator, meta, idx, id_mode),
            .preview = meta.preview,
        };
        max_id = @max(max_id, row.id.len);

        if (show_size) {
            const s = humanSizeBuf(&row.size_buf, meta.size);
            row.size_len = @intCast(s.len);
            max_size = @max(max_size, s.len);
        }

        if (show_bytes) {
            const s = std.fmt.bufPrint(&row.bytes_buf, "{}", .{meta.size}) catch "";
            row.bytes_len = @intCast(s.len);
            max_bytes = @max(max_bytes, s.len);
        }

        if (date_mode) |mode| {
            const s = formatDateBuf(&row.date_buf, meta.ts, mode, &now_cache);
            row.date_slice = s;
            max_date = @max(max_date, s.len);
        }

        if (show_name) {
            row.name = meta.attr("filename") orelse row.id;
            max_name = @max(max_name, visibleLen(row.name));
        }

        if (show_count) {
            const s = std.fmt.bufPrint(&row.attr_count_buf, "{}", .{meta.attrs.items.len}) catch "";
            row.attr_count_len = @intCast(s.len);
            max_attr_count = @max(max_attr_count, s.len);
        }

        if (show_flag and meta.attrs.items.len > 0) {
            row.attr_flag = "*";
            max_attr_flag = @max(max_attr_flag, 1);
        }

        if (selection.display_tags.items.len > 0) {
            try row.meta_vals.ensureTotalCapacityPrecise(allocator, selection.display_tags.items.len);
            for (selection.display_tags.items, 0..) |tag, tag_idx| {
                const s: []const u8 = if (meta.attr(tag)) |value| try escapedDisplayAlloc(allocator, value) else " ";
                meta_widths.items[tag_idx] = @max(meta_widths.items[tag_idx], visibleLen(s));
                row.meta_vals.appendAssumeCapacity(s);
            }
        }

        if (show_all_meta and meta.attrs.items.len > 0) {
            var buf: std.ArrayList(u8) = .empty;
            for (meta.attrs.items, 0..) |attr, n| {
                if (n > 0) try buf.appendSlice(allocator, "  ");
                try appendEscapedDisplay(allocator, &buf, attr.value);
            }
            row.meta_inline = try buf.toOwnedSlice(allocator);
            max_inline_meta = @max(max_inline_meta, visibleLen(row.meta_inline));
        }
    }

    const header_id = "id";
    const header_size = "size";
    const header_bytes = "bytes";
    const header_date = "date";
    const header_name = "name";
    const header_attrs = "attrs";
    const header_preview = "preview";
    if (headers) {
        max_id = @max(max_id, header_id.len);
        if (show_size) max_size = @max(max_size, header_size.len);
        if (show_bytes) max_bytes = @max(max_bytes, header_bytes.len);
        if (has_date) max_date = @max(max_date, header_date.len);
        if (show_name) max_name = @max(max_name, header_name.len);
        if (show_count) max_attr_count = @max(max_attr_count, header_attrs.len);
        if (show_flag) max_attr_flag = @max(max_attr_flag, header_attrs.len);
        if (show_all_meta) max_inline_meta = @max(max_inline_meta, header_attrs.len);
        for (selection.display_tags.items, 0..) |tag, tag_idx| {
            meta_widths.items[tag_idx] = @max(meta_widths.items[tag_idx], visibleLen(tag));
        }
    }

    var line: std.ArrayList(u8) = .empty;
    if (headers) {
        try appendStyledRight(allocator, &line, header_id, max_id, "1", use_color);
        if (show_size) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_size, max_size, "1", use_color);
        }
        if (show_bytes) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_bytes, max_bytes, "1", use_color);
        }
        if (has_date) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_date, max_date, "1", use_color);
        }
        if (show_count) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_attrs, max_attr_count, "1", use_color);
        }
        if (show_flag) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_attrs, max_attr_flag, "1", use_color);
        }
        if (show_name) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_name, max_name, "1", use_color);
        }
        for (selection.display_tags.items, 0..) |tag, tag_idx| {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, tag, meta_widths.items[tag_idx], "1", use_color);
        }
        if (show_all_meta) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, header_attrs, max_inline_meta, "1", use_color);
        }
        if (show_preview) {
            try line.appendSlice(allocator, "  ");
            try appendColorized(allocator, &line, header_preview, "1", use_color);
        }
        try writeLine(out, line.items, line_width);
        line.clearRetainingCapacity();
    }

    for (rows) |*row| {
        try appendStyledRight(allocator, &line, row.id, max_id, "1;33", use_color);
        if (row.size_len > 0) {
            try line.appendSlice(allocator, "  ");
            try appendRawLeft(allocator, &line, row.size_buf[0..row.size_len], max_size);
        }
        if (row.bytes_len > 0) {
            try line.appendSlice(allocator, "  ");
            try appendRawLeft(allocator, &line, row.bytes_buf[0..row.bytes_len], max_bytes);
        }
        if (row.date_slice.len > 0) {
            try line.appendSlice(allocator, "  ");
            try appendRawLeft(allocator, &line, row.date_slice, max_date);
        }
        if (row.attr_count_len > 0) {
            try line.appendSlice(allocator, "  ");
            try appendStyledLeft(allocator, &line, row.attr_count_buf[0..row.attr_count_len], max_attr_count, "35", use_color);
        }
        if (max_attr_flag > 0) {
            try line.appendSlice(allocator, "  ");
            try appendStyledLeft(allocator, &line, row.attr_flag, max_attr_flag, "1;35", use_color);
        }
        if (row.name.len > 0) {
            try line.appendSlice(allocator, "  ");
            if (std.mem.eql(u8, row.name, row.id)) {
                try appendRawRight(allocator, &line, row.name, max_name);
            } else {
                try appendStyledRight(allocator, &line, row.name, max_name, "1;36", use_color);
            }
        }
        for (row.meta_vals.items, 0..) |value, tag_idx| {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, value, meta_widths.items[tag_idx], "36", use_color);
        }
        if (max_inline_meta > 0) {
            try line.appendSlice(allocator, "  ");
            try appendStyledRight(allocator, &line, row.meta_inline, max_inline_meta, "36", use_color);
        }
        if (show_preview and row.preview.len > 0) {
            try line.appendSlice(allocator, "  ");
            try line.appendSlice(allocator, row.preview);
        }
        try writeLine(out, line.items, line_width);
        line.clearRetainingCapacity();
    }
}

pub fn printLsJson(allocator: Allocator, out: anytype, items: []const Meta, date_mode: DateMode) !void {
    _ = allocator;
    var now_cache: ?DateNow = null;
    var date_buf: [32]u8 = undefined;
    var size_buf: [32]u8 = undefined;
    try out.writeAll("[\n");
    for (items, 0..) |*meta, idx| {
        if (idx > 0) try out.writeAll(",\n");
        try out.writeAll("  {\n");
        var first = true;
        try jsonFieldIndented(out, &first, "id", meta.id);
        try jsonFieldIndented(out, &first, "short_id", meta.shortId());
        try out.print(",\n    \"stack_ref\": \"{}\"", .{idx + 1});
        try jsonFieldIndented(out, &first, "ts", meta.ts);
        try jsonFieldIndented(out, &first, "date", formatDateBuf(&date_buf, meta.ts, date_mode, &now_cache));
        try out.print(",\n    \"size\": {}", .{meta.size});
        try jsonFieldIndented(out, &first, "size_human", humanSizeBuf(&size_buf, meta.size));
        for (meta.attrs.items) |attr| try jsonFieldIndented(out, &first, attr.key, attr.value);
        if (meta.preview.len > 0) {
            try out.writeAll(",\n    \"preview\": [");
            try printJsonString(out, meta.preview);
            try out.writeByte(']');
        }
        try out.writeAll("\n  }");
    }
    try out.writeAll("\n]\n");
}

pub fn printLsFormat(allocator: Allocator, out: anytype, items: []const Meta, format: []const u8, width: usize) !void {
    const line_width = resolveLineWidth(width);
    var now_cache: ?DateNow = null;
    var line: std.ArrayList(u8) = .empty;
    for (items, 0..) |*meta, idx| {
        line.clearRetainingCapacity();
        var i: usize = 0;
        while (i < format.len) : (i += 1) {
            const ch = format[i];
            if (ch == '\\') {
                i += 1;
                if (i >= format.len) return error.InvalidArgument;
                switch (format[i]) {
                    'n' => {
                        try writeLine(out, line.items, line_width);
                        line.clearRetainingCapacity();
                    },
                    'r' => try line.append(allocator, '\r'),
                    't' => try line.append(allocator, '\t'),
                    '\\' => try line.append(allocator, '\\'),
                    else => return error.InvalidArgument,
                }
                continue;
            }
            if (ch == '\n') {
                try writeLine(out, line.items, line_width);
                line.clearRetainingCapacity();
                continue;
            }
            if (ch != '%') {
                try line.append(allocator, ch);
                continue;
            }

            i += 1;
            if (i >= format.len) return error.InvalidArgument;
            switch (format[i]) {
                '%' => try line.append(allocator, '%'),
                'i' => try appendEscapedDisplay(allocator, &line, meta.shortId()),
                'I' => try appendEscapedDisplay(allocator, &line, meta.id),
                'n' => try appendFmt(allocator, &line, "{}", .{idx + 1}),
                'p' => try appendEscapedDisplay(allocator, &line, meta.preview),
                'a' => {
                    const key = try parseFormatAttrKey(format, &i);
                    try appendEscapedDisplay(allocator, &line, meta.attr(key) orelse "");
                },
                'A' => try appendFormatAttrs(allocator, &line, meta, format, &i),
                's' => try appendFormatSize(allocator, &line, meta, format, &i),
                'd' => try appendFormatDate(allocator, &line, meta, format, &i, &now_cache),
                else => return error.InvalidArgument,
            }
        }
        if (line.items.len > 0) try writeRawLine(out, line.items, line_width);
    }
}

fn appendFormatAttrs(allocator: Allocator, line: *std.ArrayList(u8), meta: *const Meta, format: []const u8, index: *usize) !void {
    if (index.* + 1 >= format.len) return error.InvalidArgument;
    index.* += 1;
    switch (format[index.*]) {
        'f' => {
            if (meta.attrs.items.len > 0) try line.append(allocator, '*');
        },
        'l' => {
            for (meta.attrs.items, 0..) |attr, n| {
                if (n > 0) try line.appendSlice(allocator, "  ");
                try appendEscapedDisplay(allocator, line, attr.value);
            }
        },
        'c' => try appendFmt(allocator, line, "{}", .{meta.attrs.items.len}),
        else => return error.InvalidArgument,
    }
}

fn appendFormatSize(allocator: Allocator, line: *std.ArrayList(u8), meta: *const Meta, format: []const u8, index: *usize) !void {
    if (index.* + 1 >= format.len) return error.InvalidArgument;
    index.* += 1;
    switch (format[index.*]) {
        'b' => try appendFmt(allocator, line, "{}", .{meta.size}),
        'h' => {
            var buf: [32]u8 = undefined;
            try appendEscapedDisplay(allocator, line, humanSizeBuf(&buf, meta.size));
        },
        else => return error.InvalidArgument,
    }
}

fn appendFormatDate(allocator: Allocator, line: *std.ArrayList(u8), meta: *const Meta, format: []const u8, index: *usize, now_cache: *?DateNow) !void {
    if (index.* + 1 >= format.len) return error.InvalidArgument;
    index.* += 1;
    var buf: [32]u8 = undefined;
    switch (format[index.*]) {
        't' => try appendEscapedDisplay(allocator, line, meta.ts),
        'h' => try appendEscapedDisplay(allocator, line, formatDateBuf(&buf, meta.ts, .ls, now_cache)),
        'i' => try appendEscapedDisplay(allocator, line, formatDateBuf(&buf, meta.ts, .iso, now_cache)),
        else => return error.InvalidArgument,
    }
}

fn parseFormatAttrKey(format: []const u8, index: *usize) ![]const u8 {
    if (index.* + 1 >= format.len or format[index.* + 1] != '{') return error.InvalidArgument;
    const start = index.* + 2;
    var end = start;
    while (end < format.len and format[end] != '}') end += 1;
    if (end >= format.len or end == start) return error.InvalidArgument;
    index.* = end;
    return format[start..end];
}

fn appendFmt(allocator: Allocator, line: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !void {
    var buf: [64]u8 = undefined;
    const formatted = std.fmt.bufPrint(&buf, fmt, args) catch return line.appendSlice(allocator, try std.fmt.allocPrint(allocator, fmt, args));
    try line.appendSlice(allocator, formatted);
}

fn jsonFieldIndented(writer: anytype, first: *bool, key: []const u8, value: []const u8) !void {
    if (first.*) {
        first.* = false;
    } else {
        try writer.writeAll(",\n");
    }
    try writer.writeAll("    ");
    try printJsonString(writer, key);
    try writer.writeAll(": ");
    try printJsonString(writer, value);
}

fn displayIdAlloc(allocator: Allocator, meta: *const Meta, idx: usize, mode: IdMode) ![]const u8 {
    return switch (mode) {
        .full => meta.id,
        .short => meta.shortId(),
        .pos => std.fmt.allocPrint(allocator, "{}", .{idx + 1}),
    };
}

fn stdoutIsTerminal() bool {
    return term.stdoutIsTerminal();
}

fn colorEnabled(value: bool) bool {
    return term.colorEnabled(value);
}

fn terminalWidth() ?usize {
    const is_tty = stdoutIsTerminal();
    if (is_tty) {
        var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        switch (std.posix.errno(std.posix.system.ioctl(std.Io.File.stdout().handle, std.posix.T.IOCGWINSZ, @intFromPtr(&ws)))) {
            .SUCCESS => if (ws.col > 0) return ws.col,
            else => {},
        }
    }
    if (std.process.Environ.getPosix(runtime.process_env, "COLUMNS")) |value| {
        const columns = std.fmt.parseInt(usize, value, 10) catch 0;
        if (columns > 0) return columns;
    }
    if (is_tty) return 80;
    return null;
}

fn resolveLineWidth(width: usize) ?usize {
    if (width > 0) return width;
    return terminalWidth();
}

fn visibleLen(value: []const u8) usize {
    var all_ascii = true;
    for (value) |b| {
        if (b >= 0x80) {
            all_ascii = false;
            break;
        }
    }
    if (all_ascii) return value.len;
    var view = std.unicode.Utf8View.init(value) catch return value.len;
    var it = view.iterator();
    var count: usize = 0;
    while (it.nextCodepoint() != null) count += 1;
    return count;
}

fn appendSpaces(allocator: Allocator, line: *std.ArrayList(u8), count: usize) !void {
    const old_len = line.items.len;
    try line.ensureUnusedCapacity(allocator, count);
    line.items.len += count;
    @memset(line.items[old_len..], ' ');
}

fn appendRawRight(allocator: Allocator, line: *std.ArrayList(u8), value: []const u8, width: usize) !void {
    try line.appendSlice(allocator, value);
    const len = visibleLen(value);
    if (len < width) try appendSpaces(allocator, line, width - len);
}

fn appendRawLeft(allocator: Allocator, line: *std.ArrayList(u8), value: []const u8, width: usize) !void {
    const len = visibleLen(value);
    if (len < width) try appendSpaces(allocator, line, width - len);
    try line.appendSlice(allocator, value);
}

fn appendColorStart(allocator: Allocator, line: *std.ArrayList(u8), code: []const u8, enabled: bool) !void {
    if (!enabled) return;
    try line.appendSlice(allocator, "\x1b[");
    try line.appendSlice(allocator, code);
    try line.appendSlice(allocator, "m");
}

fn appendColorEnd(allocator: Allocator, line: *std.ArrayList(u8), enabled: bool) !void {
    if (enabled) try line.appendSlice(allocator, "\x1b[0m");
}

fn appendColorized(allocator: Allocator, line: *std.ArrayList(u8), value: []const u8, code: []const u8, use_color: bool) !void {
    const enabled = use_color and value.len > 0;
    try appendColorStart(allocator, line, code, enabled);
    try line.appendSlice(allocator, value);
    try appendColorEnd(allocator, line, enabled);
}

fn appendStyledRight(allocator: Allocator, line: *std.ArrayList(u8), value: []const u8, width: usize, code: []const u8, use_color: bool) !void {
    const enabled = use_color and value.len > 0;
    try appendColorStart(allocator, line, code, enabled);
    try appendRawRight(allocator, line, value, width);
    try appendColorEnd(allocator, line, enabled);
}

fn appendStyledLeft(allocator: Allocator, line: *std.ArrayList(u8), value: []const u8, width: usize, code: []const u8, use_color: bool) !void {
    const enabled = use_color and value.len > 0;
    try appendColorStart(allocator, line, code, enabled);
    try appendRawLeft(allocator, line, value, width);
    try appendColorEnd(allocator, line, enabled);
}

fn writeLine(writer: anytype, line: []const u8, width: ?usize) !void {
    try writeRawLine(writer, line, width);
    try writer.writeByte('\n');
}

fn writeRawLine(writer: anytype, line: []const u8, width: ?usize) !void {
    if (width) |w| {
        if (w == 0) return;
        if (line.len <= w) {
            try writer.writeAll(line);
            return;
        }
        var visible: usize = 0;
        var i: usize = 0;
        var saw_ansi = false;
        while (i < line.len) {
            if (line[i] == 0x1b and i + 1 < line.len and line[i + 1] == '[') {
                var end = i + 2;
                while (end < line.len and !(line[end] >= 0x40 and line[end] <= 0x7e)) end += 1;
                if (end < line.len) end += 1;
                saw_ansi = true;
                i = end;
                continue;
            }
            if (visible >= w) break;
            const len = std.unicode.utf8ByteSequenceLength(line[i]) catch 1;
            const end = @min(i + len, line.len);
            visible += 1;
            i = end;
        }
        try writer.writeAll(line[0..i]);
        if (visible >= w and saw_ansi) try writer.writeAll("\x1b[0m");
    } else {
        try writer.writeAll(line);
    }
}

fn trimAnsiToWidth(allocator: Allocator, value: []const u8, width: usize) ![]const u8 {
    if (width == 0) return "";
    if (value.len <= width) return value;
    var visible: usize = 0;
    var i: usize = 0;
    var saw_ansi = false;
    while (i < value.len) {
        if (value[i] == 0x1b and i + 1 < value.len and value[i + 1] == '[') {
            var end = i + 2;
            while (end < value.len and !(value[end] >= 0x40 and value[end] <= 0x7e)) end += 1;
            if (end < value.len) end += 1;
            saw_ansi = true;
            i = end;
            continue;
        }
        if (visible >= width) break;
        const len = std.unicode.utf8ByteSequenceLength(value[i]) catch 1;
        const end = @min(i + len, value.len);
        visible += 1;
        i = end;
    }
    if (visible >= width and saw_ansi) return std.mem.concat(allocator, u8, &.{ value[0..i], "\x1b[0m" });
    return value[0..i];
}

pub fn writableAttrKey(key: []const u8) bool {
    if (std.mem.eql(u8, key, "id") or std.mem.eql(u8, key, "ts") or std.mem.eql(u8, key, "size") or std.mem.eql(u8, key, "preview")) return false;
    if (key.len == 0 or key[0] == '-' or key[key.len - 1] == '-') return false;
    var prev_dash = false;
    for (key) |ch| {
        const ok = std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-';
        if (!ok) return false;
        if (ch == '-') {
            if (prev_dash) return false;
            prev_dash = true;
        } else prev_dash = false;
    }
    return true;
}

const DateNow = struct {
    secs: i64,
    year: i32,

    fn current() DateNow {
        const secs: i64 = @intCast(@divFloor(date_format.nowNs(), std.time.ns_per_s));
        const now = date_format.civilFromUnix(secs);
        return .{ .secs = secs, .year = now.year };
    }
};

fn formatDateBuf(buf: *[32]u8, ts: []const u8, mode: DateMode, now_cache: *?DateNow) []const u8 {
    if (mode == .iso) return ts;
    const parts = parseTsParts(ts) orelse return ts;
    const now = now_cache.* orelse blk: {
        const cur = DateNow.current();
        now_cache.* = cur;
        break :blk cur;
    };
    if (mode == .ls) {
        const mons = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
        if (parts.year == now.year) return std.fmt.bufPrint(buf, "{s} {d: >2} {d:0>2}:{d:0>2}", .{ mons[parts.month - 1], parts.day, parts.hour, parts.min }) catch ts;
        return std.fmt.bufPrint(buf, "{s} {d: >2}  {d}", .{ mons[parts.month - 1], parts.day, parts.year }) catch ts;
    }
    const then = unixFromParts(parts);
    const delta = @max(@as(i64, 0), now.secs - then);
    if (delta < 60) return std.fmt.bufPrint(buf, "{}s ago", .{delta}) catch ts;
    if (delta < 3600) return std.fmt.bufPrint(buf, "{}m ago", .{@divFloor(delta, 60)}) catch ts;
    if (delta < 86400) return std.fmt.bufPrint(buf, "{}h ago", .{@divFloor(delta, 3600)}) catch ts;
    return std.fmt.bufPrint(buf, "{}d ago", .{@divFloor(delta, 86400)}) catch ts;
}

const DateParts = date_format.DateParts;

fn parseTsParts(ts: []const u8) ?DateParts {
    if (ts.len < 19) return null;
    return .{
        .year = std.fmt.parseInt(i32, ts[0..4], 10) catch return null,
        .month = std.fmt.parseInt(u32, ts[5..7], 10) catch return null,
        .day = std.fmt.parseInt(u32, ts[8..10], 10) catch return null,
        .hour = std.fmt.parseInt(u32, ts[11..13], 10) catch return null,
        .min = std.fmt.parseInt(u32, ts[14..16], 10) catch return null,
        .sec = std.fmt.parseInt(u32, ts[17..19], 10) catch return null,
    };
}

fn unixFromParts(p: DateParts) i64 {
    var y: i64 = p.year;
    const m: i64 = p.month;
    y -= if (m <= 2) 1 else 0;
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe = y - era * 400;
    const doy = @divFloor(153 * (m + if (m > 2) @as(i64, -3) else @as(i64, 9)) + 2, 5) + p.day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return (era * 146097 + doe - 719468) * 86400 + p.hour * 3600 + p.min * 60 + p.sec;
}

fn humanSizeBuf(buf: anytype, n: i64) []const u8 {
    if (n < 1024) return std.fmt.bufPrint(buf, "{}B", .{n}) catch "";
    if (n < 1024 * 1024) return std.fmt.bufPrint(buf, "{d:.1}K", .{@as(f64, @floatFromInt(n)) / 1024.0}) catch "";
    if (n < 1024 * 1024 * 1024) return std.fmt.bufPrint(buf, "{d:.1}M", .{@as(f64, @floatFromInt(n)) / (1024.0 * 1024.0)}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1}G", .{@as(f64, @floatFromInt(n)) / (1024.0 * 1024.0 * 1024.0)}) catch "";
}

pub fn printEscapedDisplay(writer: anytype, value: []const u8) !void {
    var start: usize = 0;
    for (value, 0..) |b, i| {
        const esc: ?[]const u8 = switch (b) {
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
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

fn appendEscapedDisplay(allocator: Allocator, out: *std.ArrayList(u8), value: []const u8) !void {
    var start: usize = 0;
    for (value, 0..) |b, i| {
        const esc: ?[]const u8 = switch (b) {
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            else => null,
        };
        if (esc) |s| {
            if (i > start) try out.appendSlice(allocator, value[start..i]);
            try out.appendSlice(allocator, s);
            start = i + 1;
        }
    }
    if (start < value.len) try out.appendSlice(allocator, value[start..]);
}

fn escapedDisplayAlloc(allocator: Allocator, value: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try appendEscapedDisplay(allocator, &out, value);
    return out.toOwnedSlice(allocator);
}

pub fn printJsonString(writer: anytype, value: []const u8) !void {
    try writer.writeByte('"');
    var start: usize = 0;
    for (value, 0..) |b, i| {
        switch (b) {
            '"', '\\', '\n', '\r', '\t', 0...8, 11, 12, 14...31 => {
                if (i > start) try writer.writeAll(value[start..i]);
                switch (b) {
                    '"' => try writer.writeAll("\\\""),
                    '\\' => try writer.writeAll("\\\\"),
                    '\n' => try writer.writeAll("\\n"),
                    '\r' => try writer.writeAll("\\r"),
                    '\t' => try writer.writeAll("\\t"),
                    else => try writer.print("\\u{x:0>4}", .{b}),
                }
                start = i + 1;
            },
            else => {},
        }
    }
    if (start < value.len) try writer.writeAll(value[start..]);
    try writer.writeByte('"');
}

test "listing width respects UTF-8 boundaries and resets truncated colors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try std.testing.expectEqualStrings("aβ", try trimAnsiToWidth(alloc, "aβc", 2));
    try std.testing.expectEqualStrings("\x1b[31maβ\x1b[0m", try trimAnsiToWidth(alloc, "\x1b[31maβc", 2));
    try std.testing.expectEqualStrings("", try trimAnsiToWidth(alloc, "abc", 0));
}

test "JSON listing preserves escaping and one-based string references" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var meta = Meta.init();
    meta.preview = try arena.allocator().dupe(u8, "one\n\"two\"");
    var buffer: [1024]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try printLsJson(arena.allocator(), &writer, &.{ meta, meta }, .iso);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), writer.buffered(), .{});
    const rows = parsed.array.items;
    try std.testing.expectEqualStrings("2", rows[1].object.get("stack_ref").?.string);
    try std.testing.expectEqualStrings(meta.preview, rows[0].object.get("preview").?.array.items[0].string);
}
