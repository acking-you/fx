//! fork(byok): device authorization for Codex and Grok sign-in. Session
//! identity and persistence stay with each provider (`chatgpt_oauth`,
//! `grok_oauth`); this module owns the requests, polling, and wire checks.
//! The device code is requested on the sign-in worker
//! (`SignInRuntime.startPreparing`), so the caller never waits on it.
const testing_allocator = @import("../shared/testing_allocator.zig");
const std = @import("std");
const io_mod = @import("../shared/io.zig");
const login_flow = @import("login_flow.zig");
const oauth = @import("oauth.zig");
const oauth_transport = @import("oauth_transport.zig");
const secret = @import("secret.zig");
const Allocator = std.mem.Allocator;

pub const Protocol = enum { codex, grok };

pub const Config = struct {
    protocol: Protocol,
    issuer: []const u8,
    token_endpoint: []const u8,
    client_id: []const u8,
    scope: []const u8 = "",
};

/// Owned by the sign-in's deps (`deinitContext`). The poll fields are set
/// by `prepareLogin` on the worker before the first poll.
pub const Context = struct {
    protocol: Protocol,
    issuer: []u8,
    token_endpoint: []u8,
    client_id: []u8,
    scope: []u8,
    user_code: []u8 = &.{},
    poll_endpoint: []u8 = &.{},
    redirect_uri: []u8 = &.{},
};

pub fn createContext(alloc: Allocator, config: Config) !*Context {
    const issuer = try alloc.dupe(u8, std.mem.trimEnd(u8, config.issuer, "/"));
    errdefer alloc.free(issuer);
    const token_endpoint = try alloc.dupe(u8, config.token_endpoint);
    errdefer alloc.free(token_endpoint);
    const client_id = try alloc.dupe(u8, config.client_id);
    errdefer alloc.free(client_id);
    const scope = try alloc.dupe(u8, config.scope);
    errdefer alloc.free(scope);
    const context = try alloc.create(Context);
    context.* = .{ .protocol = config.protocol, .issuer = issuer, .token_endpoint = token_endpoint, .client_id = client_id, .scope = scope };
    return context;
}

pub fn deinitContext(raw: ?*anyopaque, alloc: Allocator) void {
    const context: *Context = @ptrCast(@alignCast(raw.?));
    alloc.free(context.issuer);
    alloc.free(context.token_endpoint);
    alloc.free(context.client_id);
    alloc.free(context.scope);
    secret.zeroAndFree(alloc, context.user_code);
    alloc.free(context.poll_endpoint);
    alloc.free(context.redirect_uri);
    alloc.destroy(context);
}

