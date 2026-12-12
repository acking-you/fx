//! The checks of a URL for the places in core and the gateway that read one with `std.Uri.parse`, for what that parser
//! takes and fx must not. It finds the last `]` and the last `:` of an authority that starts with `[`, so it takes
//! `https://[]/x` and `https://[::1]:foo]/x`, and reads `http://[::1]evil.test:8080/x` as host `[::1]` and port 8080,
//! dropping `evil.test`. It also keeps a space or a control character. Pure; nothing allocates.

const std = @import("std");

/// Whether `url` holds a space or an ASCII control character: a byte up to 0x20, or 0x7f. `std.http` writes a path into
/// the request line as it is, so a CR or LF there starts a header of the URL's own. A percent escape is not one.
pub fn hasSpaceOrControl(url: []const u8) bool {
    for (url) |byte| {
        if (byte <= 0x20 or byte == 0x7f) return true;
    }
    return false;
}

/// Whether the authority of `url` starts with `[` and is not an IPv6 literal that only a port follows: no `]`, an empty
/// `[]`, or after the first `]` anything but a port, which is `:` and then digits that fit 16 bits (the way
/// `discovery.parseUrl` reads one). A URL with another kind of authority is not bad here; `authorityPortIsBad` covers
/// the port of a host that is not bracketed.
pub fn bracketedAuthorityIsBad(url: []const u8) bool {
    const host_port = hostPort(url) orelse return false;
    if (host_port.len == 0 or host_port[0] != '[') return false;
    const close = std.mem.findScalar(u8, host_port, ']') orelse return true;
    if (close == 1) return true;
    const tail = host_port[close + 1 ..];
    if (tail.len == 0) return false;
    return tail[0] != ':' or !isPort(tail[1..]);
}

/// A port is digits that fit a `u16`: `std.fmt.parseInt` also takes a sign and separators, which no port has.
/// Whether `url` writes its port with anything but digits, for a host that is not bracketed: `https://x.test:+80/x`
/// and `https://x.test:8_0/x` read as a URL to `std.Uri.parse`, and `discovery.parseUrl` refuses them.
pub fn authorityPortIsBad(url: []const u8) bool {
    const host_port = hostPort(url) orelse return false;
    if (host_port.len == 0 or host_port[0] == '[') return false;
    const colon = std.mem.findScalarLast(u8, host_port, ':') orelse return false;
    return !digitPort(host_port[colon + 1 ..]);
}

/// Whether `url` is an endpoint fx may send to: https to any host, or plain
/// http to localhost, 127.0.0.1 or [::1], with no user name, password,
/// fragment, space or control character, and no bracketed host or port the
/// rules above refuse.
pub fn validateEndpoint(url: []const u8) error{InvalidEndpoint}!void {
    if (hasSpaceOrControl(url)) return error.InvalidEndpoint;
    const uri = std.Uri.parse(url) catch return error.InvalidEndpoint;
    if (uri.user != null or uri.password != null or uri.fragment != null) return error.InvalidEndpoint;
    const host_component = uri.host orelse return error.InvalidEndpoint;
    if (bracketedAuthorityIsBad(url) or authorityPortIsBad(url)) return error.InvalidEndpoint;
    if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) return;
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http")) return error.InvalidEndpoint;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = host_component.toRaw(&host_buf) catch return error.InvalidEndpoint;
    if (std.mem.eql(u8, host, "127.0.0.1") or std.ascii.eqlIgnoreCase(host, "localhost") or std.mem.eql(u8, host, "[::1]")) return;
    return error.InvalidEndpoint;
}

test "an endpoint is https, or plain http to the local host, with nothing that hides where it goes" {
    for ([_][]const u8{ "https://gateway.test/v1", "https://gateway.test:8443/v1", "http://localhost:3000/v1", "http://127.0.0.1:8080", "http://[::1]:9000/x" }) |url| {
        try validateEndpoint(url);
    }
    for ([_][]const u8{ "http://gateway.test/v1", "ftp://gateway.test", "https://user:pw@gateway.test", "https://gateway.test/#f", "https://gate way.test", "https://[]/x", "https://gateway.test:foo/x", "not a url" }) |url| {
        try std.testing.expectError(error.InvalidEndpoint, validateEndpoint(url));
    }
}

/// The host and port of `url`, without any `userinfo@` before them, or null
/// when `url` has no authority at all.
fn hostPort(url: []const u8) ?[]const u8 {
    const separator = std.mem.find(u8, url, "://") orelse return null;
    const after = url[separator + 3 ..];
    const authority = after[0 .. std.mem.findAny(u8, after, "/?#") orelse after.len];
    // RFC 3986: authority = [ userinfo "@" ] host [ ":" port ]. A `:` in the
    // userinfo is no port.
    const host_port = if (std.mem.findScalarLast(u8, authority, '@')) |at| authority[at + 1 ..] else authority;
    return host_port;
}

