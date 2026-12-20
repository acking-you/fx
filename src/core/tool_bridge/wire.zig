//! fork(byok): the `fxtool` wire format between the client a command runs
//! (`client.zig`) and the session's bridge (`bridge.zig`), over one Unix
//! socket connection per call. Ported from upstream's `fx mcp call` wire
//! format, generalised from MCP tools to any tool of the session.
//!
//! The client sends one request line, a call, a lookup, or a question about
//! its own session:
//!
//!   {"v":1,"token":"<64 hex digits>","op":"call","tool":"read_file","arguments":{...}}
//!   {"v":1,"token":"<64 hex digits>","op":"list"}
//!   {"v":1,"token":"<64 hex digits>","op":"list","filter":"web"}
//!   {"v":1,"token":"<64 hex digits>","op":"search","query":"read a file"}
//!   {"v":1,"token":"<64 hex digits>","op":"help","tool":"read_file"}
//!   {"v":1,"token":"<64 hex digits>","op":"hello"}
//!   {"v":1,"token":"<64 hex digits>","op":"info"}
//!
//! and the bridge answers with one header line and the bytes it announces:
//!
//!   {"v":1,"status":"ok","bytes":1234}\n<1234 bytes>
//!
//! `status` is `ok` (the bytes are the tool's data), `tool_error` (the
//! tool's error), `failed` or `denied` (what went wrong), or `refused`, with
//! `reason` naming the refusal. The format is pure, with no I/O, so it is
//! tested on bytes. One function here does I/O: `openLiveFile`, the open of
//! the bridge's live file that the socket sweep and the client share.
const std = @import("std");
const fmt_rt = @import("../shared/fmt_rt.zig");
const capability_mod = @import("capability.zig");
const bridge_core = @import("core.zig");
const json_depth = @import("../shared/json_depth.zig");
const text_utils = @import("../shared/text_utils.zig");
const child_env = @import("../child_env/child_env.zig");
const io_mod = @import("../shared/io.zig");

const Allocator = std.mem.Allocator;

/// The bridge's socket, for commands the session's shell tool runs. `child_env`
/// owns the name, and removes it from every program the bridge did not register.
pub const socket_env = child_env.bridge_socket_name;
/// The token of the command that runs `fxtool`, valid until that command ends.
pub const token_env = child_env.bridge_token_name;
/// fork(byok): the absolute path of `fxtool`, for a command whose shell set
/// `PATH` anew in its startup files.
pub const bin_env = child_env.bridge_bin_name;
/// The file beside the socket that the bridge holds an exclusive lock on while
/// it runs. The system lets the lock go when fx ends, even when it is killed,
/// so a client that is refused can tell a dead fx from a full listen queue.
pub const live_file = "live";

/// The path of the live file beside the socket at `socket_path`, written in
/// `buffer`, or null when the socket path has no directory or does not fit.
pub fn livePath(buffer: []u8, socket_path: []const u8) ?[]const u8 {
    const dir = std.Io.Dir.path.dirname(socket_path) orelse return null;
    var writer: std.Io.Writer = .fixed(buffer);
    fmt_rt.print(&writer, "{s}" ++ std.Io.Dir.path.sep_str ++ "{s}", .{ dir, live_file }) catch return null;
    return writer.buffered();
}

/// Opens the live file `sub_path` in `dir` in one step, without following a
/// link and without waiting, and keeps it only when it is a regular file with
/// no other name. A FIFO that no process writes would make a plain open wait
/// forever (`tests/tla/tool_bridge/SocketSweep.tla` NeverStuck), and a link or
/// a second name would lead its reader to the lock of a file outside the
/// folder (`HostileUntouched`). The kind and the links are read from the open
/// file itself, so no swap of the name between a check and the open gets past
/// them. A bridge's own live file has one name, from its create until its
/// stop removes it. fork(byok): Windows has no FIFO a file open can meet, so
/// there the open is std's own, opening a link itself rather than its target.
pub fn openLiveFile(io: std.Io, dir: std.Io.Dir, sub_path: []const u8) !std.Io.File {
    if (comptime @import("builtin").target.os.tag == .windows) {
        const live = try dir.openFile(io, sub_path, .{ .allow_directory = false, .follow_symlinks = false });
        errdefer live.close(io);
        return checkedLiveFile(io, live);
    }
    var flags: std.posix.O = .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .NOFOLLOW = true, .CLOEXEC = true };
    if (@hasField(std.posix.O, "NOCTTY")) flags.NOCTTY = true;
    const fd = try io_mod.openat(dir.handle, sub_path, flags, 0);
    const live: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
    errdefer live.close(io);
    return checkedLiveFile(io, live);
}