/// `login_flow.PrepareSignInFn`: requests the device code. On the sign-in
/// worker; `transport` is cancellable by the sign-in's cancel.
pub fn prepareLogin(raw: ?*anyopaque, alloc: Allocator, transport: oauth_transport.Provider) !login_flow.PreparedLogin {
    const context: *Context = @ptrCast(@alignCast(raw.?));
    const issuer = context.issuer;
    const request_url = try alloc.print("{s}{s}", .{ issuer, switch (context.protocol) {
        .codex => "/api/accounts/deviceauth/usercode",
        .grok => "/oauth2/device/code",
    } });
    errdefer alloc.free(request_url);
    var body: std.Io.Writer.Allocating = .init(alloc);
    defer body.deinit();
    switch (context.protocol) {
        .codex => std.json.Stringify.value(.{ .client_id = context.client_id }, .{}, &body.writer) catch return error.OutOfMemory,
        .grok => writeForm(&body.writer, &.{ .{ "client_id", context.client_id }, .{ "scope", context.scope }, .{ "referrer", "grok-build" } }) catch return error.OutOfMemory,
    }
    var response = try transport.execute(alloc, .{
        .method = if (context.protocol == .codex) .post_json else .post_form,
        .url = request_url,
        .payload = body.written(),
        .deadline = .fromNow(io_mod.getIo(), .{ .clock = .awake, .raw = .fromMilliseconds(oauth_transport.default_request_timeout_ms) }),
    });
    defer response.deinit(alloc);
    if (response.disposition != .accepted) return if (response.status == 404) error.DeviceLoginUnavailable else error.DeviceCodeRequestFailed;
    var parsed = try parseResponse(alloc, response.body);
    defer parsed.deinit();
    const root = parsed.value;
    const code = try requiredString(root, if (context.protocol == .codex) "device_auth_id" else "device_code");
    const user_code = if (context.protocol == .codex and root.object.get("user_code") == null)
        try requiredString(root, "usercode")
    else
        try requiredString(root, "user_code");
    if (user_code.len > 128) return error.InvalidDeviceCodeResponse;
    for (user_code) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '-') return error.InvalidDeviceCodeResponse;
    const verification_uri = if (context.protocol == .codex)
        try alloc.print("{s}/codex/device", .{issuer})
    else
        try alloc.dupe(u8, try requiredString(root, "verification_uri"));
    errdefer alloc.free(verification_uri);
    try validateVerificationUri(verification_uri);
    const complete_uri: []u8 = if (root.object.get("verification_uri_complete")) |value|
        (if (value == .null) try completeUri(alloc, verification_uri, user_code) else try alloc.dupe(u8, try string(value)))
    else
        try completeUri(alloc, verification_uri, user_code);
    errdefer alloc.free(complete_uri);
    try validateVerificationUri(complete_uri);
    const expires = if (context.protocol == .codex) 15 * 60 else try positiveInteger(root, "expires_in", null);
    const interval = try positiveInteger(root, "interval", 5);
    _ = try oauth.expiryTimestampMs(io_mod.milliTimestamp(), expires);
    _ = try std.math.mul(i64, interval, std.time.ms_per_s);

    const poll_endpoint = if (context.protocol == .codex)
        try alloc.print("{s}/api/accounts/deviceauth/token", .{issuer})
    else
        try alloc.dupe(u8, context.token_endpoint);
    errdefer alloc.free(poll_endpoint);
    const redirect_uri = try alloc.print("{s}/deviceauth/callback", .{issuer});
    errdefer alloc.free(redirect_uri);
    const context_user_code = try alloc.dupe(u8, user_code);
    errdefer secret.zeroAndFree(alloc, context_user_code);
    const metadata_issuer = try alloc.dupe(u8, issuer);
    errdefer alloc.free(metadata_issuer);
    const token_endpoint = try alloc.dupe(u8, context.token_endpoint);
    errdefer alloc.free(token_endpoint);
    const device_code = try alloc.dupe(u8, code);
    errdefer secret.zeroAndFree(alloc, device_code);
    const display_code = try alloc.dupe(u8, user_code);
    errdefer alloc.free(display_code);
    const client_id = try alloc.dupe(u8, context.client_id);
    errdefer alloc.free(client_id);

    secret.zeroAndFree(alloc, context.user_code);
    alloc.free(context.poll_endpoint);
    alloc.free(context.redirect_uri);
    context.user_code = context_user_code;
    context.poll_endpoint = poll_endpoint;
    context.redirect_uri = redirect_uri;
    return .{
        .metadata = .{
            .issuer = metadata_issuer,
            .device_authorization_endpoint = request_url,
            .token_endpoint = token_endpoint,
        },
        .device = .{
            .device_code = device_code,
            .user_code = display_code,
            .verification_uri = verification_uri,
            .verification_uri_complete = complete_uri,
            .expires_in = expires,
            .interval = interval,
        },
        .client_id = client_id,
    };
}

fn completeUri(alloc: Allocator, verification_uri: []const u8, user_code: []const u8) ![]u8 {
    const separator: []const u8 = if (std.mem.findScalar(u8, verification_uri, '?') == null) "?" else "&";
    return alloc.print("{s}{s}user_code={s}", .{ verification_uri, separator, user_code });
}

