const std = @import("std");
const fmt_rt = @import("../../core/shared/fmt_rt.zig");

const Allocator = std.mem.Allocator;
const IpAddress = std.Io.net.IpAddress;
const testing_allocator = @import("../../core/shared/testing_allocator.zig");
const url_reader = @import("../../core/shared/url_reader.zig");
const permissions = @import("../../core/permissions/permissions.zig");

/// Failures here describe URLs the HTTP request cannot represent. Like
/// byok's `web_fetch`, this module does not judge hosts, addresses,
/// credentials or redirect destinations as safe or unsafe: private, local,
/// metadata and credential-bearing targets are fetched, and redirects are
/// followed across hosts, protocols and ports.
pub const Error = error{
    UrlTooLong,
    EmptyUrl,
    UnsupportedScheme,
    MissingHost,
    MalformedHost,
    MalformedLocation,
    MalformedPercentEncoding,
    PercentEncodedHost,
    UnicodeHost,
    ControlByte,
    RequestTargetWhitespace,
    InvalidPort,
    InvalidIpv4,
    /// An IPv6 zone names a local interface; an HTTP request has no way to
    /// carry it.
    ScopeIdRejected,
    OutOfMemory,
};

pub const max_url_bytes: usize = 2000;

pub const Scheme = enum {
    http,
    https,

    pub fn defaultPort(self: Scheme) u16 {
        return switch (self) {
            .http => 80,
            .https => 443,
        };
    }

    pub fn text(self: Scheme) []const u8 {
        return switch (self) {
            .http => "http",
            .https => "https",
        };
    }
};

pub const ValidatedUrl = struct {
    scheme: Scheme,
    canonical_host: []u8,
    port: u16,
    explicit_port: ?u16,
    path_query: []u8,
    /// The URL fx fetches, with the user info as written. Show it only
    /// through `url_reader.displayAlloc`, which hides the user info.
    retrieval_url: []u8,
    /// The decoded `user:password` of the URL's user info, sent as HTTP
    /// Basic credentials. A user with no password gets an empty one.
    basic_credentials: ?[]u8 = null,
    literal_address: ?IpAddress = null,

    pub fn deinit(self: *ValidatedUrl, alloc: Allocator) void {
        alloc.free(self.canonical_host);
        alloc.free(self.path_query);
        alloc.free(self.retrieval_url);
        if (self.basic_credentials) |credentials| alloc.free(credentials);
        self.* = .{
            .scheme = .https,
            .canonical_host = &.{},
            .port = 443,
            .explicit_port = null,
            .path_query = &.{},
            .retrieval_url = &.{},
            .basic_credentials = null,
            .literal_address = null,
        };
    }
};

pub fn normalize(alloc: Allocator, raw_url: []const u8) Error!ValidatedUrl {
    if (raw_url.len == 0) return error.EmptyUrl;
    if (raw_url.len > max_url_bytes) return error.UrlTooLong;
    try rejectControlBytes(raw_url);
    try validatePercentEncoding(raw_url);

    // `url_reader` trims the bytes `web_fetch` trims; a URL that still has
    // a space around it is not one fx sends.
    if (raw_url[0] == ' ' or raw_url[raw_url.len - 1] == ' ') return error.RequestTargetWhitespace;
    const url = switch (url_reader.read(raw_url)) {
        .url => |url| url,
        .unreadable => |reason| return readError(reason),
    };
    const scheme: Scheme = if (std.ascii.eqlIgnoreCase(url.scheme, "http")) .http else .https;
    const user_info: ?[]const u8 = if (url.has_user_info) userInfo(raw_url, url) else null;

    const is_ipv6_literal = url.host[0] == '[';
    const raw_host = if (is_ipv6_literal) url.host[1 .. url.host.len - 1] else url.host;
    const raw_port: ?u16 = if (url.port) |digits|
        (if (digits.len == 0) return error.InvalidPort else std.fmt.parseInt(u16, digits, 10) catch return error.InvalidPort)
    else
        null;
    const canonical = try canonicalizeHost(alloc, raw_host, is_ipv6_literal);
    errdefer alloc.free(canonical.host);

    const port = normalizedPort(scheme, raw_port);
    const explicit_port = normalizedExplicitPort(scheme, port, raw_port);
    const raw_path_query = stripFragment(raw_url[url.authority_end..]);
    const path_query = try normalizePathQuery(alloc, raw_path_query);
    errdefer alloc.free(path_query);

    const retrieval_url = try formatRetrievalUrl(alloc, scheme, user_info, canonical.host, explicit_port, path_query);
    errdefer alloc.free(retrieval_url);
    const basic_credentials = if (user_info) |value| try decodeBasicCredentials(alloc, value) else null;

    return .{
        .scheme = scheme,
        .canonical_host = canonical.host,
        .port = port,
        .explicit_port = explicit_port,
        .path_query = path_query,
        .retrieval_url = retrieval_url,
        .basic_credentials = basic_credentials,
        .literal_address = canonical.literal_address,
    };
}

/// The user info of a URL `url_reader` read from `raw_url`: the bytes
/// between `://` and the `@` before the host.
fn userInfo(raw_url: []const u8, url: url_reader.Url) []const u8 {
    const start = url.scheme.len + "://".len;
    const host_start = @intFromPtr(url.host_and_port.ptr) - @intFromPtr(raw_url.ptr);
    return raw_url[start .. host_start - 1];
}

/// The error that names why `url_reader` cannot read a URL.
fn readError(reason: url_reader.Unreadable) Error {
    return switch (reason) {
        .empty => error.EmptyUrl,
        .control_byte => error.ControlByte,
        .no_http_scheme => error.UnsupportedScheme,
        .empty_host => error.MissingHost,
        .ipv6_zone => error.ScopeIdRejected,
        .percent_in_host => error.PercentEncodedHost,
        .non_ascii_host => error.UnicodeHost,
        .bad_port => error.InvalidPort,
        .space_in_authority,
        .backslash_in_authority,
        .ipv6_not_closed,
        .bad_ipv6_byte,
        .text_after_ipv6,
        .bad_host_byte,
        => error.MalformedHost,
    };
}

