//! fork(byok): the `fxtool` helper program, as the build embedded it for this
//! target (`build.zig` `attachFxtool`). Empty where the bridge does not run.
const std = @import("std");
const builtin = @import("builtin");

pub const bytes: []const u8 = @import("fxtool_blob").bytes;

/// Whether this build carries the helper, so CodeMode can run here.
pub fn available() bool {
    return bytes.len > 0;
}

test "the build embeds the fxtool helper where the bridge runs, as a small program" {
    const os = builtin.target.os.tag;
    if (os != .linux and !os.isDarwin() and os != .windows) {
        try std.testing.expect(!available());
        return;
    }
    errdefer std.debug.print("fxtool blob: {d} bytes, starts {x}\n", .{ bytes.len, bytes[0..@min(bytes.len, 4)] });
    try std.testing.expect(available());
    // About 480 KB built here for Windows; a Windows host's own build is larger.
    try std.testing.expect(bytes.len < 768 * 1024);
    const magic: []const u8 = switch (os) {
        .linux => "\x7fELF",
        .windows => "MZ",
        else => "\xcf\xfa\xed\xfe",
    };
    try std.testing.expect(std.mem.startsWith(u8, bytes, magic));
}