/// One or more ASCII digits: a port never carries a sign or a separator.
fn digitPort(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

fn isPort(digits: []const u8) bool {
    if (!digitPort(digits)) return false;
    _ = std.fmt.parseInt(u16, digits, 10) catch return false;
    return true;
}

/// Forms the rule refuses, and forms it leaves alone.
pub const bad_forms = [_][]const u8{
    "https://[]/x",                "https://[]:443/x",      "https://[]:0/x",           "https://[]?a=1",
    "https://[]#a",                "https://[]",            "https://[]:]",             "https://[::1]:foo]",
    "https://[::1]:80]",           "https://[::1]:80]/x",   "http://[]/x",              "http://[::1]:80]/x",
    "http://[]",                   "https://[::1]:/x",      "http://[::1]:/x",          "https://[::1]:65536/x",
    "https://[::1]:99999999999/x", "https://[::1]:-1/x",    "https://[::1]:0x50/x",     "https://[::1]:\xd9\xa8/x",
    "https://[::1]]/x",            "https://[::1]]:80/x",   "https://[[::1]]/x",        "https://[",
    "https://[/x",                 "https://[::1",          "https://[::1:80/x",        "https://[::1]x/x",
    "https://[::1]:80x/x",         "https://[::1]:80:80/x", "https://[]]/x",            "http://[::1]evil.test:8080/x",
    "http://[::1]\xc2\xa0:8080/x", "https://[::1]::1]",     "https://user@[::1]:+80/x", "https://[::1]:+80/x",
    "https://[::1]:8_0/x",
};

pub const good_forms = [_][]const u8{
    "https://[::1]/x",         "https://[::1]:443/x",         "https://[::1]:0/x",            "https://[::1]:65535/x",
    "https://[::1]",           "https://[::1]?a=1",           "https://[::1]#a",              "http://[::1]:80/x",
    "https://[fe80::1]:1/x",   "https://[::2]/x",             "http://[::1]:4321/api",        "https://example.test/x",
    "http://localhost:8080/x", "http://127.0.0.1:1234/token", "https://example.test:99999/x", "not a url",
    "",                        "https://u@example.test/x",    "https:///x",                   "http://:80/x",
    "https://exa]mple.test/x",
};

test "a port of a host that is not bracketed is digits" {
    const bad = [_][]const u8{
        "https://example.test:+80/x",  "https://example.test:8_0/x", "https://example.test:/x",
        "https://example.test:80x/x",  "https://example.test:-1/x",  "https://example.test:0x50/x",
        "https://example.test:443]/x",
    };
    for (bad) |url| try std.testing.expect(authorityPortIsBad(url));
    const good = [_][]const u8{
        "https://example.test/x",           "https://example.test:80/x",         "https://example.test:443/x",
        "https://example.test:65536/x",     "http://127.0.0.1:8080/x",           "https://[::1]:+80/x",
        "https://u@example.test/x",         "not a url",                         "",
        // `userinfo@` is not a port, and a `:` in it is no port either.
        "https://user:pass@example.test/x", "ftp://user:pass@example.test/file", "https://user@[::1]/x",
        "http://user:secret@proxy.corp",    "https://[::1]@evil.test/x",
    };
    for (good) |url| try std.testing.expect(!authorityPortIsBad(url));
}

test "the space and control rule holds each byte up to 0x20 and 0x7f, and no other byte" {
    for (0..0x100) |b| {
        const byte: u8 = @intCast(b);
        var buffer: [32]u8 = undefined;
        const url = try std.mem.print(&buffer, "https://x.test/a{c}b", .{byte});
        std.testing.expectEqual(byte <= 0x20 or byte == 0x7f, hasSpaceOrControl(url)) catch |err| {
            std.debug.print("byte 0x{x:0>2}\n", .{byte});
            return err;
        };
    }
    for ([_][]const u8{ "", "https://x.test/a%20b", "https://x.test/a%0Ab", "https://x.test/\xc3\xa9\xc2\xa0" }) |url| {
        try std.testing.expect(!hasSpaceOrControl(url));
    }
}

test "the rule refuses a bracketed authority that is no IPv6 literal with at most a port, and nothing else" {
    for (bad_forms) |url| {
        std.testing.expect(bracketedAuthorityIsBad(url)) catch |err| {
            std.debug.print("url {s}\n", .{url});
            return err;
        };
    }
    for (good_forms) |url| {
        std.testing.expect(!bracketedAuthorityIsBad(url)) catch |err| {
            std.debug.print("url {s}\n", .{url});
            return err;
        };
    }
}