/// The URL a redirect's `Location` names, read against `current`. Any host,
/// protocol or port is followed; a relative location keeps the current
/// user info.
pub fn redirectTarget(alloc: Allocator, current: ValidatedUrl, location: []const u8) Error!ValidatedUrl {
    if (location.len == 0) return error.MalformedLocation;
    try rejectControlBytes(location);

    const absolute = try absoluteRedirectUrl(alloc, current, location);
    defer alloc.free(absolute);

    return normalize(alloc, absolute) catch |err| switch (err) {
        error.UnsupportedScheme,
        error.ScopeIdRejected,
        error.ControlByte,
        error.RequestTargetWhitespace,
        error.UrlTooLong,
        => |e| return e,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedLocation,
    };
}

fn normalizedPort(scheme: Scheme, explicit_port: ?u16) u16 {
    return explicit_port orelse scheme.defaultPort();
}

fn normalizedExplicitPort(scheme: Scheme, port: u16, raw_explicit: ?u16) ?u16 {
    if (raw_explicit == null) return null;
    if (port == scheme.defaultPort()) return null;
    return port;
}

const CanonicalHost = struct {
    host: []u8,
    literal_address: ?IpAddress = null,
};

fn canonicalizeHost(alloc: Allocator, raw_host: []const u8, is_ipv6_literal: bool) Error!CanonicalHost {
    if (raw_host.len == 0) return error.MissingHost;
    if (std.mem.findScalar(u8, raw_host, '%') != null) return error.PercentEncodedHost;

    for (raw_host) |char| {
        if (char < 0x20 or char == 0x7f) return error.ControlByte;
        if (char >= 0x80) return error.UnicodeHost;
        if (char == ' ' or char == '\\' or char == '/') return error.MalformedHost;
    }

    if (is_ipv6_literal) {
        const ip6 = std.Io.net.Ip6Address.parse(raw_host, 0) catch return error.MalformedHost;
        const lower = try lowerAscii(alloc, raw_host);
        return .{ .host = lower, .literal_address = .{ .ip6 = ip6 } };
    }

    const without_root = stripOneRootDot(raw_host);
    if (without_root.len == 0) return error.MalformedHost;

    if (parseStrictIpv4(without_root)) |ip4| {
        return .{
            .host = try lowerAscii(alloc, without_root),
            .literal_address = .{ .ip4 = .{ .bytes = ip4, .port = 0 } },
        };
    } else |err| switch (err) {
        error.InvalidIpv4 => return error.InvalidIpv4,
        error.NotIpv4 => {},
    }

    if (looksLikeAmbiguousIpv4(without_root)) return error.InvalidIpv4;
    try validateHostnameGrammar(without_root);
    return .{ .host = try lowerAscii(alloc, without_root) };
}

fn percentDecode(alloc: Allocator, value: []const u8) Error![]u8 {
    const out = try alloc.alloc(u8, value.len);
    errdefer alloc.free(out);
    var read: usize = 0;
    var written: usize = 0;
    while (read < value.len) {
        if (value[read] == '%') {
            out[written] = std.fmt.parseInt(u8, value[read + 1 .. read + 3], 16) catch
                return error.MalformedPercentEncoding;
            read += 3;
        } else {
            out[written] = value[read];
            read += 1;
        }
        written += 1;
    }
    const decoded = try alloc.alloc(u8, written);
    @memcpy(decoded, out[0..written]);
    alloc.free(out);
    return decoded;
}

/// The `user:password` that HTTP Basic sends for a URL's user info.
fn decodeBasicCredentials(alloc: Allocator, user_info: []const u8) Error![]u8 {
    const decoded = try percentDecode(alloc, user_info);
    if (std.mem.findScalar(u8, decoded, ':') != null) return decoded;
    defer alloc.free(decoded);
    return fmt_rt.allocPrint(alloc, "{s}:", .{decoded});
}

fn lowerAscii(alloc: Allocator, value: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, value.len);
    for (value, 0..) |char, index| out[index] = std.ascii.toLower(char);
    return out;
}

fn stripOneRootDot(host: []const u8) []const u8 {
    if (host.len > 1 and host[host.len - 1] == '.') return host[0 .. host.len - 1];
    return host;
}

fn validateHostnameGrammar(host: []const u8) Error!void {
    var label_len: usize = 0;
    var previous: u8 = 0;
    for (host) |char| {
        if (char == '.') {
            if (label_len == 0 or label_len > 63) return error.MalformedHost;
            if (!std.ascii.isAlphanumeric(previous)) return error.MalformedHost;
            label_len = 0;
            previous = char;
            continue;
        }
        if (!std.ascii.isAlphanumeric(char) and char != '-') return error.MalformedHost;
        if (label_len == 0 and char == '-') return error.MalformedHost;
        label_len += 1;
        previous = char;
    }
    if (label_len == 0 or label_len > 63) return error.MalformedHost;
    if (!std.ascii.isAlphanumeric(previous)) return error.MalformedHost;
}

const Ipv4ParseError = error{ NotIpv4, InvalidIpv4 };

fn parseStrictIpv4(host: []const u8) Ipv4ParseError![4]u8 {
    var out: [4]u8 = undefined;
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |part| {
        if (count == 4) return error.InvalidIpv4;
        if (part.len == 0) return error.NotIpv4;
        if (part.len > 1 and part[0] == '0') return error.InvalidIpv4;
        for (part) |char| {
            if (!std.ascii.isDigit(char)) return error.NotIpv4;
        }
        out[count] = std.fmt.parseInt(u8, part, 10) catch return error.InvalidIpv4;
        count += 1;
    }
    if (count == 4) return out;
    if (count > 1) return error.InvalidIpv4;
    return error.NotIpv4;
}

fn looksLikeAmbiguousIpv4(host: []const u8) bool {
    if (std.mem.find(u8, host, "0x") != null or std.mem.find(u8, host, "0X") != null) return true;

    var labels: usize = 0;
    var numeric_labels: usize = 0;
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |label| {
        labels += 1;
        if (label.len == 0) return true;
        var numeric = true;
        for (label) |char| {
            if (!std.ascii.isDigit(char)) {
                numeric = false;
                break;
            }
        }
        if (numeric) numeric_labels += 1;
    }
    if (numeric_labels == labels and labels > 1) return true;
    if (labels == 4 and numeric_labels > 0) return true;
    return false;
}

