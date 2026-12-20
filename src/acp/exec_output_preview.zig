//! fork(byok): the output preview of an ACP Unified Exec card
//! (`exec_command`, `write_stdin`). It keeps the newest visible text of a
//! command's two streams and the part of it no update has carried, so the
//! card sends its output at most once per `refresh_interval_ms` instead of
//! once per chunk. The caller owns the lock and the clock.

const std = @import("std");
const command_output_content = @import("../core/tooling/command_output_content.zig");

const Allocator = std.mem.Allocator;
const Stream = command_output_content.Stream;

/// The most visible text a card's preview keeps: its newest bytes.
pub const max_preview_bytes: usize = 64 * 1024;

/// The least time between two output updates of one card, except the last.
pub const refresh_interval_ms: u64 = 100;

const Sink = struct {
    alloc: Allocator,
    bytes: *std.ArrayList(u8),

    pub fn appendText(self: *Sink, text: []const u8) !void {
        try self.bytes.appendSlice(self.alloc, text);
    }

    pub fn finishLine(self: *Sink) !void {
        try self.bytes.append(self.alloc, '\n');
    }

    pub fn replaceLine(self: *Sink) !void {
        try self.bytes.append(self.alloc, '\r');
    }
};

pub const Preview = struct {
    bytes: std.ArrayList(u8) = .empty,
    decoders: [2]command_output_content.Decoder = .{ .{}, .{} },
    /// Set once the preview has dropped older text.
    truncated: bool = false,
    /// Trailing bytes of `bytes` that no delivered update carried.
    unsent_len: usize = 0,
    /// The stream that wrote the newest bytes.
    newest_stream: Stream = .stdout,
    /// When the card last tried an update, on the caller's clock.
    last_update_ms: ?u64 = null,

    pub fn deinit(self: *Preview, alloc: Allocator) void {
        self.bytes.deinit(alloc);
        self.* = undefined;
    }

    /// Decodes a chunk of `stream` and keeps its visible text.
    pub fn append(self: *Preview, alloc: Allocator, stream: Stream, raw: []const u8) !void {
        const visible = try decode(self, alloc, stream, raw);
        defer alloc.free(visible);
        try self.keep(alloc, stream, visible);
    }

    /// Keeps what both decoders held back at the end of the output, stdout
    /// first: a character the output cut, escaped.
    pub fn finish(self: *Preview, alloc: Allocator) !void {
        for ([_]Stream{ .stdout, .stderr }) |stream| {
            const visible = try finishDecoder(self, alloc, stream);
            defer alloc.free(visible);
            try self.keep(alloc, stream, visible);
        }
    }

    /// The newest text no delivered update carried: a suffix of `bytes`.
    pub fn unsent(self: *const Preview) []const u8 {
        return self.bytes.items[self.bytes.items.len - self.unsent_len ..];
    }

    /// Records an update tried at `now_ms`; only one that was sent clears
    /// what is unsent, so a failed one is retried with the next.
    pub fn markUpdate(self: *Preview, now_ms: u64, sent: bool) void {
        self.last_update_ms = now_ms;
        if (sent) self.unsent_len = 0;
    }

    fn keep(self: *Preview, alloc: Allocator, stream: Stream, visible: []const u8) !void {
        if (visible.len == 0) return;
        try appendVisible(self, alloc, visible);
        self.unsent_len = @min(self.unsent_len + visible.len, self.bytes.items.len);
        self.newest_stream = stream;
    }
};

/// Whether a card with `unsent_len` bytes to send, whose last update was at
/// `last_update_ms`, sends one at `now_ms`: it has text and either sent none
/// yet or waited `refresh_interval_ms`. Pure: plain integers, no clock.
pub fn refreshDue(unsent_len: usize, last_update_ms: ?u64, now_ms: u64) bool {
    if (unsent_len == 0) return false;
    const last = last_update_ms orelse return true;
    return now_ms -| last >= refresh_interval_ms;
}

fn decode(preview: *Preview, alloc: Allocator, stream: Stream, raw: []const u8) ![]u8 {
    var visible: std.ArrayList(u8) = .empty;
    errdefer visible.deinit(alloc);
    var sink = Sink{ .alloc = alloc, .bytes = &visible };
    try preview.decoders[@backingInt(stream)].append(raw, &sink);
    return visible.toOwnedSlice(alloc);
}

fn finishDecoder(preview: *Preview, alloc: Allocator, stream: Stream) ![]u8 {
    var visible: std.ArrayList(u8) = .empty;
    errdefer visible.deinit(alloc);
    var sink = Sink{ .alloc = alloc, .bytes = &visible };
    try preview.decoders[@backingInt(stream)].finish(&sink);
    return visible.toOwnedSlice(alloc);
}

fn appendVisible(preview: *Preview, alloc: Allocator, chunk: []const u8) !void {
    if (chunk.len >= max_preview_bytes) {
        preview.bytes.clearRetainingCapacity();
        var start = chunk.len - max_preview_bytes;
        while (start < chunk.len and isUtf8Continuation(chunk[start])) : (start += 1) {}
        try preview.bytes.appendSlice(alloc, chunk[start..]);
        preview.truncated = true;
        return;
    }
    const overflow = preview.bytes.items.len +| chunk.len -| max_preview_bytes;
    if (overflow > 0) {
        var drop = overflow;
        while (drop < preview.bytes.items.len and isUtf8Continuation(preview.bytes.items[drop])) : (drop += 1) {}
        @memmove(
            preview.bytes.items[0 .. preview.bytes.items.len - drop],
            preview.bytes.items[drop..],
        );
        preview.bytes.items.len -= drop;
        preview.truncated = true;
    }
    try preview.bytes.appendSlice(alloc, chunk);
}