/// `LoginPollDeps.poll_device_token` for a device sign-in.
pub fn poll(
    raw: ?*anyopaque,
    alloc: Allocator,
    transport: oauth_transport.Provider,
    metadata: oauth.Metadata,
    client_id: []const u8,
    device_code: []const u8,
    cancel_flag: *std.atomic.Value(bool),
    deadline: std.Io.Clock.Timestamp,
) !oauth.PollResult {
    if (cancel_flag.load(.seq_cst)) return error.Cancelled;
    const context: *Context = @ptrCast(@alignCast(raw.?));
    var body: std.Io.Writer.Allocating = .init(alloc);
    defer {
        std.crypto.secureZero(u8, @constCast(body.written()));
        body.deinit();
    }
    switch (context.protocol) {
        // An allocating writer fails only when its allocation does.
        .codex => std.json.Stringify.value(.{ .device_auth_id = device_code, .user_code = context.user_code }, .{}, &body.writer) catch return error.OutOfMemory,
        .grok => writeForm(&body.writer, &.{ .{ "grant_type", "urn:ietf:params:oauth:grant-type:device_code" }, .{ "device_code", device_code }, .{ "client_id", client_id } }) catch return error.OutOfMemory,
    }
    var response = try transport.execute(alloc, .{
        .method = if (context.protocol == .codex) .post_json else .post_form,
        .url = context.poll_endpoint,
        .payload = body.written(),
        .cancel_flag = cancel_flag,
        .deadline = deadline,
    });
    defer response.deinit(alloc);
    if (cancel_flag.load(.seq_cst)) return error.Cancelled;
    if (response.disposition != .accepted) {
        if (context.protocol == .codex and (response.status == 403 or response.status == 404)) return .pending;
        var parsed = try parseResponse(alloc, response.body);
        defer parsed.deinit();
        const code = try requiredString(parsed.value, "error");
        if (std.mem.eql(u8, code, "authorization_pending")) return .pending;
        if (std.mem.eql(u8, code, "slow_down")) return .slow_down;
        if (std.mem.eql(u8, code, "access_denied")) return error.DeviceAuthorizationDenied;
        if (std.mem.eql(u8, code, "expired_token")) return error.DeviceCodeExpired;
        return error.DeviceTokenRequestFailed;
    }
    if (context.protocol == .grok) return .{ .success = try parseTokens(alloc, response.body) };

    // Codex issues an authorization code and PKCE verifier, which are then
    // exchanged against its ordinary token endpoint without a local callback.
    var parsed = try parseResponse(alloc, response.body);
    defer parsed.deinit();
    var exchange_body: std.Io.Writer.Allocating = .init(alloc);
    defer {
        std.crypto.secureZero(u8, @constCast(exchange_body.written()));
        exchange_body.deinit();
    }
    const authorization_code = try requiredString(parsed.value, "authorization_code");
    const code_verifier = try requiredString(parsed.value, "code_verifier");
    writeForm(&exchange_body.writer, &.{
        .{ "grant_type", "authorization_code" },
        .{ "client_id", client_id },
        .{ "code", authorization_code },
        .{ "code_verifier", code_verifier },
        .{ "redirect_uri", context.redirect_uri },
    }) catch return error.OutOfMemory;
    var exchanged = try transport.execute(alloc, .{ .method = .post_form, .url = metadata.token_endpoint, .payload = exchange_body.written(), .cancel_flag = cancel_flag, .deadline = deadline });
    defer exchanged.deinit(alloc);
    if (exchanged.disposition != .accepted) return error.DeviceTokenExchangeFailed;
    return .{ .success = try parseTokens(alloc, exchanged.body) };
}

fn parseResponse(alloc: Allocator, bytes: []const u8) !std.json.Parsed(std.json.Value) {
    if (bytes.len > 1024 * 1024) return error.InvalidDeviceCodeResponse;
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, bytes, .{});
    if (parsed.value != .object) {
        parsed.deinit();
        return error.InvalidDeviceCodeResponse;
    }
    return parsed;
}

fn string(value: std.json.Value) ![]const u8 {
    if (value != .string or value.string.len == 0 or value.string.len > 16 * 1024) return error.InvalidDeviceCodeResponse;
    return value.string;
}

fn requiredString(root: std.json.Value, name: []const u8) ![]const u8 {
    return string(root.object.get(name) orelse return error.InvalidDeviceCodeResponse);
}

fn positiveInteger(root: std.json.Value, name: []const u8, default: ?i64) !i64 {
    const value = root.object.get(name) orelse return default orelse error.InvalidDeviceCodeResponse;
    if (value == .null) return default orelse error.InvalidDeviceCodeResponse;
    const number = switch (value) {
        .integer => value.integer,
        .string => std.fmt.parseInt(i64, std.mem.trim(u8, value.string, " \t"), 10) catch return error.InvalidDeviceCodeResponse,
        else => return error.InvalidDeviceCodeResponse,
    };
    if (number <= 0) return error.InvalidDeviceCodeResponse;
    return number;
}

fn validateVerificationUri(value: []const u8) !void {
    for (value) |byte| if (byte < 0x21 or byte == 0x7f) return error.InvalidDeviceVerificationUri;
    const uri = std.Uri.parse(value) catch return error.InvalidDeviceVerificationUri;
    if (uri.host == null or uri.user != null or uri.password != null) return error.InvalidDeviceVerificationUri;
    if (std.mem.eql(u8, uri.scheme, "https")) return;
    // fork(byok): a page the user is sent to sign in stays on https; only a
    // loopback host (the tests' local fixtures) may use http.
    if (!std.mem.eql(u8, uri.scheme, "http")) return error.InvalidDeviceVerificationUri;
    var host_buffer: [256]u8 = undefined;
    const host = uri.host.?.toRaw(&host_buffer) catch return error.InvalidDeviceVerificationUri;
    if (!isLoopbackHost(host)) return error.InvalidDeviceVerificationUri;
}