fn rejectControlBytes(value: []const u8) Error!void {
    for (value) |char| {
        if (char < 0x20 or char == 0x7f) return error.ControlByte;
    }
}

fn validatePercentEncoding(value: []const u8) Error!void {
    var index: usize = 0;
    while (index < value.len) : (index += 1) {
        if (value[index] != '%') continue;
        if (index + 2 >= value.len) return error.MalformedPercentEncoding;
        if (!std.ascii.isHex(value[index + 1]) or !std.ascii.isHex(value[index + 2])) return error.MalformedPercentEncoding;
        index += 2;
    }
}

fn stripFragment(path_query_fragment: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, path_query_fragment, '#') orelse path_query_fragment.len;
    return path_query_fragment[0..end];
}

fn normalizePathQuery(alloc: Allocator, path_query: []const u8) ![]u8 {
    for (path_query) |char| {
        if (std.ascii.isWhitespace(char)) return error.RequestTargetWhitespace;
    }
    if (path_query.len == 0) return alloc.dupe(u8, "/");
    if (path_query[0] == '?') return fmt_rt.allocPrint(alloc, "/{s}", .{path_query});
    return alloc.dupe(u8, path_query);
}

fn formatRetrievalUrl(alloc: Allocator, scheme: Scheme, user_info: ?[]const u8, host: []const u8, explicit_port: ?u16, path_query: []const u8) ![]u8 {
    const host_text = try hostForUrl(alloc, host);
    defer alloc.free(host_text);
    const at: []const u8 = if (user_info != null) "@" else "";
    const user = user_info orelse "";
    if (explicit_port) |port| {
        return fmt_rt.allocPrint(alloc, "{s}://{s}{s}{s}:{d}{s}", .{ scheme.text(), user, at, host_text, port, path_query });
    }
    return fmt_rt.allocPrint(alloc, "{s}://{s}{s}{s}{s}", .{ scheme.text(), user, at, host_text, path_query });
}

fn hostForUrl(alloc: Allocator, canonical_host: []const u8) ![]u8 {
    if (std.mem.findScalar(u8, canonical_host, ':') == null) return alloc.dupe(u8, canonical_host);
    return fmt_rt.allocPrint(alloc, "[{s}]", .{canonical_host});
}

fn absoluteRedirectUrl(alloc: Allocator, current: ValidatedUrl, location: []const u8) Error![]u8 {
    const without_fragment = stripFragment(location);
    if (without_fragment.len == 0) return alloc.dupe(u8, current.retrieval_url);

    if (std.mem.startsWith(u8, without_fragment, "http://") or std.mem.startsWith(u8, without_fragment, "https://")) {
        return alloc.dupe(u8, without_fragment);
    }
    if (std.mem.startsWith(u8, without_fragment, "//")) {
        return fmt_rt.allocPrint(alloc, "{s}:{s}", .{ current.scheme.text(), without_fragment });
    }
    if (hasUnsupportedAbsoluteScheme(without_fragment)) return error.UnsupportedScheme;

    const user_info = currentUserInfo(current);
    if (without_fragment[0] == '?') {
        const path_end = std.mem.findScalar(u8, current.path_query, '?') orelse current.path_query.len;
        const path_query = try fmt_rt.allocPrint(alloc, "{s}{s}", .{ current.path_query[0..path_end], without_fragment });
        defer alloc.free(path_query);
        return formatRetrievalUrl(alloc, current.scheme, user_info, current.canonical_host, current.explicit_port, path_query);
    }
    if (without_fragment[0] == '/') {
        return formatRetrievalUrl(alloc, current.scheme, user_info, current.canonical_host, current.explicit_port, without_fragment);
    }

    const merged = try mergeRelativePath(alloc, current.path_query, without_fragment);
    defer alloc.free(merged);
    return formatRetrievalUrl(alloc, current.scheme, user_info, current.canonical_host, current.explicit_port, merged);
}

/// The user info of `current` as written in its retrieval URL.
fn currentUserInfo(current: ValidatedUrl) ?[]const u8 {
    if (current.basic_credentials == null) return null;
    return switch (url_reader.read(current.retrieval_url)) {
        .url => |url| userInfo(current.retrieval_url, url),
        .unreadable => null,
    };
}

fn hasUnsupportedAbsoluteScheme(value: []const u8) bool {
    const colon = std.mem.findScalar(u8, value, ':') orelse return false;
    const slash = std.mem.findScalar(u8, value, '/') orelse value.len;
    const question = std.mem.findScalar(u8, value, '?') orelse value.len;
    return colon < slash and colon < question;
}

fn mergeRelativePath(alloc: Allocator, current_path_query: []const u8, relative: []const u8) ![]u8 {
    const current_path_end = std.mem.findScalar(u8, current_path_query, '?') orelse current_path_query.len;
    const current_path = current_path_query[0..current_path_end];
    const base_end = if (std.mem.findScalarLast(u8, current_path, '/')) |slash| slash + 1 else 0;
    const query_start = std.mem.findScalar(u8, relative, '?') orelse relative.len;
    const relative_path = relative[0..query_start];
    const relative_query = relative[query_start..];

    const joined = try fmt_rt.allocPrint(alloc, "{s}{s}", .{ current_path[0..base_end], relative_path });
    defer alloc.free(joined);

    const normalized_path = try removeDotSegments(alloc, joined);
    defer alloc.free(normalized_path);
    return fmt_rt.allocPrint(alloc, "{s}{s}", .{ normalized_path, relative_query });
}

fn removeDotSegments(alloc: Allocator, path: []const u8) Allocator.Error![]u8 {
    var segments: std.ArrayList([]const u8) = .empty;
    defer segments.deinit(alloc);

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".")) continue;
        if (std.mem.eql(u8, segment, "..")) {
            if (segments.items.len > 0) _ = segments.pop();
            continue;
        }
        try segments.append(alloc, segment);
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '/');
    for (segments.items, 0..) |segment, index| {
        if (index > 0) try out.append(alloc, '/');
        try out.appendSlice(alloc, segment);
    }
    if (std.mem.endsWith(u8, path, "/") and segments.items.len > 0) try out.append(alloc, '/');
    return out.toOwnedSlice(alloc);
}

