//! fork(byok): one bounded, cancelable JSON POST for the local web search
//! executors (`openai_codex_search.zig`, `configured_responses_search.zig`).
//! The request runs on the shared open job, so a cancel or the deadline ends
//! it without waiting on the socket.
const std = @import("std");
const gateway_client = @import("client.zig");
const secret = @import("../core/auth/secret.zig");

const Allocator = std.mem.Allocator;

pub const max_extra_headers = 4;

pub const PostOptions = struct {
    url: []const u8,
    bearer: []const u8,
    /// Sent after content type and authorization; at most `max_extra_headers`.
    extra_headers: []const std.http.Header = &.{},
    payload: []const u8,
    cancel_flag: *std.atomic.Value(bool),
    deadline: std.Io.Clock.Timestamp,
    max_response_bytes: usize,
};

pub const Response = struct {
    status: std.http.Status,
    body: []u8,

    pub fn deinit(self: *Response, alloc: Allocator) void {
        secret.zeroAndFree(alloc, self.body);
        self.* = undefined;
    }
};

pub fn postJson(alloc: Allocator, options: PostOptions) !Response {
    if (options.extra_headers.len > max_extra_headers) return error.TooManySearchHeaders;
    var operation = Operation{ .alloc = alloc, .options = options };
    return gateway_client.runBoundedHttpOperation(
        Response,
        alloc,
        options.cancel_flag,
        options.deadline,
        &operation,
    );
}

const Operation = struct {
    alloc: Allocator,
    options: PostOptions,

    pub fn run(self: *@This()) !Response {
        const auth_header = try secret.allocPrint(self.alloc, "Bearer {s}", .{self.options.bearer});
        defer secret.zeroAndFree(self.alloc, auth_header);
        const headers: std.http.Client.Request.Headers = .{
            .user_agent = .{ .override = gateway_client.user_agent },
            .accept_encoding = .omit,
            .content_type = .{ .override = "application/json" },
            .authorization = .{ .override = auth_header },
        };
        var extra: [max_extra_headers + 1]std.http.Header = undefined;
        extra[0] = .{ .name = "accept", .value = "application/json" };
        @memcpy(extra[1 .. 1 + self.options.extra_headers.len], self.options.extra_headers);
        const body_buffer = try self.alloc.alloc(u8, self.options.max_response_bytes + 1);
        defer secret.zeroAndFree(self.alloc, body_buffer);
        var response_writer = std.Io.Writer.fixed(body_buffer);
        const result = gateway_client.fetchWholeBodyOnOpenJob(.{
            .location = .{ .url = self.options.url },
            .method = .POST,
            .payload = self.options.payload,
            .headers = headers,
            .extra_headers = extra[0 .. 1 + self.options.extra_headers.len],
            .response_writer = &response_writer,
            .redirect_behavior = .unhandled,
        }) catch |err| switch (err) {
            error.WriteFailed => return error.WebSearchResponseTooLarge,
            else => return err,
        };
        const body = response_writer.buffered();
        if (body.len > self.options.max_response_bytes) return error.WebSearchResponseTooLarge;
        return .{ .status = result.status, .body = try self.alloc.dupe(u8, body) };
    }
};

test "search POST refuses more headers than it carries" {
    var cancel = std.atomic.Value(bool).init(false);
    const headers: [max_extra_headers + 1]std.http.Header = @splat(.{ .name = "a", .value = "b" });
    try std.testing.expectError(error.TooManySearchHeaders, postJson(std.testing.allocator, .{
        .url = "http://127.0.0.1:1/search",
        .bearer = "token",
        .extra_headers = &headers,
        .payload = "{}",
        .cancel_flag = &cancel,
        .deadline = std.Io.Clock.Timestamp.fromNow(@import("../core/shared/io.zig").getIo(), .{ .clock = .awake, .raw = .fromMilliseconds(1000) }),
        .max_response_bytes = 16,
    }));
}