/// `live` when it is a regular file with one name.
fn checkedLiveFile(io: std.Io, live: std.Io.File) !std.Io.File {
    const stat = try live.stat(io);
    if (stat.kind != .file) return error.NotRegularFile;
    if (stat.nlink != 1) return error.OtherNames;
    return live;
}

/// The longest request line the bridge reads.
pub const max_request_bytes: usize = 1024 * 1024;
/// The longest reply header line the client reads.
pub const max_header_bytes: usize = 4 * 1024;
/// The deepest arguments object a call may carry: the depth fx takes from a
/// model's tool call (`json_depth.max_depth`), so every check on the way to
/// the tool (argument repair and a host tool's JSON-RPC frame included)
/// accepts what fxtool sends. fork(byok)
pub const max_arguments_depth: usize = json_depth.max_depth;
/// The deepest request line: the outer request object plus its arguments. The check runs before the parse
/// because std.json.Stringify aborts past 256 levels, and the arguments are written back out with it.
pub const max_request_depth: usize = max_arguments_depth + 1;

pub const token_hex_len = 2 * @sizeOf(bridge_core.Token);

pub fn tokenHex(token: bridge_core.Token) [token_hex_len]u8 {
    return std.fmt.bytesToHex(token, .lower);
}

/// The token a hex string names, or null when it names none.
pub fn parseToken(hex: []const u8) ?bridge_core.Token {
    if (hex.len != token_hex_len) return null;
    var token: bridge_core.Token = undefined;
    _ = std.fmt.hexToBytes(&token, hex) catch return null;
    return token;
}

/// fork(byok): the token at the start of a request line, as `writeRequest`
/// writes it (`{"v":<digits>,"token":"<64 hex>"`), read without parsing the
/// rest, so the bridge builds no JSON for a sender that holds no token in
/// force. Null for a line that does not start so.
pub fn peekToken(line: []const u8) ?bridge_core.Token {
    const head = "{\"v\":";
    if (!std.mem.startsWith(u8, line, head)) return null;
    var at: usize = head.len;
    const digits_start = at;
    while (at < line.len and at - digits_start < 10 and std.ascii.isDigit(line[at])) at += 1;
    if (at == digits_start) return null;
    const key = ",\"token\":\"";
    if (!std.mem.startsWith(u8, line[at..], key)) return null;
    at += key.len;
    if (line.len < at + token_hex_len + 1 or line[at + token_hex_len] != '"') return null;
    return parseToken(line[at .. at + token_hex_len]);
}

test "fork(byok): peekToken reads the token a request line starts with, and nothing else" {
    var token: bridge_core.Token = undefined;
    for (&token, 0..) |*byte, index| byte.* = @intCast(index * 7);
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try writeRequest(&writer, token, .{ .call = .{ .tool = "read_file", .arguments_json = "{}" } });
    try std.testing.expectEqual(token, peekToken(writer.buffered()).?);
    const hex = tokenHex(token);
    const shuffled = try std.mem.print(buffer[128..], "{{\"token\":\"{s}\",\"v\":1}}", .{&hex});
    try std.testing.expect(peekToken(shuffled) == null);
    try std.testing.expect(peekToken("{\"v\":1,\"token\":\"abc\"}") == null);
    try std.testing.expect(peekToken("{\"v\":,\"token\":\"\"}") == null);
    try std.testing.expect(peekToken("") == null);
}