test "web_fetch rejects only URLs the HTTP request cannot represent" {
    const alloc = std.testing.allocator;

    try std.testing.expectError(error.EmptyUrl, normalize(alloc, ""));
    try std.testing.expectError(error.UnsupportedScheme, normalize(alloc, "ftp://example.com/file"));
    try std.testing.expectError(error.MissingHost, normalize(alloc, "https:///file"));
    try std.testing.expectError(error.RequestTargetWhitespace, normalize(alloc, "https://example.com/a b"));
    try std.testing.expectError(error.ControlByte, normalize(alloc, "https://example.com/a\nb"));

    const overlong = try alloc.alloc(u8, 2001);
    defer alloc.free(overlong);
    @memset(overlong, 'a');
    try std.testing.expectError(error.UrlTooLong, normalize(alloc, overlong));
}

test "web_fetch URL parsing preserves HTTP and accepts local private and credentialed targets" {
    const alloc = std.testing.allocator;
    const cases = [_][]const u8{
        "http://localhost:3000/status",
        "http://127.0.0.1/status",
        "http://169.254.169.254/latest/meta-data/",
        "http://192.168.1.10/status",
        "http://[::1]/status",
        "https://user:pass@intranet/private",
        "http://metadata.google.internal/computeMetadata/v1/",
        "https://[::ffff:127.0.0.1]/",
        "https://[64:ff9b::7f00:1]/",
    };
    for (cases) |raw| {
        errdefer std.debug.print("url: {s}\n", .{raw});
        var parsed = try normalize(alloc, raw);
        defer parsed.deinit(alloc);
        try std.testing.expectEqualStrings(raw, parsed.retrieval_url);
    }
}

test "web_fetch URL credentials use HTTP Basic user password form" {
    const alloc = std.testing.allocator;
    var with_password = try normalize(alloc, "http://user:p%40ss@localhost/private");
    defer with_password.deinit(alloc);
    try std.testing.expectEqualStrings("user:p@ss", with_password.basic_credentials.?);
    try std.testing.expectEqualStrings("localhost", with_password.canonical_host);
    try std.testing.expectEqualStrings("/private", with_password.path_query);

    var without_password = try normalize(alloc, "http://user@localhost/private");
    defer without_password.deinit(alloc);
    try std.testing.expectEqualStrings("user:", without_password.basic_credentials.?);

    var none = try normalize(alloc, "http://localhost/private");
    defer none.deinit(alloc);
    try std.testing.expect(none.basic_credentials == null);
}

test "web_fetch refuses as malformed a host with a byte no host name holds, also in one label, and an empty port before `//`" {
    const alloc = std.testing.allocator;
    for ([_][]const u8{
        "https://a_b.com/x",
        "https://a_b/x",
        "https://a.com}https://user:pw@b.com/y",
        "https://a~b.com/x",
        "https://a;b.com/x",
    }) |url| {
        errdefer std.debug.print("url: {s}\n", .{url});
        try std.testing.expectError(error.MalformedHost, normalize(alloc, url));
    }
    try std.testing.expectError(error.InvalidPort, normalize(alloc, "http://https://user:pw@b.com/y"));
    try std.testing.expectError(error.InvalidPort, normalize(alloc, "https://[2606:4700::1]://user:pw@b.com/y"));
}

test "web_fetch canonicalizes ascii hostname root dot without upgrading HTTP and rejects malformed percent encoded and unicode host bytes" {
    const alloc = std.testing.allocator;

    var normalized = try normalize(alloc, "http://Example.COM.:80/docs?q=1#frag");
    defer normalized.deinit(alloc);

    try std.testing.expectEqual(.http, normalized.scheme);
    try std.testing.expectEqualStrings("example.com", normalized.canonical_host);
    try std.testing.expectEqual(@as(u16, 80), normalized.port);
    try std.testing.expectEqualStrings("/docs?q=1", normalized.path_query);
    try std.testing.expectEqualStrings("http://example.com/docs?q=1", normalized.retrieval_url);

    try std.testing.expectError(error.MalformedPercentEncoding, normalize(alloc, "https://example.com/%zz"));
    try std.testing.expectError(error.PercentEncodedHost, normalize(alloc, "https://exa%6dple.com/"));
    try std.testing.expectError(error.UnicodeHost, normalize(alloc, "https://éxample.com/"));
}

test "web_fetch rejects raw spaces in request targets and redirects" {
    const alloc = std.testing.allocator;

    try std.testing.expectError(error.RequestTargetWhitespace, normalize(alloc, "https://example.com/a b"));
    try std.testing.expectError(error.RequestTargetWhitespace, normalize(alloc, "https://example.com/search?q=a b"));

    var current = try normalize(alloc, "https://example.com/docs");
    defer current.deinit(alloc);
    try std.testing.expectError(error.RequestTargetWhitespace, redirectTarget(alloc, current, "/a b"));
}

test "web_fetch relative redirect resolves before admission and malformed location fails closed" {
    const alloc = std.testing.allocator;

    var current = try normalize(alloc, "https://example.com/a/b/page");
    defer current.deinit(alloc);

    var redirected = try redirectTarget(alloc, current, "../next?q=1");
    defer redirected.deinit(alloc);
    try std.testing.expectEqualStrings("https://example.com/a/next?q=1", redirected.retrieval_url);

    try std.testing.expectError(error.UnsupportedScheme, redirectTarget(alloc, current, "javascript:alert(1)"));
    try std.testing.expectError(error.MalformedLocation, redirectTarget(alloc, current, "https://exa mple.com/"));
}