fn isLoopbackHost(host: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(host, "localhost") or std.mem.eql(u8, host, "[::1]")) return true;
    const ip4 = std.Io.net.Ip4Address.parse(host, 0) catch return false;
    return ip4.bytes[0] == 127;
}

test "fork(byok): a device verification page is https unless it is a loopback fixture" {
    try validateVerificationUri("https://accounts.example/device");
    try validateVerificationUri("http://127.0.0.1:4100/device");
    try validateVerificationUri("http://localhost:4100/device");
    try std.testing.expectError(error.InvalidDeviceVerificationUri, validateVerificationUri("http://accounts.example/device"));
    try std.testing.expectError(error.InvalidDeviceVerificationUri, validateVerificationUri("http://127.example/device"));
    try std.testing.expectError(error.InvalidDeviceVerificationUri, validateVerificationUri("ftp://accounts.example/device"));
}

fn parseTokens(alloc: Allocator, bytes: []const u8) !oauth.TokenSet {
    var parsed = try parseResponse(alloc, bytes);
    defer parsed.deinit();
    const access = try alloc.dupe(u8, try requiredString(parsed.value, "access_token"));
    errdefer secret.zeroAndFree(alloc, access);
    const refresh = try alloc.dupe(u8, try requiredString(parsed.value, "refresh_token"));
    errdefer secret.zeroAndFree(alloc, refresh);
    return .{ .access_token = access, .refresh_token = refresh, .expires_in = try positiveInteger(parsed.value, "expires_in", 3600), .scope = &.{}, .token_type = &.{} };
}

fn writeForm(writer: *std.Io.Writer, fields: []const [2][]const u8) !void {
    const hex = "0123456789ABCDEF";
    for (fields, 0..) |field, index| {
        if (index > 0) try writer.writeByte('&');
        for (field, 0..) |part, part_index| {
            if (part_index > 0) try writer.writeByte('=');
            for (part) |byte| {
                if (std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte == '.' or byte == '~') {
                    try writer.writeByte(byte);
                } else {
                    try writer.writeAll(&.{ '%', hex[byte >> 4], hex[byte & 0xf] });
                }
            }
        }
    }
}

const TestTransport = struct {
    protocol: Protocol,
    calls: usize = 0,
    failure: ?[]const u8 = null,

    fn execute(raw: ?*anyopaque, alloc: Allocator, request: oauth_transport.Request) !oauth_transport.Response {
        const self: *TestTransport = @ptrCast(@alignCast(raw.?));
        const call = self.calls;
        self.calls += 1;
        var status: u16 = 200;
        const body: []const u8 = body: {
            if (call == 0) break :body switch (self.protocol) {
                .codex => "{\"device_auth_id\":\"private-id\",\"usercode\":\"CODE-1234\",\"interval\":\"1\"}",
                .grok => "{\"device_code\":\"private-id\",\"user_code\":\"CODE-1234\",\"verification_uri\":\"https://accounts.example/device\",\"verification_uri_complete\":\"https://accounts.example/device?user_code=CODE-1234\",\"expires_in\":900,\"interval\":1}",
            };
            if (self.failure) |failure| {
                status = 400;
                break :body failure;
            }
            if (call == 1) {
                status = if (self.protocol == .codex) 403 else 400;
                break :body "{\"error\":\"authorization_pending\"}";
            }
            if (self.protocol == .codex and call == 2) {
                try std.testing.expectEqual(oauth_transport.Method.post_json, request.method);
                try std.testing.expect(std.mem.endsWith(u8, request.url, "/api/accounts/deviceauth/token"));
                break :body "{\"authorization_code\":\"issued-code\",\"code_verifier\":\"pkce-verifier\"}";
            }
            if (self.protocol == .codex) {
                try std.testing.expect(std.mem.find(u8, request.payload.?, "redirect_uri=https%3A%2F%2Fauth.example%2Fdeviceauth%2Fcallback") != null);
                try std.testing.expect(std.mem.find(u8, request.payload.?, "code_verifier=pkce-verifier") != null);
            } else {
                try std.testing.expect(std.mem.find(u8, request.payload.?, "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code") != null);
            }
            break :body "{\"access_token\":\"access\",\"refresh_token\":\"refresh\",\"expires_in\":3600}";
        };
        return .{ .status = status, .disposition = if (status == 200) .accepted else .rejected, .body = try alloc.dupe(u8, body) };
    }

    fn provider(self: *TestTransport) oauth_transport.Provider {
        return .{ .context = self, .execute_fn = execute };
    }
};