/// What a request asks for.
pub const Operation = union(enum) {
    /// Run `tool` with the arguments object, as JSON text.
    call: struct { tool: []const u8, arguments_json: []const u8 },
    /// The tools whose names contain the text; "" for every tool.
    list: []const u8,
    search: []const u8,
    help: []const u8,
    /// The protocol, this fx's version, and the operations and limits of
    /// the token (`bridge_core.ContextOp.hello`).
    hello,
    /// `hello`'s answer and the session and agent the token's command acts
    /// for (`bridge_core.ContextOp.info`).
    info,

    /// The lookup this operation is, or null for a call or a context op.
    pub fn lookup(self: Operation) ?capability_mod.Lookup {
        return switch (self) {
            .call, .hello, .info => null,
            .list => |filter| .{ .list = filter },
            .search => |query| .{ .search = query },
            .help => |tool| .{ .help = tool },
        };
    }

    /// The context request this operation is, or null: it asks about the
    /// token's own session, and the bridge answers it at once
    /// (upstream vercel-labs/fx `tests/tla/mcp_call/spec/McpCall.tla` ContextNeverWaits).
    pub fn context(self: Operation) ?bridge_core.ContextOp {
        return switch (self) {
            .hello => .hello,
            .info => .info,
            .call, .list, .search, .help => null,
        };
    }

    /// What the request names, for logs and messages.
    pub fn subject(self: Operation) []const u8 {
        return switch (self) {
            .call => |value| value.tool,
            .list, .search, .help => |text| text,
            .hello, .info => "",
        };
    }
};

pub const Request = struct {
    version: u32,
    /// Null when the client sent no well-formed token.
    token: ?bridge_core.Token,
    operation: Operation,
};

pub const RequestError = error{ MalformedRequest, OutOfMemory };

/// Parses one request line. The result borrows from `arena`.
pub fn parseRequest(arena: Allocator, line: []const u8) RequestError!Request {
    if (json_depth.exceedsDepth(line, max_request_depth)) return error.MalformedRequest;
    // fork(byok): numbers stay as written, so a tool gets `1.0` or a long
    // decimal exactly as the command sent it.
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{ .parse_numbers = false }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedRequest,
    };
    if (value != .object) return error.MalformedRequest;
    const object = value.object;
    const version_value = object.get("v") orelse return error.MalformedRequest;
    if (version_value != .number_string) return error.MalformedRequest;
    const version = std.fmt.parseInt(u32, version_value.number_string, 10) catch return error.MalformedRequest;
    const token = object.get("token") orelse return error.MalformedRequest;
    if (token != .string) return error.MalformedRequest;
    const op = object.get("op") orelse return error.MalformedRequest;
    if (op != .string) return error.MalformedRequest;
    const kind = std.meta.stringToEnum(std.meta.Tag(Operation), op.string) orelse return error.MalformedRequest;
    const operation: Operation = switch (kind) {
        .call => blk: {
            const arguments = object.get("arguments") orelse return error.MalformedRequest;
            if (arguments != .object) return error.MalformedRequest;
            var out: std.Io.Writer.Allocating = .init(arena);
            text_utils.writeJsonCompact(arguments, &out.writer) catch return error.OutOfMemory;
            break :blk .{ .call = .{ .tool = try nonEmptyString(object, "tool"), .arguments_json = out.written() } };
        },
        .list => .{ .list = try optionalString(object, "filter") },
        .search => .{ .search = try nonEmptyString(object, "query") },
        .help => .{ .help = try nonEmptyString(object, "tool") },
        .hello => .hello,
        .info => .info,
    };
    return .{
        .version = version,
        .token = parseToken(token.string),
        .operation = operation,
    };
}

fn optionalString(object: std.json.ObjectMap, key: []const u8) RequestError![]const u8 {
    const value = object.get(key) orelse return "";
    if (value != .string) return error.MalformedRequest;
    return value.string;
}