test "FXC-2539: redirect normalization returns OutOfMemory at every allocation index" {
    const alloc = testing_allocator.no_resize;

    var current = try normalize(alloc, "https://example.com/a/b/page");
    defer current.deinit(alloc);

    var saw_oom = false;
    var saw_non_oom = false;
    var fail_index: usize = 0;
    while (fail_index < 256) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(alloc, .{ .fail_index = fail_index });
        const result = redirectTarget(failing.allocator(), current, "../next?q=1");
        if (!failing.has_induced_failure) {
            var redirected = try result;
            defer redirected.deinit(alloc);
            try std.testing.expectEqualStrings("https://example.com/a/next?q=1", redirected.retrieval_url);
            saw_non_oom = true;
            break;
        }
        try std.testing.expectError(error.OutOfMemory, result);
        saw_oom = true;
    }
    try std.testing.expect(saw_oom);
    try std.testing.expect(saw_non_oom);
}

test "web_fetch redirect normalization rejects only scope ids and control bytes" {
    const alloc = std.testing.allocator;

    var current = try normalize(alloc, "https://example.com/docs");
    defer current.deinit(alloc);

    try std.testing.expectError(error.ScopeIdRejected, redirectTarget(alloc, current, "https://[2606:4700:4700::1111%25en0]/"));
    try std.testing.expectError(error.ControlByte, redirectTarget(alloc, current, "https://example.com/a\nb"));
}

test "web_fetch redirects may change host protocol port and credentials" {
    const alloc = std.testing.allocator;
    var current = try normalize(alloc, "http://user:pw@localhost:3000/a/b/page");
    defer current.deinit(alloc);

    var relative = try redirectTarget(alloc, current, "../next?q=1");
    defer relative.deinit(alloc);
    try std.testing.expectEqualStrings("http://user:pw@localhost:3000/a/next?q=1", relative.retrieval_url);
    try std.testing.expectEqualStrings("user:pw", relative.basic_credentials.?);

    var cross_boundary = try redirectTarget(alloc, current, "https://other:pass@169.254.169.254:8443/meta");
    defer cross_boundary.deinit(alloc);
    try std.testing.expectEqualStrings("https://other:pass@169.254.169.254:8443/meta", cross_boundary.retrieval_url);
    try std.testing.expectEqualStrings("other:pass", cross_boundary.basic_credentials.?);
    try std.testing.expectEqual(@as(u16, 8443), cross_boundary.port);

    var plain = try redirectTarget(alloc, current, "https://example.org/docs");
    defer plain.deinit(alloc);
    try std.testing.expectEqualStrings("https://example.org/docs", plain.retrieval_url);
    try std.testing.expect(plain.basic_credentials == null);

    var query_only = try redirectTarget(alloc, current, "?page=2");
    defer query_only.deinit(alloc);
    try std.testing.expectEqualStrings("http://user:pw@localhost:3000/a/b/page?page=2", query_only.retrieval_url);
}

test "web_fetch scheme relative and fragment redirect behavior is deterministic" {
    const alloc = std.testing.allocator;

    var current = try normalize(alloc, "https://example.com/docs/index.html?x=1");
    defer current.deinit(alloc);

    var scheme_relative = try redirectTarget(alloc, current, "//example.com/next#frag");
    defer scheme_relative.deinit(alloc);
    try std.testing.expectEqualStrings("https://example.com/next", scheme_relative.retrieval_url);

    var fragment = try redirectTarget(alloc, current, "#section");
    defer fragment.deinit(alloc);
    try std.testing.expectEqualStrings("https://example.com/docs/index.html?x=1", fragment.retrieval_url);
}

test "url policy admits only URLs it reads back the same way" {
    try std.testing.fuzz({}, fuzzUrlPolicy, .{
        .corpus = &(.{""} ++ @import("fuzz_corpus").url_policy.*),
    });
}

const fuzz_url_pieces = [_][]const u8{
    "https://",       "http://",       "HTTPS://",        "ftp://", "https:",    "//",          "/",             "?",         "#",
    "@",              ":",             ".",               "[",      "]",         "%",           "%2e",           "%2F",       "%41",
    "..",             "example.com",   "WWW.Example.COM", "www.",   "a",         "b-c",         "xn--bcher-kva", "localhost", "internal",
    "local",          "127.0.0.1",     "8.8.8.8",         "0x7f",   "010",       "1",           "256",           "::1",       "2606:4700::1",
    "::ffff:8.8.8.8", "fe80::1%25en0", ":443",            ":80",    ":8080",     ":0",          ":65536",        "user:pass", "q=1&r=2",
    " ",              "\\",            "\xc3\xa9",        "~",      "64:ff9b::", "64:ff9b:1::", "7f00:1",        "40ef:7b41", "a9fe:a9fe",
};

fn appendFuzzUrl(alloc: Allocator, smith: *std.testing.Smith, out: *std.ArrayList(u8)) !void {
    for (0..smith.valueRangeAtMost(u8, 0, 16)) |_| {
        if (smith.valueRangeAtMost(u8, 0, 7) == 0) {
            try out.append(alloc, smith.value(u8));
        } else {
            try out.appendSlice(alloc, fuzz_url_pieces[smith.index(fuzz_url_pieces.len)]);
        }
    }
}

fn fuzzUrlPolicy(_: void, smith: *std.testing.Smith) !void {
    const alloc = std.testing.allocator;
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(alloc);
    try appendFuzzUrl(alloc, smith, &raw);
    var url = normalize(alloc, raw.items) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    defer url.deinit(alloc);
    try expectFuzzAdmittedUrl(alloc, url);

    var location: std.ArrayList(u8) = .empty;
    defer location.deinit(alloc);
    try appendFuzzUrl(alloc, smith, &location);
    var redirect = redirectTarget(alloc, url, location.items) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    defer redirect.deinit(alloc);
    try expectFuzzAdmittedUrl(alloc, redirect);
}

