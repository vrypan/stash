const cmd = @import("cmd.zig");
const lib = @import("completion");

pub fn generateBash(writer: anytype) !void {
    return lib.generateBash(writer, cmd.application);
}

pub fn generateZsh(writer: anytype) !void {
    return lib.generateZsh(writer, cmd.application);
}

pub fn generateFish(writer: anytype) !void {
    return lib.generateFish(writer, cmd.application);
}