fn nonEmptyString(object: std.json.ObjectMap, key: []const u8) RequestError![]const u8 {
    const value = object.get(key) orelse return error.MalformedRequest;
    if (value != .string or value.string.len == 0) return error.MalformedRequest;
    return value.string;
}

/// Writes one request line. A call's `arguments_json` must be a JSON object.
pub fn writeRequest(writer: *std.Io.Writer, token: bridge_core.Token, operation: Operation) std.Io.Writer.Error!void {
    const hex = tokenHex(token);
    try fmt_rt.print(writer, "{{\"v\":{d},\"token\":\"{s}\",\"op\":\"{s}\"", .{ bridge_core.protocol_version, &hex, @tagName(operation) });
    switch (operation) {
        .call => |value| {
            try writer.writeAll(",\"tool\":");
            try text_utils.writeJsonCompact(value.tool, writer);
            try writer.writeAll(",\"arguments\":");
            try writer.writeAll(value.arguments_json);
        },
        .list => |filter| if (filter.len > 0) try writeField(writer, "filter", filter),
        .search => |query| try writeField(writer, "query", query),
        .help => |tool| try writeField(writer, "tool", tool),
        .hello, .info => {},
    }
    try writer.writeAll("}\n");
}

/// fork(byok): the length of the line `writeRequest` writes, so a client can
/// refuse a request over `max_request_bytes` before it sends any of it.
pub fn requestBytes(token: bridge_core.Token, operation: Operation) usize {
    var counter: std.Io.Writer.Discarding = .init(&.{});
    writeRequest(&counter.writer, token, operation) catch unreachable;
    return @intCast(counter.fullCount());
}

fn writeField(writer: *std.Io.Writer, comptime key: []const u8, text: []const u8) std.Io.Writer.Error!void {
    try writer.writeAll(",\"" ++ key ++ "\":");
    try text_utils.writeJsonCompact(text, writer);
}

pub const Status = enum { ok, tool_error, failed, denied, refused };

/// Why the bridge refused a request: the core's refusals, and the two the
/// shell decides before the core sees a request. fx v0.0.18's client knows
/// only these reasons and reads any other as a lost connection, so a request
/// whose wait for a turn ran out goes out as `unauthorized` with its own words.
pub const Reason = enum {
    closed,
    unauthorized,
    unsupported_version,
    busy,
    /// The request line was not a request.
    malformed,
    /// The request line was longer than `max_request_bytes`.
    too_large,

    pub fn fromRefusal(refusal: bridge_core.Refusal) Reason {
        return switch (refusal) {
            .closed => .closed,
            .unauthorized => .unauthorized,
            .unsupported_version => .unsupported_version,
            .busy => .busy,
        };
    }
};

/// fork(byok): what the client prints on standard error after a call's
/// result that does not go to a terminal. A command that loops over many
/// inputs would otherwise get one summary line for every call.
pub const Summary = enum {
    /// The result's shape summary.
    full,
    /// The summary, then one line that says later calls of the command
    /// print none.
    last,
    /// Nothing.
    none,
};

pub const Header = struct {
    status: Status,
    reason: ?Reason = null,
    /// With `failed`: the tool ran, and its answer was larger than fx takes
    /// from one call, so none of it came. A client from before this key
    /// ignores it and reads a failure with the same words.
    too_large: bool = false,
    /// fork(byok): with `ok`. A client from before this key prints the
    /// summary for every call.
    summary: Summary = .full,
    bytes: u64,
};

pub fn writeHeader(writer: *std.Io.Writer, header: Header) std.Io.Writer.Error!void {
    try fmt_rt.print(writer, "{{\"v\":{d},\"status\":\"{s}\"", .{ bridge_core.protocol_version, @tagName(header.status) });
    if (header.reason) |reason| try fmt_rt.print(writer, ",\"reason\":\"{s}\"", .{@tagName(reason)});
    if (header.too_large) try writer.writeAll(",\"too_large\":true");
    if (header.summary != .full) try fmt_rt.print(writer, ",\"summary\":\"{s}\"", .{@tagName(header.summary)});
    try fmt_rt.print(writer, ",\"bytes\":{d}}}\n", .{header.bytes});
}

