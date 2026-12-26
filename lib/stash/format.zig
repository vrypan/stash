const std = @import("std");

pub fn dateOnly(timestamp: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, timestamp, 'T')) |pos| return timestamp[0..pos];
    return timestamp;
}

pub fn indexOfFast(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (needle.len > haystack.len) return null;
    const last_start = haystack.len - needle.len;
    const first = needle[0];
    const Vec = @Vector(16, u8);
    const target_vec: Vec = @splat(first);

    var i: usize = 0;
    while (i <= last_start) {
        while (i + 16 <= last_start + 1) {
            const chunk: Vec = haystack[i..][0..16].*;
            const bits: u16 = @bitCast(chunk == target_vec);
            if (bits != 0) {
                i += @ctz(bits);
                break;
            }
            i += 16;
        } else {
            while (i <= last_start and haystack[i] != first) : (i += 1) {}
            if (i > last_start) return null;
        }
        if (std.mem.eql(u8, haystack[i + 1 .. i + needle.len], needle[1..])) return i;
        i += 1;
    }
    return null;
}

pub fn countByteFast(haystack: []const u8, byte: u8) usize {
    const Vec = @Vector(16, u8);
    const target_vec: Vec = @splat(byte);
    var total: usize = 0;
    var i: usize = 0;
    while (i + 16 <= haystack.len) : (i += 16) {
        const chunk: Vec = haystack[i..][0..16].*;
        const bits: u16 = @bitCast(chunk == target_vec);
        total += @popCount(bits);
    }
    while (i < haystack.len) : (i += 1) {
        if (haystack[i] == byte) total += 1;
    }
    return total;
}

pub fn indexOfIgnoreCaseAsciiLower(haystack: []const u8, lower_needle: []const u8) ?usize {
    if (lower_needle.len == 0) return 0;
    if (lower_needle.len > haystack.len) return null;
    const last_start = haystack.len - lower_needle.len;
    const first = lower_needle[0];
    const is_alpha = first >= 'a' and first <= 'z';

    var i: usize = 0;
    while (i <= last_start) {
        if (is_alpha) {
            // SIMD scan 16 bytes at a time for (byte | 0x20) == first.
            // Because first is in 'a'..'z' (0x61..0x7a), (b | 0x20) == first
            // matches iff b == first or b == first - 0x20 (uppercase).
            const Vec = @Vector(16, u8);
            const mask_vec: Vec = @splat(0x20);
            const target_vec: Vec = @splat(first);
            while (i + 16 <= last_start + 1) {
                const chunk: Vec = haystack[i..][0..16].*;
                const matches = (chunk | mask_vec) == target_vec;
                const bits: u16 = @bitCast(matches);
                if (bits != 0) {
                    i += @ctz(bits);
                    break;
                }
                i += 16;
            } else {
                while (i <= last_start and (haystack[i] | 0x20) != first) : (i += 1) {}
                if (i > last_start) return null;
            }
        } else {
            i = std.mem.indexOfScalarPos(u8, haystack[0 .. last_start + 1], i, first) orelse return null;
        }

        var j: usize = 1;
        while (j < lower_needle.len) : (j += 1) {
            if (std.ascii.toLower(haystack[i + j]) != lower_needle[j]) break;
        } else {
            return i;
        }
        i += 1;
    }
    return null;
}

pub fn indexOfIgnoreCaseAscii(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (needle.len > haystack.len) return null;
    if (needle.len <= 256) {
        var buf: [256]u8 = undefined;
        for (needle, 0..) |b, idx| buf[idx] = std.ascii.toLower(b);
        return indexOfIgnoreCaseAsciiLower(haystack, buf[0..needle.len]);
    }
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var j: usize = 0;
        while (j < needle.len) : (j += 1) {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(needle[j])) break;
        } else {
            return i;
        }
    }
    return null;
}

const runtime = @import("runtime.zig");

pub const DateParts = struct { year: i32, month: u32, day: u32, hour: u32, min: u32, sec: u32 };