fn isUtf8Continuation(byte: u8) bool {
    return byte & 0xc0 == 0x80;
}

test "refreshDue sends the first output at once and then once per interval" {
    const Case = struct { unsent: usize, last: ?u64, now: u64, due: bool };
    const cases = [_]Case{
        .{ .unsent = 0, .last = null, .now = 0, .due = false },
        .{ .unsent = 0, .last = 0, .now = 1_000, .due = false },
        .{ .unsent = 1, .last = null, .now = 0, .due = true },
        .{ .unsent = 1, .last = 0, .now = 99, .due = false },
        .{ .unsent = 1, .last = 0, .now = 100, .due = true },
        .{ .unsent = 1, .last = 500, .now = 500, .due = false },
        // A clock that went back sends nothing until the interval passes.
        .{ .unsent = 1, .last = 500, .now = 400, .due = false },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.due, refreshDue(case.unsent, case.last, case.now));
    }
}

test "a preview's unsent text stays a valid suffix past the cap" {
    const alloc = std.testing.allocator;
    var preview = Preview{};
    defer preview.deinit(alloc);
    // One stream of 3-byte characters, cut into uneven chunks that split
    // characters; an update between some of them clears what was unsent.
    const text = try alloc.alloc(u8, 3 * 30_000);
    defer alloc.free(text);
    for (0..30_000) |index| @memcpy(text[index * 3 ..][0..3], "\u{4e2d}");
    var offset: usize = 0;
    var appended: usize = 0;
    var round: usize = 0;
    while (appended < 3 * max_preview_bytes) : (round += 1) {
        const size = @min(1 + (round * 7919) % 4_000, text.len - offset);
        try preview.append(alloc, .stdout, text[offset..][0..size]);
        offset = (offset + size) % text.len;
        appended += size;
        if (round % 5 == 0) preview.markUpdate(round, true);
        const unsent = preview.unsent();
        try std.testing.expect(unsent.len <= preview.bytes.items.len);
        try std.testing.expect(std.mem.endsWith(u8, preview.bytes.items, unsent));
        try std.testing.expect(std.unicode.utf8ValidateSlice(preview.bytes.items));
        try std.testing.expect(std.unicode.utf8ValidateSlice(unsent));
    }
    try std.testing.expect(preview.truncated);
    try std.testing.expect(preview.bytes.items.len <= max_preview_bytes);
    try std.testing.expect(std.mem.find(u8, preview.bytes.items, "\\x") == null);

    var single = Preview{};
    defer single.deinit(alloc);
    const long = try alloc.alloc(u8, max_preview_bytes + 10);
    defer alloc.free(long);
    @memset(long, 'x');
    try single.append(alloc, .stderr, long);
    try std.testing.expectEqualStrings(single.bytes.items, single.unsent());
    try std.testing.expectEqual(Stream.stderr, single.newest_stream);
}

test "ACP command output preview repairs split and invalid UTF-8" {
    const alloc = std.testing.allocator;
    var preview = Preview{};
    defer preview.deinit(alloc);

    const partial = try decode(&preview, alloc, .stdout, "\xe4\xb8");
    defer alloc.free(partial);
    try std.testing.expectEqual(@as(usize, 0), partial.len);

    const completed = try decode(&preview, alloc, .stdout, "\xad\xff");
    defer alloc.free(completed);
    try std.testing.expectEqualStrings("中\\xff", completed);
    try std.testing.expect(std.unicode.utf8ValidateSlice(completed));
    try appendVisible(&preview, alloc, completed);
    var notification: std.Io.Writer.Allocating = .init(alloc);
    defer notification.deinit();
    try @import("types.zig").writeCommandOutputUpdate(
        &notification.writer,
        "call_utf8",
        "stdout",
        completed,
        preview.bytes.items,
        preview.truncated,
    );
    var parsed = try std.json.parseFromSlice(
        std.json.Value,
        alloc,
        notification.written(),
        .{},
    );
    defer parsed.deinit();

    const trailing = try decode(&preview, alloc, .stderr, "\xe4");
    defer alloc.free(trailing);
    try std.testing.expectEqual(@as(usize, 0), trailing.len);
    const flushed = try finishDecoder(&preview, alloc, .stderr);
    defer alloc.free(flushed);
    try std.testing.expectEqualStrings("\\xe4", flushed);
    try std.testing.expect(std.unicode.utf8ValidateSlice(flushed));
}

test "ACP command output preview truncates only at UTF-8 boundaries" {
    const alloc = std.testing.allocator;
    var preview = Preview{};
    defer preview.deinit(alloc);
    const repeated_len = ((max_preview_bytes / 3) + 2) * 3;
    const repeated = try alloc.alloc(u8, repeated_len);
    defer alloc.free(repeated);
    var index: usize = 0;
    while (index < repeated.len) : (index += 3) {
        @memcpy(repeated[index .. index + 3], "中");
    }
    try appendVisible(&preview, alloc, repeated);
    try std.testing.expect(preview.truncated);
    try std.testing.expect(preview.bytes.items.len <= max_preview_bytes);
    try std.testing.expect(std.unicode.utf8ValidateSlice(preview.bytes.items));
}