pub const HeaderError = error{ MalformedReply, UnsupportedReply, OutOfMemory };

/// Parses a reply header line, without its newline.
pub fn parseHeader(arena: Allocator, line: []const u8) HeaderError!Header {
    if (json_depth.exceeds(line)) return error.MalformedReply;
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MalformedReply,
    };
    if (value != .object) return error.MalformedReply;
    const version = value.object.get("v") orelse return error.MalformedReply;
    if (version != .integer) return error.MalformedReply;
    if (version.integer != bridge_core.protocol_version) return error.UnsupportedReply;
    const status = value.object.get("status") orelse return error.MalformedReply;
    if (status != .string) return error.MalformedReply;
    const bytes = value.object.get("bytes") orelse return error.MalformedReply;
    if (bytes != .integer or bytes.integer < 0) return error.MalformedReply;
    const reason: ?Reason = if (value.object.get("reason")) |raw| blk: {
        if (raw != .string) return error.MalformedReply;
        break :blk std.meta.stringToEnum(Reason, raw.string) orelse return error.MalformedReply;
    } else null;
    const too_large = if (value.object.get("too_large")) |raw| blk: {
        if (raw != .bool) return error.MalformedReply;
        break :blk raw.bool;
    } else false;
    // fork(byok): a word a later bridge may add reads as the full summary.
    const summary: Summary = if (value.object.get("summary")) |raw| blk: {
        if (raw != .string) return error.MalformedReply;
        break :blk std.meta.stringToEnum(Summary, raw.string) orelse .full;
    } else .full;
    return .{
        .status = std.meta.stringToEnum(Status, status.string) orelse return error.MalformedReply,
        .reason = reason,
        .too_large = too_large,
        .summary = summary,
        .bytes = @intCast(bytes.integer),
    };
}

test "fork(byok): a reply says how much summary its client prints, and leaves the key out for the full one" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(arena);
    try writeHeader(&out.writer, .{ .status = .ok, .summary = .last, .bytes = 7 });
    try std.testing.expectEqualStrings("{\"v\":1,\"status\":\"ok\",\"summary\":\"last\",\"bytes\":7}\n", out.written());
    try std.testing.expectEqual(Summary.last, (try parseHeader(arena, out.written()[0 .. out.written().len - 1])).summary);
    try std.testing.expectEqual(Summary.none, (try parseHeader(arena, "{\"v\":1,\"status\":\"ok\",\"summary\":\"none\",\"bytes\":7}")).summary);
    // The full summary keeps the line a client from before the key reads.
    out.clearRetainingCapacity();
    try writeHeader(&out.writer, .{ .status = .ok, .bytes = 7 });
    try std.testing.expectEqualStrings("{\"v\":1,\"status\":\"ok\",\"bytes\":7}\n", out.written());
    try std.testing.expectEqual(Summary.full, (try parseHeader(arena, "{\"v\":1,\"status\":\"ok\",\"bytes\":7}")).summary);
    // A word this client does not know is the full summary, not an error.
    try std.testing.expectEqual(Summary.full, (try parseHeader(arena, "{\"v\":1,\"status\":\"ok\",\"summary\":\"brief\",\"bytes\":7}")).summary);
    try std.testing.expectError(error.MalformedReply, parseHeader(arena, "{\"v\":1,\"status\":\"ok\",\"summary\":true,\"bytes\":7}"));
}