fn expectFuzzAdmittedUrl(alloc: Allocator, url: ValidatedUrl) !void {
    // Reading the retrieval URL again gives the same URL.
    var again = try normalize(alloc, url.retrieval_url);
    defer again.deinit(alloc);
    try std.testing.expectEqualStrings(url.canonical_host, again.canonical_host);
    try std.testing.expectEqual(url.port, again.port);
    try std.testing.expectEqual(url.explicit_port, again.explicit_port);
    try std.testing.expectEqualStrings(url.path_query, again.path_query);
    try std.testing.expectEqualStrings(url.retrieval_url, again.retrieval_url);
    try std.testing.expectEqual(url.literal_address == null, again.literal_address == null);
    try std.testing.expectEqual(url.basic_credentials == null, again.basic_credentials == null);
    if (url.basic_credentials) |credentials| {
        try std.testing.expectEqualStrings(credentials, again.basic_credentials.?);
        try std.testing.expect(std.mem.findScalar(u8, credentials, ':') != null);
    }

    // The request target starts with a slash and holds nothing that would
    // split a request line.
    try std.testing.expect(url.path_query.len > 0 and url.path_query[0] == '/');
    for (url.path_query) |byte| try std.testing.expect(byte > ' ' and byte != 0x7f and byte != '#');

    // The host is lowercase ASCII with nothing that would end or change an
    // authority. IPv6 literals keep their colons and nothing else.
    for (url.canonical_host) |byte| {
        try std.testing.expect(byte > ' ' and byte < 0x7f and !std.ascii.isUpper(byte));
        try std.testing.expect(std.mem.findScalar(u8, "/?#@[]%\\", byte) == null);
    }

    // std.Uri reads the same host and port from the retrieval URL.
    const uri = try std.Uri.parse(url.retrieval_url);
    try std.testing.expectEqualStrings(url.scheme.text(), uri.scheme);
    try std.testing.expectEqual(url.basic_credentials == null, uri.user == null);
    try std.testing.expectEqual(url.explicit_port, uri.port);
    var host_buffer: [std.Io.net.HostName.max_len]u8 = undefined;
    const uri_host = try (uri.host orelse return error.TestExpectedUriHost).toRaw(&host_buffer);
    if (std.mem.findScalar(u8, url.canonical_host, ':') != null) {
        try std.testing.expect(uri_host.len == url.canonical_host.len + 2 and uri_host[0] == '[' and uri_host[uri_host.len - 1] == ']');
        try std.testing.expectEqualStrings(url.canonical_host, uri_host[1 .. uri_host.len - 1]);
    } else {
        try std.testing.expectEqualStrings(url.canonical_host, uri_host);
    }
}

/// The longest saved input of the `url_reader` fuzz target is about 64 KiB.
const max_fuzz_reader_bytes = 66 * 1024;
/// The bytes that `fetch_args.zig` trims from a URL before `normalize`.
const fetch_trimmed_bytes = " \t\r\n";

/// When `normalize` accepts `text`, `url_reader` reads it as a URL with the
/// host and the port that fx fetches. Gives whether `normalize` accepted it.
fn expectReaderMatchesFetch(alloc: Allocator, text: []const u8) !bool {
    var fetched = normalize(alloc, std.mem.trim(u8, text, fetch_trimmed_bytes)) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return false,
    };
    defer fetched.deinit(alloc);
    const url = switch (url_reader.read(text)) {
        .url => |url| url,
        .unreadable => {
            std.debug.print("normalize accepts what url_reader cannot read: {s}\n", .{text});
            return error.TestExpectedReadableUrl;
        },
    };

    var host = url.host;
    if (host.len > 0 and host[0] == '[') host = host[1 .. host.len - 1];
    host = stripOneRootDot(host);
    try std.testing.expect(std.ascii.eqlIgnoreCase(fetched.canonical_host, host));

    const written_port: ?u16 = if (url.port) |digits|
        (if (digits.len == 0) null else try std.fmt.parseInt(u16, digits, 10))
    else
        null;
    const is_http = std.ascii.eqlIgnoreCase(url.scheme, "http");
    try std.testing.expectEqual(normalizedPort(if (is_http) .http else .https, written_port), fetched.port);
    return true;
}

fn savedSlice(saved: []const u8) []const u8 {
    return saved[4..][0..std.mem.readInt(u32, saved[0..4], .little)];
}

test "url_reader reads every saved URL that normalize accepts, with the host and port it fetches" {
    var accepted: usize = 0;
    for (@import("fuzz_corpus").url_reader) |saved| {
        if (try expectReaderMatchesFetch(std.testing.allocator, savedSlice(saved))) accepted += 1;
    }
    try std.testing.expect(accepted >= 43);
}

test "url_reader host is the host the web_fetch permission check judges, for every saved URL that normalize accepts" {
    const alloc = std.testing.allocator;
    var accepted: usize = 0;
    for (@import("fuzz_corpus").url_reader) |saved| {
        const text = savedSlice(saved);
        var fetched = normalize(alloc, std.mem.trim(u8, text, fetch_trimmed_bytes)) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => continue,
        };
        defer fetched.deinit(alloc);
        // A domain rule names no user info; `web_fetch` takes no rule anyway.
        if (fetched.basic_credentials != null) continue;
        accepted += 1;

        const target = try permissions.webFetchDomainTargetForUrl(alloc, text);
        defer alloc.free(target);
        const host = url_reader.read(text).url.host;
        const lower = try std.ascii.allocLowerString(alloc, stripOneRootDot(host));
        defer alloc.free(lower);
        const expected = try alloc.print("domain:{s}", .{lower});
        defer alloc.free(expected);
        errdefer std.debug.print("permission target of {s}\n", .{text});
        try std.testing.expectEqualStrings(expected, target);
        // The same host the fetch connects to, in brackets for an IPv6 address.
        const fetched_host = if (lower[0] == '[') lower[1 .. lower.len - 1] else lower;
        try std.testing.expectEqualStrings(fetched.canonical_host, fetched_host);
    }
    try std.testing.expect(accepted >= 43);
}

test "every saved input of the url_reader fuzz target starts with the length of the bytes it holds" {
    try @import("fuzz_seed").expectSavedSlicesWithin(@import("fuzz_corpus").url_reader, max_fuzz_reader_bytes);
}

test "url_reader shows no marked secret and only the host fx fetches, on fuzzed URLs" {
    try std.testing.fuzz({}, fuzzUrlReader, .{
        .corpus = &(@import("fuzz_seed").slices(.{
            "",
            "https://user:pw@example.com:8080/p?q=zig&token=x#access_token=y&state=z",
        }) ++ @import("fuzz_corpus").url_reader.*),
    });
}