fn allocationTest(alloc: Allocator, protocol: Protocol) !void {
    var transport = TestTransport{ .protocol = protocol };
    const context = try createContext(alloc, .{ .protocol = protocol, .issuer = "https://auth.example", .token_endpoint = "https://auth.example/token", .client_id = "client", .scope = "openid offline_access" });
    defer deinitContext(context, alloc);
    var prepared = try prepareLogin(context, alloc, transport.provider());
    defer prepared.deinit(alloc);
    try std.testing.expectEqualStrings("CODE-1234", prepared.device.user_code);
    try std.testing.expect(prepared.device.expires_in > 0);
    var cancelled: std.atomic.Value(bool) = .init(false);
    const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{ .clock = .awake, .raw = .fromSeconds(5) });
    try std.testing.expectEqual(oauth.PollResult.pending, try poll(context, alloc, transport.provider(), prepared.metadata, prepared.client_id, prepared.device.device_code, &cancelled, deadline));
    var result = try poll(context, alloc, transport.provider(), prepared.metadata, prepared.client_id, prepared.device.device_code, &cancelled, deadline);
    defer if (result == .success) result.success.deinit(alloc);
    try std.testing.expectEqualStrings("access", result.success.access_token);
}

test "device OAuth preserves both provider protocols and frees every partial allocation" {
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, allocationTest, .{Protocol.codex});
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, allocationTest, .{Protocol.grok});
}

test "device OAuth codex verification links carry the user code" {
    const alloc = std.testing.allocator;
    var transport = TestTransport{ .protocol = .codex };
    const context = try createContext(alloc, .{ .protocol = .codex, .issuer = "https://auth.example/", .token_endpoint = "https://auth.example/token", .client_id = "client" });
    defer deinitContext(context, alloc);
    var prepared = try prepareLogin(context, alloc, transport.provider());
    defer prepared.deinit(alloc);
    try std.testing.expectEqualStrings("https://auth.example/codex/device", prepared.device.verification_uri);
    try std.testing.expectEqualStrings("https://auth.example/codex/device?user_code=CODE-1234", prepared.device.verification_uri_complete.?);
    try std.testing.expectEqual(@as(i64, 900), prepared.device.expires_in);
}

test "device OAuth classifies slow down denial and expiry without exposing private codes" {
    const alloc = std.testing.allocator;
    var transport = TestTransport{ .protocol = .grok };
    const context = try createContext(alloc, .{ .protocol = .grok, .issuer = "https://auth.example", .token_endpoint = "https://auth.example/token", .client_id = "client" });
    defer deinitContext(context, alloc);
    var prepared = try prepareLogin(context, alloc, transport.provider());
    defer prepared.deinit(alloc);
    var cancelled: std.atomic.Value(bool) = .init(false);
    const deadline = std.Io.Clock.Timestamp.fromNow(io_mod.getIo(), .{ .clock = .awake, .raw = .fromSeconds(5) });
    transport.failure = "{\"error\":\"slow_down\"}";
    try std.testing.expectEqual(oauth.PollResult.slow_down, try poll(context, alloc, transport.provider(), prepared.metadata, prepared.client_id, prepared.device.device_code, &cancelled, deadline));
    transport.failure = "{\"error\":\"access_denied\"}";
    try std.testing.expectError(error.DeviceAuthorizationDenied, poll(context, alloc, transport.provider(), prepared.metadata, prepared.client_id, prepared.device.device_code, &cancelled, deadline));
    transport.failure = "{\"error\":\"expired_token\"}";
    try std.testing.expectError(error.DeviceCodeExpired, poll(context, alloc, transport.provider(), prepared.metadata, prepared.client_id, prepared.device.device_code, &cancelled, deadline));
    try std.testing.expectError(error.InvalidDeviceVerificationUri, validateVerificationUri("javascript:alert(1)"));
    try std.testing.expectError(error.InvalidDeviceVerificationUri, validateVerificationUri("https://user:password@example.com/device"));
}