test "a result too large is a failure that says so, which a client that knows no such key reads as a failure" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(arena);
    try writeHeader(&out.writer, .{ .status = .failed, .too_large = true, .bytes = 42 });
    const line = out.written();
    try std.testing.expectEqualStrings("{\"v\":1,\"status\":\"failed\",\"too_large\":true,\"bytes\":42}\n", line);
    const parsed = try parseHeader(arena, line[0 .. line.len - 1]);
    try std.testing.expectEqual(Status.failed, parsed.status);
    try std.testing.expect(parsed.too_large);
    try std.testing.expectEqual(@as(u64, 42), parsed.bytes);
    // Every other reply leaves the key out, so its line is as before.
    out.clearRetainingCapacity();
    try writeHeader(&out.writer, .{ .status = .failed, .bytes = 3 });
    try std.testing.expectEqualStrings("{\"v\":1,\"status\":\"failed\",\"bytes\":3}\n", out.written());
    try std.testing.expect(!(try parseHeader(arena, "{\"v\":1,\"status\":\"failed\",\"bytes\":3}")).too_large);
    try std.testing.expectError(error.MalformedReply, parseHeader(arena, "{\"v\":1,\"status\":\"failed\",\"too_large\":\"yes\",\"bytes\":3}"));
}

test "fork(byok): a request keeps its numbers as written" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = "{\"a\":1.0,\"b\":1.5e3,\"c\":123456789012345678901234567890.5,\"d\":-7}";
    var out: std.Io.Writer.Allocating = .init(arena);
    try writeRequest(&out.writer, @splat(0xab), .{ .call = .{ .tool = "t", .arguments_json = arguments } });
    const line = out.written();
    const parsed = try parseRequest(arena, line[0 .. line.len - 1]);
    try std.testing.expectEqual(@as(u32, 1), parsed.version);
    try std.testing.expectEqualStrings(arguments, parsed.operation.call.arguments_json);
    try std.testing.expectError(error.MalformedRequest, parseRequest(arena, "{\"v\":1.0,\"token\":\"x\",\"op\":\"info\"}"));
}

test "a request line round-trips, and a bad token parses as no token" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const token: bridge_core.Token = @splat(0xab);
    var out: std.Io.Writer.Allocating = .init(arena);
    try writeRequest(&out.writer, token, .{ .call = .{ .tool = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" } });
    try std.testing.expectEqual(out.written().len, requestBytes(token, .{ .call = .{ .tool = "read_file", .arguments_json = "{\"path\":\"a.txt\"}" } }));
    const line = out.written();
    try std.testing.expect(std.mem.endsWith(u8, line, "}\n"));
    const parsed = try parseRequest(arena, line[0 .. line.len - 1]);
    try std.testing.expectEqual(@as(u32, 1), parsed.version);
    try std.testing.expectEqualSlices(u8, &token, &parsed.token.?);
    try std.testing.expectEqualStrings("read_file", parsed.operation.call.tool);
    try std.testing.expectEqualStrings("{\"path\":\"a.txt\"}", parsed.operation.call.arguments_json);

    const forged = try parseRequest(arena, "{\"v\":1,\"token\":\"nothex\",\"op\":\"call\",\"tool\":\"t\",\"arguments\":{}}");
    try std.testing.expect(forged.token == null);
}

test "hello and info round-trip with no fields, and are context requests, not lookups" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const token: bridge_core.Token = @splat(0x02);
    for ([_]Operation{ .hello, .info }, [_]bridge_core.ContextOp{ .hello, .info }) |operation, op| {
        var out: std.Io.Writer.Allocating = .init(arena);
        try writeRequest(&out.writer, token, operation);
        const line = out.written();
        try std.testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ "{\"v\":1,\"token\":\"", &tokenHex(token), "\",\"op\":\"", @tagName(op), "\"}\n" }), line);
        const parsed = try parseRequest(arena, line[0 .. line.len - 1]);
        try std.testing.expectEqual(op, parsed.operation.context().?);
        try std.testing.expect(parsed.operation.lookup() == null);
    }
    // Calls and lookups are not context requests.
    for ([_]Operation{ .{ .list = "web" }, .{ .call = .{ .tool = "t", .arguments_json = "{}" } } }) |operation| {
        try std.testing.expect(operation.context() == null);
    }
    // A field a context request does not take is not read.
    const extra = try parseRequest(arena, "{\"v\":1,\"token\":\"nothex\",\"op\":\"info\",\"tool\":\"x\"}");
    try std.testing.expectEqual(bridge_core.ContextOp.info, extra.operation.context().?);
}