pub fn nowNs() i128 {
    return std.Io.Clock.real.now(runtime.process_io).toNanoseconds();
}

pub fn civilFromDays(days: i64) struct { year: i32, month: u32, day: u32 } {
    const z = days + 719468;
    const era = @divFloor(if (z >= 0) z else z - 146096, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = mp + if (mp < 10) @as(i64, 3) else @as(i64, -9);
    return .{ .year = @intCast(y + if (m <= 2) @as(i64, 1) else @as(i64, 0)), .month = @intCast(m), .day = @intCast(d) };
}

pub fn civilFromUnix(secs: i64) DateParts {
    const days = @divFloor(secs, 86400);
    const rem = @mod(secs, 86400);
    const ymd = civilFromDays(days);
    return .{
        .year = ymd.year,
        .month = ymd.month,
        .day = ymd.day,
        .hour = @intCast(@divFloor(rem, 3600)),
        .min = @intCast(@divFloor(@mod(rem, 3600), 60)),
        .sec = @intCast(@mod(rem, 60)),
    };
}

const testing = std.testing;

test "civilFromDays converts the Unix epoch correctly" {
    const parts = civilFromDays(0);
    try testing.expectEqual(@as(i32, 1970), parts.year);
    try testing.expectEqual(@as(u32, 1), parts.month);
    try testing.expectEqual(@as(u32, 1), parts.day);
}

test "civilFromUnix converts a known timestamp" {
    // 2024-01-15T12:10:45Z
    const parts = civilFromUnix(1705320645);
    try testing.expectEqual(@as(i32, 2024), parts.year);
    try testing.expectEqual(@as(u32, 1), parts.month);
    try testing.expectEqual(@as(u32, 15), parts.day);
    try testing.expectEqual(@as(u32, 12), parts.hour);
    try testing.expectEqual(@as(u32, 10), parts.min);
    try testing.expectEqual(@as(u32, 45), parts.sec);
}

test "civilFromDays handles a leap day" {
    // 2024-02-29 is 19782 days after the epoch.
    const parts = civilFromDays(19782);
    try testing.expectEqual(@as(i32, 2024), parts.year);
    try testing.expectEqual(@as(u32, 2), parts.month);
    try testing.expectEqual(@as(u32, 29), parts.day);
}

test "indexOfIgnoreCaseAsciiLower handles SIMD boundaries and non-letters" {
    try testing.expectEqual(@as(?usize, 0), indexOfIgnoreCaseAsciiLower("abc", ""));
    try testing.expectEqual(@as(?usize, null), indexOfIgnoreCaseAsciiLower("ab", "abc"));
    try testing.expectEqual(@as(?usize, 18), indexOfIgnoreCaseAsciiLower("012345678901234567PREVIEW line", "preview"));
    try testing.expectEqual(@as(?usize, 15), indexOfIgnoreCaseAsciiLower("xxxxxxxxxxxxxxxPreview", "preview"));
    try testing.expectEqual(@as(?usize, 17), indexOfIgnoreCaseAsciiLower("aaaaaaaaaaaaaaaaa123AbC", "123abc"));
    try testing.expectEqual(@as(?usize, null), indexOfIgnoreCaseAsciiLower("012345678901234567890123456789", "preview"));
}

test "indexOfFast and countByteFast handle SIMD boundaries" {
    try testing.expectEqual(@as(?usize, 0), indexOfFast("abc", ""));
    try testing.expectEqual(@as(?usize, null), indexOfFast("ab", "abc"));
    try testing.expectEqual(@as(?usize, 18), indexOfFast("012345678901234567needle!", "needle!"));
    try testing.expectEqual(@as(?usize, 15), indexOfFast("xxxxxxxxxxxxxxxneedle!", "needle!"));
    try testing.expectEqual(@as(?usize, null), indexOfFast("012345678901234567890123456789", "needle!"));
    try testing.expectEqual(@as(usize, 0), countByteFast("", '\n'));
    try testing.expectEqual(@as(usize, 3), countByteFast("a\n0123456789012345\nb\n", '\n'));
}