/// Put in each secret part of a built URL. It must never show.
const fuzz_marker = "tok_test_";
const fuzz_schemes = [_][]const u8{ "https://", "http://", "HTTPS://", "hTtP://" };
const fuzz_hosts = [_][]const u8{ "example.com", "Example.COM.", "8.8.8.8", "[2606:4700::1]", "[::1]", "host", "a-b.example" };
const fuzz_ports = [_][]const u8{ "", ":", ":443", ":8080", ":80" };
const fuzz_paths = [_][]const u8{ "", "/", "/p", "/a b", "/@writer/post" };
/// The bytes put after a marker: each URL delimiter, its percent form, a
/// control byte and a space.
const fuzz_marker_ends = [_][]const u8{ "", "?", "#", "/", "@", ":", "]", "[", "\\", "%40", "&", " ", "\x01", "\x7f" };
/// After a user name, a `?`, `#` or `/` ends the authority, so that name is
/// the host that every reader, and the fetch, reads (T2), and it shows.
const fuzz_user_name_ends = [_][]const u8{ "", "@", ":", "]", "[", "\\", "%40", " ", "\x01", "\x7f" };
const fuzz_credential_keys = [_][]const u8{ "token", "%74oken", "Api_Key", "x_password", "key", "sig", "a?sig", "X-Amz-Signature", "AUTHORIZATION" };
const fuzz_plain_segments = [_][]const u8{ "q=zig", "flag", "", "=", "page=2", "a=b=c" };
/// The text before a nested URL in a query or fragment segment.
const fuzz_nested_url_keys = [_][]const u8{ "next=", "", "a=b;cb=", "x" };
/// What joins a URL to the marked URL after it: a sub-delim, a byte that no
/// host name holds, a `-` that leaves `a.com-https:` with an empty port, or
/// nothing, as in `http://https://`.
const fuzz_url_joins = [_][]const u8{ ";b=", ",", "}", "{", "\"", "_", "~", "`", "-", "" };
/// The password of a nested URL whose user info holds a `&`. A number reads
/// as a port when the `&` cuts it.
const fuzz_ampersand_passwords = [_][]const u8{ "pw", "1234", "" };
/// What can come between the `&` in a nested URL's password and a second
/// `&` before the marker: nothing, or a `/` or `@` that a strict reader ends
/// the authority or the user info at, but that user info can run past.
const fuzz_user_info_breaks = [_][]const u8{ "", "a/b&", "a@/b&" };
/// The same in a query or fragment, where a `?` is no end of it either. In
/// the path, a `?` starts the query, which shows by its own rule (FXC-3605).
const fuzz_pairs_user_info_breaks = fuzz_user_info_breaks ++ [_][]const u8{ "a?b&", "a@?b&" };
/// The `@` that can end such user info: in the nested URL, or after the `#`
/// that starts the fragment of the URL it is nested in.
const fuzz_user_info_ats = [_][]const u8{ "@other.com/x", "#@other.com/x" };
/// What starts a `;` parameter in a nested URL's path.
const fuzz_parameter_starts = [_][]const u8{ ";", "%3B", "%3b" };

/// Writes the start of a URL with no secret that the marked URL after it
/// joins: a host or none, then one of `fuzz_url_joins`.
fn appendUrlJoin(alloc: Allocator, smith: *std.testing.Smith, out: *std.ArrayList(u8)) !void {
    if (smith.index(4) != 0) try out.appendSlice(alloc, "a.com");
    try out.appendSlice(alloc, fuzz_url_joins[smith.index(fuzz_url_joins.len)]);
}

/// A URL built from parts, with `fuzz_marker` in its user name, its password,
/// a port that is not a number, a path segment of a known token shape, the
/// values of credential keys, a value of a known token shape, the user info
/// of a URL inside the path, a query or a fragment or joined to it
/// (`appendUrlJoin`), the user info after a path's leading `//`, and fragment
/// values, each before a delimiter.
fn appendMarkedUrl(alloc: Allocator, smith: *std.testing.Smith, out: *std.ArrayList(u8)) !void {
    try out.appendSlice(alloc, fuzz_schemes[smith.index(fuzz_schemes.len)]);
    // A URL joined to a second one, with no host of its own to read.
    if (smith.index(8) == 7) {
        try appendUrlJoin(alloc, smith, out);
        return appendMarkedNestedUrl(alloc, smith, out, false);
    }
    switch (smith.index(4)) {
        0 => {},
        1 => try out.print(alloc, "{s}U{s}@", .{ fuzz_marker, fuzz_user_name_ends[smith.index(fuzz_user_name_ends.len)] }),
        2 => try out.print(alloc, "user:{s}P{s}@", .{ fuzz_marker, fuzz_marker_ends[smith.index(fuzz_marker_ends.len)] }),
        else => try out.print(alloc, "{s}U{s}:{s}P{s}@", .{
            fuzz_marker,
            fuzz_user_name_ends[smith.index(fuzz_user_name_ends.len)],
            fuzz_marker,
            fuzz_marker_ends[smith.index(fuzz_marker_ends.len)],
        }),
    }
    try out.appendSlice(alloc, fuzz_hosts[smith.index(fuzz_hosts.len)]);
    if (smith.index(4) == 0) {
        try out.print(alloc, ":{s}N{s}", .{ fuzz_marker, fuzz_marker_ends[smith.index(fuzz_marker_ends.len)] });
    } else {
        try out.appendSlice(alloc, fuzz_ports[smith.index(fuzz_ports.len)]);
    }
    switch (smith.index(6)) {
        // A path segment of a known token shape, such as a webhook's key.
        0 => try out.print(alloc, "/v1/sk-{s}ABCDEFGH{s}", .{ fuzz_marker, fuzz_marker_ends[smith.index(fuzz_marker_ends.len)] }),
        // A URL with user info inside the path, alone or joined to another.
        1 => {
            try out.appendSlice(alloc, "/r/");
            if (smith.index(2) == 0) {
                try out.appendSlice(alloc, fuzz_schemes[smith.index(fuzz_schemes.len)]);
                try appendUrlJoin(alloc, smith, out);
            }
            try appendMarkedNestedUrl(alloc, smith, out, false);
        },
        // User info after a leading `//`, which after an empty port is a
        // URL whose `:` the port took.
        2 => try out.print(alloc, "//{s}U:{s}P{s}@b.com/y", .{ fuzz_marker, fuzz_marker, fuzz_marker_ends[smith.index(fuzz_marker_ends.len)] }),
        else => try out.appendSlice(alloc, fuzz_paths[smith.index(fuzz_paths.len)]),
    }
    if (smith.index(3) != 0) {
        try out.append(alloc, '?');
        try appendMarkedPairs(alloc, smith, out);
    }
    if (smith.index(3) != 0) {
        try out.append(alloc, '#');
        if (smith.index(3) == 0) try out.appendSlice(alloc, "/cb?");
        try appendMarkedPairs(alloc, smith, out);
    }
}