test "each lookup round-trips with its text, quotes included" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const token: bridge_core.Token = @splat(0x01);
    for ([_]Operation{
        .{ .list = "web" },
        .{ .search = "open \"issues\" for me" },
        .{ .help = "read_file" },
    }) |operation| {
        var out: std.Io.Writer.Allocating = .init(arena);
        try writeRequest(&out.writer, token, operation);
        const line = out.written();
        const parsed = try parseRequest(arena, line[0 .. line.len - 1]);
        try std.testing.expectEqual(std.meta.activeTag(operation), std.meta.activeTag(parsed.operation));
        try std.testing.expectEqualStrings(operation.subject(), parsed.operation.subject());
        try std.testing.expect(parsed.operation.lookup() != null);
    }
}

test "garbage request lines are malformed" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{
        "",
        "not json",
        "[]",
        "{\"v\":1,\"token\":\"\",\"tool\":\"t\",\"arguments\":{}}",
        "{\"v\":1,\"token\":\"\",\"op\":\"run\",\"tool\":\"t\",\"arguments\":{}}",
        "{\"v\":1,\"token\":\"\",\"op\":\"call\",\"tool\":\"t\"}",
        "{\"v\":1,\"token\":\"\",\"op\":\"call\",\"tool\":\"t\",\"arguments\":[]}",
        "{\"v\":-1,\"token\":\"\",\"op\":\"call\",\"tool\":\"t\",\"arguments\":{}}",
        "{\"v\":1,\"token\":7,\"op\":\"call\",\"tool\":\"t\",\"arguments\":{}}",
        "{\"v\":1,\"token\":\"\",\"op\":\"call\",\"tool\":\"\",\"arguments\":{}}",
        "{\"v\":1,\"token\":\"\",\"op\":\"list\",\"filter\":7}",
        "{\"v\":1,\"token\":\"\",\"op\":\"search\",\"query\":\"\"}",
        "{\"v\":1,\"token\":\"\",\"op\":\"help\",\"tool\":7}",
    }) |line| try std.testing.expectError(error.MalformedRequest, parseRequest(arena, line));
}

test "a reply header round-trips and rejects another version" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(arena);
    try writeHeader(&out.writer, .{ .status = .refused, .reason = .busy, .bytes = 12 });
    const line = out.written();
    const header = try parseHeader(arena, line[0 .. line.len - 1]);
    try std.testing.expectEqual(Status.refused, header.status);
    try std.testing.expectEqual(Reason.busy, header.reason.?);
    try std.testing.expectEqual(@as(u64, 12), header.bytes);
    try std.testing.expectError(error.UnsupportedReply, parseHeader(arena, "{\"v\":2,\"status\":\"ok\",\"bytes\":0}"));
    try std.testing.expectError(error.MalformedReply, parseHeader(arena, "{\"v\":1,\"status\":\"maybe\",\"bytes\":0}"));
}

/// An arguments object nested `levels` deep: `{}` at the core, one `{"a":` around it per level.
fn nestedArguments(comptime levels: usize) []const u8 {
    return text_utils.repeat("{\"a\":", levels - 1) ++ "{}" ++ text_utils.repeat("}", levels - 1);
}

/// A call's request line whose arguments are `arguments`.
fn callLine(comptime arguments: []const u8) []const u8 {
    return "{\"v\":1,\"token\":\"" ++ text_utils.repeat("ab", 32) ++ "\",\"op\":\"call\",\"tool\":\"read_file\",\"arguments\":" ++ arguments ++ "}";
}

/// A reply header whose extra field nests `levels` deep, counting the header's own object.
fn headerNested(comptime levels: usize) []const u8 {
    return "{\"v\":1,\"status\":\"ok\",\"bytes\":0,\"x\":" ++ text_utils.repeat("[", levels - 1) ++ text_utils.repeat("]", levels - 1) ++ "}";
}

test "a request whose arguments nest as deep as allowed parses and keeps its arguments text" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = comptime nestedArguments(max_arguments_depth);
    const parsed = try parseRequest(arena, comptime callLine(arguments));
    try std.testing.expectEqualStrings(arguments, parsed.operation.call.arguments_json);
}

