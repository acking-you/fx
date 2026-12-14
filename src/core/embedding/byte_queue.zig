//! Owned bounded bytes crossing the native host/runtime boundary.
const std = @import("std");
const io_mod = @import("../shared/io.zig");

pub const Queue = struct {
    alloc: std.mem.Allocator,
    limit: usize,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    bytes: std.ArrayList(u8) = .empty,
    offset: usize = 0,
    closed: bool = false,

    pub fn init(alloc: std.mem.Allocator, limit: usize) Queue {
        return .{ .alloc = alloc, .limit = limit };
    }

    /// The owner must join producers and consumers before deinitialization.
    pub fn deinit(self: *Queue) void {
        std.crypto.secureZero(u8, self.bytes.allocatedSlice());
        self.bytes.deinit(self.alloc);
    }

    pub fn write(self: *Queue, value: []const u8) !void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.closed) return error.Closed;
        const available = self.bytes.items.len - self.offset;
        if (value.len > self.limit - available) return error.Backpressure;
        if (self.offset > 0) {
            @memmove(self.bytes.items[0..available], self.bytes.items[self.offset..]);
            self.bytes.shrinkRetainingCapacity(available);
            self.offset = 0;
        }
        try self.bytes.appendSlice(self.alloc, value);
        self.changed.broadcast(io);
    }

    /// fork(byok): writes all of `value`, waiting while the queue is full
    /// until a reader makes room or the queue closes. A value larger than the
    /// limit goes through in pieces, each as large as the room allows, so a
    /// frame of any size arrives intact for a reader that keeps reading.
    /// `error.Closed` means the queue closed first; a part of `value` may
    /// already be queued then. Writers must not interleave their values
    /// (the runtime's only writer is the JSON-RPC writer, which serializes
    /// frames).
    pub fn writeWait(self: *Queue, value: []const u8) error{ Closed, OutOfMemory }!void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var rest = value;
        while (true) {
            if (self.closed) return error.Closed;
            if (rest.len == 0) return;
            const pending = self.bytes.items.len - self.offset;
            if (pending >= self.limit) {
                self.changed.waitUncancelable(io, &self.mutex);
                continue;
            }
            if (self.offset > 0) {
                @memmove(self.bytes.items[0..pending], self.bytes.items[self.offset..]);
                self.bytes.shrinkRetainingCapacity(pending);
                self.offset = 0;
            }
            const count = @min(rest.len, self.limit - pending);
            try self.bytes.appendSlice(self.alloc, rest[0..count]);
            rest = rest[count..];
            self.changed.broadcast(io);
        }
    }

    pub fn read(self: *Queue, destination: []u8) !usize {
        if (destination.len == 0) return 0;
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (self.offset == self.bytes.items.len and !self.closed) {
            try self.changed.wait(io, &self.mutex);
        }
        const count = @min(destination.len, self.bytes.items.len - self.offset);
        @memcpy(destination[0..count], self.bytes.items[self.offset..][0..count]);
        self.offset += count;
        if (self.offset == self.bytes.items.len) {
            self.bytes.clearRetainingCapacity();
            self.offset = 0;
        }
        // A writer waiting for room (`writeWait`) may go on.
        if (count > 0) self.changed.broadcast(io);
        return count;
    }

    pub fn close(self: *Queue) void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.closed = true;
        self.changed.broadcast(io);
    }

    /// Stop admission immediately, discarding commands not yet consumed.
    pub fn abort(self: *Queue) void {
        const io = io_mod.getIo();
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.closed = true;
        std.crypto.secureZero(u8, self.bytes.allocatedSlice());
        self.bytes.clearRetainingCapacity();
        self.offset = 0;
        self.changed.broadcast(io);
    }
};

test "embedded queue enforces its bound and drains before EOF" {
    var queue = Queue.init(std.testing.allocator, 4);
    defer queue.deinit();
    try queue.write("abcd");
    try std.testing.expectError(error.Backpressure, queue.write("e"));
    var buffer: [2]u8 = undefined;
    try std.testing.expectEqual(2, try queue.read(&buffer));
    try std.testing.expectEqualStrings("ab", &buffer);
    try queue.write("ef");
    queue.close();
    try std.testing.expectError(error.Closed, queue.write("g"));
    try std.testing.expectEqual(2, try queue.read(&buffer));
    try std.testing.expectEqualStrings("cd", &buffer);
    try std.testing.expectEqual(2, try queue.read(&buffer));
    try std.testing.expectEqualStrings("ef", &buffer);
    try std.testing.expectEqual(0, try queue.read(&buffer));
}

test "embedded abort discards queued commands and wakes readers" {
    var queue = Queue.init(std.testing.allocator, 16);
    defer queue.deinit();
    try queue.write("queued command");
    queue.abort();
    var destination: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try queue.read(&destination));
    try std.testing.expectError(error.Closed, queue.write("new"));
}

test "fork(byok): a waiting write delivers a frame larger than the limit to a slow reader intact" {
    const limit = 64;
    var queue = Queue.init(std.testing.allocator, limit);
    defer queue.deinit();
    var frame: [limit * 5 + 7]u8 = undefined;
    for (&frame, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);
    const second = "second frame\n";

    const Writer = struct {
        fn run(q: *Queue, first: []const u8, next: []const u8) void {
            q.writeWait(first) catch unreachable;
            q.writeWait(next) catch unreachable;
            q.close();
        }
    };
    const thread = try std.Thread.spawn(.{}, Writer.run, .{ &queue, &frame, second });
    defer thread.join();

    var received: std.ArrayList(u8) = .empty;
    defer received.deinit(std.testing.allocator);
    var buffer: [5]u8 = undefined;
    while (true) {
        // A slow reader: the writer fills the queue and waits between reads.
        std.Thread.yield() catch {};
        const count = try queue.read(&buffer);
        if (count == 0) break;
        {
            const io = io_mod.getIo();
            queue.mutex.lockUncancelable(io);
            defer queue.mutex.unlock(io);
            try std.testing.expect(queue.bytes.items.len - queue.offset <= limit);
        }
        try received.appendSlice(std.testing.allocator, buffer[0..count]);
    }
    try std.testing.expectEqual(frame.len + second.len, received.items.len);
    try std.testing.expectEqualSlices(u8, &frame, received.items[0..frame.len]);
    try std.testing.expectEqualStrings(second, received.items[frame.len..]);
}

test "fork(byok): a write waiting for room ends with Closed when the queue is aborted" {
    var queue = Queue.init(std.testing.allocator, 4);
    defer queue.deinit();
    try queue.writeWait("abcd");
    const Writer = struct {
        fn run(q: *Queue, result: *?anyerror) void {
            q.writeWait("efgh") catch |err| {
                result.* = err;
            };
        }
    };
    var result: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Writer.run, .{ &queue, &result });
    queue.abort();
    thread.join();
    try std.testing.expectEqual(@as(?anyerror, error.Closed), result);
}