fn appendMarkedPairs(alloc: Allocator, smith: *std.testing.Smith, out: *std.ArrayList(u8)) !void {
    for (0..smith.valueRangeAtMost(u8, 1, 4)) |n| {
        if (n > 0) try out.append(alloc, '&');
        switch (smith.index(4)) {
            0 => try out.appendSlice(alloc, fuzz_plain_segments[smith.index(fuzz_plain_segments.len)]),
            1 => try out.print(alloc, "{s}={s}V{s}", .{
                fuzz_credential_keys[smith.index(fuzz_credential_keys.len)],
                fuzz_marker,
                fuzz_marker_ends[smith.index(fuzz_marker_ends.len)],
            }),
            2 => try out.print(alloc, "v=sk-{s}ABCDEFGH{s}", .{ fuzz_marker, fuzz_marker_ends[smith.index(fuzz_marker_ends.len)] }),
            // A URL with user info as a value, or as the whole segment.
            else => {
                try out.appendSlice(alloc, fuzz_nested_url_keys[smith.index(fuzz_nested_url_keys.len)]);
                if (smith.index(3) == 0) {
                    try out.appendSlice(alloc, fuzz_schemes[smith.index(fuzz_schemes.len)]);
                    try appendUrlJoin(alloc, smith, out);
                }
                try appendMarkedNestedUrl(alloc, smith, out, true);
            },
        }
    }
}

/// A URL with `fuzz_marker` in its user name and its password, after a `&`
/// in its password and a `fuzz_user_info_breaks` before an `@` or a `#@`,
/// or as the value of a `;token=` after its host or in its path, to nest in
/// another URL's path, query or fragment. `in_pairs` tells whether it is in
/// a query or fragment.
fn appendMarkedNestedUrl(alloc: Allocator, smith: *std.testing.Smith, out: *std.ArrayList(u8), in_pairs: bool) !void {
    const scheme = fuzz_schemes[smith.index(fuzz_schemes.len)];
    const breaks: []const []const u8 = if (in_pairs) &fuzz_pairs_user_info_breaks else &fuzz_user_info_breaks;
    switch (smith.index(4)) {
        0 => try out.print(alloc, "{s}{s}U{s}:{s}P{s}@other.com/x", .{
            scheme,
            fuzz_marker,
            fuzz_user_name_ends[smith.index(fuzz_user_name_ends.len)],
            fuzz_marker,
            fuzz_marker_ends[smith.index(fuzz_marker_ends.len)],
        }),
        1 => try out.print(alloc, "{s}user:{s}&{s}{s}P{s}{s}", .{
            scheme,
            fuzz_ampersand_passwords[smith.index(fuzz_ampersand_passwords.len)],
            breaks[smith.index(breaks.len)],
            fuzz_marker,
            fuzz_marker_ends[smith.index(fuzz_marker_ends.len)],
            fuzz_user_info_ats[smith.index(fuzz_user_info_ats.len)],
        }),
        2 => try out.print(alloc, "{s}other.com{s}token={s}V{s}", .{
            scheme,
            fuzz_parameter_starts[smith.index(fuzz_parameter_starts.len)],
            fuzz_marker,
            fuzz_marker_ends[smith.index(fuzz_marker_ends.len)],
        }),
        else => try out.print(alloc, "{s}other.com/x{s}token={s}V{s}", .{
            scheme,
            fuzz_parameter_starts[smith.index(fuzz_parameter_starts.len)],
            fuzz_marker,
            fuzz_marker_ends[smith.index(fuzz_marker_ends.len)],
        }),
    }
}

fn fuzzUrlReader(_: void, smith: *std.testing.Smith) anyerror!void {
    const alloc = std.testing.allocator;
    const buffer = try alloc.alloc(u8, max_fuzz_reader_bytes);
    defer alloc.free(buffer);
    try expectReaderLaws(alloc, buffer[0..smith.slice(buffer)], null);

    var built: std.ArrayList(u8) = .empty;
    defer built.deinit(alloc);
    try appendMarkedUrl(alloc, smith, &built);
    try expectReaderLaws(alloc, built.items, fuzz_marker);
}

/// F1 to F5 of the FXC-3024 URL reader for one input.
fn expectReaderLaws(alloc: Allocator, text: []const u8, marker: ?[]const u8) !void {
    var shown: std.Io.Writer.Allocating = .init(alloc);
    defer shown.deinit();
    try url_reader.writeDisplay(&shown.writer, text);
    const output = shown.written();

    // F2: a secret part of a built URL never shows.
    if (marker) |secret| {
        if (std.mem.find(u8, output, secret) != null) {
            std.debug.print("shows the marker: {s}\n  from: {s}\n", .{ output, text });
            return error.TestUnexpectedResult;
        }
    }
    // F5: no control byte, and each byte more than the input is in a `[redacted]`.
    for (output) |byte| try std.testing.expect(byte >= 0x20 and byte != 0x7f);
    switch (url_reader.read(text)) {
        .unreadable => try std.testing.expectEqualStrings("[redacted URL]", output),
        .url => try std.testing.expect(output.len <= text.len + std.mem.count(u8, output, "[redacted]") * "[redacted]".len),
    }
    // F4: showing the output again changes nothing.
    var again: std.Io.Writer.Allocating = .init(alloc);
    defer again.deinit();
    try url_reader.writeDisplay(&again.writer, output);
    try std.testing.expectEqualStrings(output, again.written());
    // F3: a shown host is the host the fetch reads, and a URL the fetch takes reads.
    _ = try expectReaderMatchesFetch(alloc, text);
}