test "a request whose arguments nest one level past the limit is malformed" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectError(error.MalformedRequest, parseRequest(arena_state.allocator(), comptime callLine(nestedArguments(max_arguments_depth + 1))));
}

test "a request whose arguments nest 300 levels is refused before the parse" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectError(error.MalformedRequest, parseRequest(arena_state.allocator(), comptime callLine(nestedArguments(300))));
}

test "a reply header nested 65 levels is malformed" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectError(error.MalformedReply, parseHeader(arena_state.allocator(), headerNested(65)));
}

test "a reply header nested 64 levels still parses" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const header = try parseHeader(arena_state.allocator(), headerNested(64));
    try std.testing.expectEqual(Status.ok, header.status);
}

test "fxtool's request and reply lines parse or are refused on fuzzed bytes, and what parses keeps its laws" {
    try std.testing.fuzz({}, fuzzWireLines, .{
        .corpus = &(@import("fuzz_seed").slices(.{
            callLine("{\"path\":\"a.txt\"}"),
            "{\"v\":1,\"token\":\"" ++ text_utils.repeat("ab", 32) ++ "\",\"op\":\"list\",\"filter\":\"web\"}",
            "{\"v\":1,\"token\":\"" ++ text_utils.repeat("ab", 32) ++ "\",\"op\":\"search\",\"query\":\"open issues\"}",
            "{\"v\":1,\"token\":\"" ++ text_utils.repeat("ab", 32) ++ "\",\"op\":\"help\",\"tool\":\"read_file\"}",
            "{\"v\":1,\"token\":\"" ++ text_utils.repeat("ab", 32) ++ "\",\"op\":\"hello\"}",
            "{\"v\":1,\"token\":\"" ++ text_utils.repeat("ab", 32) ++ "\",\"op\":\"info\"}",
            callLine(nestedArguments(max_arguments_depth)),
            callLine(nestedArguments(300)),
            callLine(nestedArguments(max_arguments_depth + 1)),
            "{\"v\":1,\"status\":\"ok\",\"bytes\":1234}",
            "{\"v\":1,\"status\":\"failed\",\"too_large\":true,\"bytes\":42}",
            headerNested(65),
        })),
    });
}

/// The most bytes of a line the fuzz test reads.
const fuzz_wire_line_bytes = 4096;

/// Whatever the bytes, `parseRequest` and `parseHeader` each return a value or refuse, and never panic.
/// A call that parses keeps arguments that are a JSON object within the limit. A header that parses
/// writes back to the same status, reason, byte count, and too-large mark.
fn fuzzWireLines(_: void, smith: *std.testing.Smith) !void {
    var buffer: [fuzz_wire_line_bytes]u8 = undefined;
    const len: usize = @intCast(smith.slice(&buffer));
    const line = buffer[0..len];
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (parseRequest(arena, line)) |request| {
        switch (request.operation) {
            .call => |call| {
                const arguments = try std.json.parseFromSliceLeaky(std.json.Value, arena, call.arguments_json, .{});
                try std.testing.expect(arguments == .object);
                try std.testing.expect(!json_depth.exceedsDepth(call.arguments_json, max_arguments_depth));
            },
            else => {},
        }
    } else |err| switch (err) {
        error.MalformedRequest => {},
        error.OutOfMemory => return err,
    }

    if (parseHeader(arena, line)) |header| {
        var out: std.Io.Writer.Allocating = .init(arena);
        try writeHeader(&out.writer, header);
        const written = out.written();
        const again = try parseHeader(arena, written[0 .. written.len - 1]);
        try std.testing.expectEqual(header.status, again.status);
        try std.testing.expectEqual(header.reason, again.reason);
        try std.testing.expectEqual(header.bytes, again.bytes);
        try std.testing.expectEqual(header.too_large, again.too_large);
    } else |err| switch (err) {
        error.MalformedReply, error.UnsupportedReply => {},
        error.OutOfMemory => return err,
    }
}
