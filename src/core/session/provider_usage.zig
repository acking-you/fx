//! fork(byok): the provider-neutral usage summary `fx/provider/usage`
//! answers with. It holds only aggregates: counters and the share of each
//! account limit window left, never a token. Limits come from upstream's
//! usage snapshot (`usage/codex.zig` windows), mapped by `windowRemaining`.
const std = @import("std");
const codex_usage = @import("../../usage/codex.zig");

pub const WindowKind = enum {
    five_hour,
    weekly,
    daily,
    monthly,
    unknown,

    /// The window a limit of `seconds` is: about five hours, a day, a week,
    /// or four weeks and more. Anything else is `unknown`.
    pub fn ofSeconds(seconds: i64) WindowKind {
        if (seconds == 5 * 60 * 60) return .five_hour;
        if (seconds == 24 * 60 * 60) return .daily;
        if (seconds == 7 * 24 * 60 * 60) return .weekly;
        if (seconds >= 28 * 24 * 60 * 60) return .monthly;
        return .unknown;
    }
};

pub const WindowRemaining = struct {
    kind: WindowKind = .unknown,
    remaining_percent: u8 = 0,
};

/// The share of `window` left: 100 minus its used percent, rounded and
/// clamped to 0..100. Null for a window the provider reported malformed.
pub fn windowRemaining(window: codex_usage.Window) ?WindowRemaining {
    if (!std.math.isFinite(window.used_percent) or window.window_seconds < 0) return null;
    const used = std.math.clamp(@round(window.used_percent), 0, 100);
    return .{ .kind = WindowKind.ofSeconds(window.window_seconds), .remaining_percent = @intFromFloat(100 - used) };
}

pub const Summary = struct {
    /// The provider's wire id (`provider_control.providerToWire`).
    provider: []const u8 = "gateway",
    /// The credential source's wire name, or null.
    credential_source: ?[]const u8 = null,
    account_id_present: bool = false,
    input_tokens: u64 = 0,
    output_tokens: u64 = 0,
    total_tokens: u64 = 0,
    request_count: u64 = 0,
    context_used: u64 = 0,
    context_total: ?u64 = null,
    primary_limit: ?WindowRemaining = null,
    secondary_limit: ?WindowRemaining = null,

    pub fn setCounters(self: *Summary, input_tokens: u64, output_tokens: u64, request_count: u64) void {
        self.input_tokens = input_tokens;
        self.output_tokens = output_tokens;
        self.total_tokens = input_tokens +| output_tokens;
        self.request_count = request_count;
        self.context_used = input_tokens;
    }

    /// Overlays a Codex limit's windows.
    pub fn overlayLimit(self: *Summary, limit: codex_usage.Limit) void {
        self.primary_limit = if (limit.primary) |window| windowRemaining(window) else null;
        self.secondary_limit = if (limit.secondary) |window| windowRemaining(window) else null;
    }

    pub fn writeJson(self: Summary, writer: *std.Io.Writer) !void {
        try writer.writeAll("{\"kind\":\"provider_usage\",\"schemaVersion\":1,\"snapshot\":{\"provider\":");
        try std.json.Stringify.value(self.provider, .{}, writer);
        try writer.writeAll(",\"credentialSource\":");
        if (self.credential_source) |source| {
            try std.json.Stringify.value(source, .{}, writer);
        } else try writer.writeAll("null");
        try writer.print(",\"accountIdPresent\":{s},\"inputTokens\":{d},\"outputTokens\":{d},\"totalTokens\":{d},\"requestCount\":{d},\"contextUsed\":{d},\"contextTotal\":", .{
            if (self.account_id_present) "true" else "false",
            self.input_tokens,
            self.output_tokens,
            self.total_tokens,
            self.request_count,
            self.context_used,
        });
        if (self.context_total) |total| {
            try writer.print("{d}", .{total});
        } else try writer.writeAll("null");
        try writeLimitJson(writer, "primaryLimit", self.primary_limit);
        try writeLimitJson(writer, "secondaryLimit", self.secondary_limit);
        try writer.writeAll("}}");
    }
};

fn writeLimitJson(writer: *std.Io.Writer, field: []const u8, window: ?WindowRemaining) !void {
    try writer.print(",\"{s}\":", .{field});
    if (window) |value| {
        try writer.writeAll("{\"kind\":");
        try std.json.Stringify.value(@tagName(value.kind), .{}, writer);
        try writer.print(",\"remainingPercent\":{d}}}", .{value.remaining_percent});
    } else {
        try writer.writeAll("null");
    }
}

test "provider usage maps Codex windows to remaining shares" {
    try std.testing.expectEqual(WindowKind.five_hour, WindowKind.ofSeconds(18000));
    try std.testing.expectEqual(WindowKind.daily, WindowKind.ofSeconds(86400));
    try std.testing.expectEqual(WindowKind.weekly, WindowKind.ofSeconds(604800));
    try std.testing.expectEqual(WindowKind.monthly, WindowKind.ofSeconds(2419200));
    try std.testing.expectEqual(WindowKind.unknown, WindowKind.ofSeconds(3600));
    const remaining = windowRemaining(.{ .used_percent = 11.6, .window_seconds = 18000 }).?;
    try std.testing.expectEqual(WindowKind.five_hour, remaining.kind);
    try std.testing.expectEqual(@as(u8, 88), remaining.remaining_percent);
    try std.testing.expectEqual(@as(u8, 0), windowRemaining(.{ .used_percent = 140, .window_seconds = 604800 }).?.remaining_percent);
    try std.testing.expect(windowRemaining(.{ .used_percent = std.math.nan(f64), .window_seconds = 1 }) == null);
}

test "provider usage JSON holds aggregates only" {
    var summary: Summary = .{ .provider = "codex", .credential_source = "chatgpt_subscription", .account_id_present = true, .context_total = 272000 };
    summary.setCounters(1200, 800, 2);
    summary.overlayLimit(.{ .name = "codex", .primary = .{ .used_percent = 12, .window_seconds = 18000 }, .secondary = .{ .used_percent = 35, .window_seconds = 604800 } });
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try summary.writeJson(&out.writer);
    try std.testing.expectEqualStrings(
        "{\"kind\":\"provider_usage\",\"schemaVersion\":1,\"snapshot\":{\"provider\":\"codex\",\"credentialSource\":\"chatgpt_subscription\",\"accountIdPresent\":true,\"inputTokens\":1200,\"outputTokens\":800,\"totalTokens\":2000,\"requestCount\":2,\"contextUsed\":1200,\"contextTotal\":272000,\"primaryLimit\":{\"kind\":\"five_hour\",\"remainingPercent\":88},\"secondaryLimit\":{\"kind\":\"weekly\",\"remainingPercent\":65}}}",
        out.written(),
    );
}
