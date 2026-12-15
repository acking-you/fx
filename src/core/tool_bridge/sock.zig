//! fork(byok): the bridge's sockets on each platform (`docs/fork-port/code-mode.md`
//! "Platforms"). Linux and macOS listen on a Unix socket in the bridge's
//! private folder. Windows listens on a loopback TCP port instead, since a
//! plain x86_64-windows build cannot count on Unix sockets (Windows 10 1803
//! and later), and writes `127.0.0.1:PORT` into a file where the socket would
//! be, so `FX_TOOL_SOCKET` names a path in the folder everywhere and the live
//! file beside it means the same. Any local program can reach a loopback
//! port, so there the 32-byte token is the only key; it already is the key
//! on a Unix socket too.
//!
//! The server waits with `poll` on its sockets and a wake pipe. Windows has
//! no pipe that `WSAPoll` waits on, and std's Windows sockets are AFD handles
//! that `WSAPoll` cannot wait on, so there the server uses Winsock itself,
//! loaded at run time as `windows_clipboard.zig` loads user32, so libfx links
//! nothing new, and a wake is a connected loopback socket pair. The client
//! (`fxtool`) needs no waits of its own and connects through `std.Io.net`.
const std = @import("std");
const builtin = @import("builtin");
const io_mod = @import("../shared/io.zig");
const poll_once = @import("../shared/poll_once.zig");

const posix = std.posix;

pub const is_windows = builtin.target.os.tag == .windows;

/// A socket the server polls. On Windows, a Winsock `SOCKET`.
pub const Socket = if (is_windows) usize else posix.socket_t;

/// One entry of a poll: `WSAPOLLFD` on Windows, `pollfd` elsewhere.
pub const PollFd = if (is_windows) extern struct {
    fd: Socket,
    events: i16,
    revents: i16,
} else posix.pollfd;

/// The poll events the bridge asks for and reads. Windows' `POLLIN` holds
/// `POLLRDBAND`, which a TCP socket never reports, so `in` is `POLLRDNORM`.
pub const poll_in: i16 = if (is_windows) 0x0100 else posix.POLL.IN;
pub const poll_out: i16 = if (is_windows) 0x0010 else posix.POLL.OUT;
/// A peer that closed, an error, or a socket that is not one.
pub const poll_gone: i16 = if (is_windows) 0x0001 | 0x0002 | 0x0004 else posix.POLL.HUP | posix.POLL.ERR | posix.POLL.NVAL;

pub fn pollFd(socket: Socket, events: i16) PollFd {
    return .{ .fd = socket, .events = events, .revents = 0 };
}

pub const Outcome = poll_once.Outcome;
pub const PollError = error{ SystemResources, Unexpected };

/// Waits at most `timeout_ms` for an event on `fds`, in one call
/// (`poll_once.pollOnce`). A negative timeout waits not at all.
pub fn pollOnce(fds: []PollFd, timeout_ms: i64) PollError!Outcome {
    if (comptime !is_windows) return poll_once.pollOnce(fds, timeout_ms) catch |err| switch (err) {
        error.SystemResources => error.SystemResources,
        else => error.Unexpected,
    };
    const api = winsock() catch return error.Unexpected;
    const timeout: i32 = @intCast(std.math.clamp(timeout_ms, 0, std.math.maxInt(i32)));
    const rc = api.WSAPoll(fds.ptr, @intCast(fds.len), timeout);
    if (rc < 0) return switch (api.WSAGetLastError()) {
        wsa.EINTR => .interrupted,
        wsa.ENOBUFS => error.SystemResources,
        else => error.Unexpected,
    };
    return if (rc == 0) .timed_out else .ready;
}

/// `pollOnce`, waiting again after an interruption, so the wait may run
/// longer than `timeout_ms` under a stream of signals. Returns how many
/// entries have events.
pub fn poll(fds: []PollFd, timeout_ms: i64) PollError!usize {
    while (true) switch (try pollOnce(fds, timeout_ms)) {
        .interrupted => continue,
        .timed_out => return 0,
        .ready => {
            var ready: usize = 0;
            for (fds) |fd| {
                if (fd.revents != 0) ready += 1;
            }
            return ready;
        },
    };
}

/// What a read from a socket gave.
pub const Received = union(enum) {
    bytes: usize,
    /// The peer closed its end.
    closed,
    /// Nothing to read now, or a signal came first.
    again,
    /// The read failed; the name of the errno or Winsock error.
    failed: []const u8,
};

/// Reads into `buffer`, waiting when the socket blocks.
pub fn recv(socket: Socket, buffer: []u8) Received {
    return recvFlags(socket, buffer, 0);
}

/// Peeks at one byte without taking it and without waiting.
pub fn peekByte(socket: Socket) Received {
    var probe: [1]u8 = undefined;
    // A Windows socket the bridge peeks at is already non-blocking (`accept`).
    const flags: i32 = if (is_windows) wsa.MSG_PEEK else posix.MSG.PEEK | posix.MSG.DONTWAIT;
    return recvFlags(socket, &probe, flags);
}

fn recvFlags(socket: Socket, buffer: []u8, flags: i32) Received {
    if (comptime is_windows) {
        const api = winsock() catch return .{ .failed = "WinsockUnavailable" };
        const rc = api.recv(socket, buffer.ptr, @intCast(@min(buffer.len, std.math.maxInt(i32))), flags);
        if (rc > 0) return .{ .bytes = @intCast(rc) };
        if (rc == 0) return .closed;
        return switch (api.WSAGetLastError()) {
            wsa.EWOULDBLOCK, wsa.EINTR => .again,
            wsa.ECONNRESET, wsa.ECONNABORTED, wsa.ESHUTDOWN => .closed,
            else => |code| .{ .failed = wsa.name(code) },
        };
    }
    const rc = std.c.recv(socket, buffer.ptr, buffer.len, @intCast(flags));
    if (rc > 0) return .{ .bytes = @intCast(rc) };
    if (rc == 0) return .closed;
    return switch (posix.errno(rc)) {
        .AGAIN, .INTR => .again,
        else => |err| .{ .failed = @tagName(err) },
    };
}

/// What a send gave.
pub const Sent = union(enum) {
    bytes: usize,
    /// The socket takes nothing now, or a signal came first.
    again,
    failed: []const u8,
};

/// Sends what the socket takes now, without waiting and without SIGPIPE.
/// The socket is non-blocking (`setNonBlocking`).
pub fn sendNow(socket: Socket, bytes: []const u8) Sent {
    if (comptime is_windows) {
        const api = winsock() catch return .{ .failed = "WinsockUnavailable" };
        const rc = api.send(socket, bytes.ptr, @intCast(@min(bytes.len, std.math.maxInt(i32))), 0);
        if (rc >= 0) return if (rc == 0) .again else .{ .bytes = @intCast(rc) };
        return switch (api.WSAGetLastError()) {
            wsa.EWOULDBLOCK, wsa.EINTR => .again,
            else => |code| .{ .failed = wsa.name(code) },
        };
    }
    const rc = std.c.send(socket, bytes.ptr, bytes.len, posix.MSG.NOSIGNAL | posix.MSG.DONTWAIT);
    if (rc > 0) return .{ .bytes = @intCast(rc) };
    if (rc == 0) return .again;
    return switch (posix.errno(rc)) {
        .AGAIN, .INTR => .again,
        else => |err| .{ .failed = @tagName(err) },
    };
}

pub fn setNonBlocking(socket: Socket) error{FileControlFailed}!void {
    if (comptime is_windows) {
        const api = winsock() catch return error.FileControlFailed;
        var on: u32 = 1;
        if (api.ioctlsocket(socket, wsa.FIONBIO, &on) != 0) return error.FileControlFailed;
        return;
    }
    const flags = while (true) {
        const rc = posix.system.fcntl(socket, posix.F.GETFL, @as(usize, 0));
        switch (posix.errno(rc)) {
            .SUCCESS => break @as(usize, @intCast(rc)),
            .INTR => continue,
            else => return error.FileControlFailed,
        }
    };
    const nonblock = @as(usize, 1) << @bitOffsetOf(posix.O, "NONBLOCK");
    while (true) switch (posix.errno(posix.system.fcntl(socket, posix.F.SETFL, flags | nonblock))) {
        .SUCCESS => return,
        .INTR => continue,
        else => return error.FileControlFailed,
    };
}

fn closeSocket(socket: Socket) void {
    if (comptime is_windows) {
        const api = winsock() catch return;
        _ = api.closesocket(socket);
    } else {
        _ = std.c.close(socket);
    }
}

/// A pair that ends a wait at once: a write to `write_end` makes `read_end`
/// readable, for good, since nothing reads it. A pipe on Linux and macOS; a
/// connected loopback socket pair on Windows. Neither end passes to the
/// commands fx starts.
pub const Wake = struct {
    read_end: Socket,
    write_end: Socket,

    pub fn open() !Wake {
        if (comptime is_windows) return openWindowsPair();
        const ends = try std.Io.Threaded.pipe2(.{ .CLOEXEC = true });
        return .{ .read_end = ends[0], .write_end = ends[1] };
    }

    /// Writes the wake byte. A failed write leaves the wait to its safety
    /// poll, so it returns the reason for its caller to log, or null.
    pub fn signal(self: Wake) ?[]const u8 {
        const byte = [1]u8{0};
        if (comptime is_windows) {
            const api = winsock() catch return "WinsockUnavailable";
            if (api.send(self.write_end, &byte, 1, 0) == 1) return null;
            return wsa.name(api.WSAGetLastError());
        }
        const rc = std.c.write(self.write_end, &byte, 1);
        if (rc == 1) return null;
        return if (rc < 0) @tagName(posix.errno(rc)) else "short write";
    }

    pub fn close(self: Wake) void {
        closeSocket(self.read_end);
        closeSocket(self.write_end);
    }
};

/// A connection the listener accepted.
pub const Conn = if (is_windows) struct {
    socket: Socket,

    pub fn handle(self: Conn) Socket {
        return self.socket;
    }

    pub fn close(self: Conn, io: std.Io) void {
        _ = io;
        closeSocket(self.socket);
    }
} else struct {
    stream: std.Io.net.Stream,

    pub fn handle(self: Conn) Socket {
        return self.stream.socket.handle;
    }

    pub fn close(self: Conn, io: std.Io) void {
        self.stream.close(io);
    }
};

/// The bridge's listening socket.
pub const Listener = if (is_windows) struct {
    socket: Socket,

    /// Listens on a loopback port and writes `127.0.0.1:PORT` as a new file
    /// at `socket_path`. Its caller removes that file, as it removes a socket.
    pub fn listen(io: std.Io, socket_path: []const u8) !Listener {
        const bound = try listenLoopback(wsa.SOMAXCONN);
        errdefer closeSocket(bound.socket);
        try setNonBlocking(bound.socket);
        var text: [32]u8 = undefined;
        const endpoint = std.mem.print(&text, endpoint_host ++ ":{d}\n", .{bound.port}) catch unreachable;
        const file = try std.Io.Dir.cwd().createFile(io, socket_path, .{ .exclusive = true });
        defer file.close(io);
        try file.writeStreamingAll(io, endpoint);
        return .{ .socket = bound.socket };
    }

    pub fn handle(self: *const Listener) Socket {
        return self.socket;
    }

    /// Accepts one waiting connection: `error.WouldBlock` when none waits.
    /// The connection is non-blocking, as the listener is.
    pub fn accept(self: *Listener, io: std.Io) !Conn {
        _ = io;
        const api = try winsock();
        const socket = api.accept(self.socket, null, null);
        if (socket == wsa.INVALID_SOCKET) return switch (api.WSAGetLastError()) {
            wsa.EWOULDBLOCK, wsa.EINTR, wsa.ECONNRESET => error.WouldBlock,
            wsa.EMFILE, wsa.ENOBUFS => error.SystemResources,
            else => error.Unexpected,
        };
        // An accepted socket does not take the listener's no-inherit flag.
        // Until this call a child that another thread starts can inherit it;
        // replies are framed by length, so such a copy only delays the end
        // of a connection that the bridge closes without a reply.
        _ = SetHandleInformation(socket, handle_flag_inherit, 0);
        setNonBlocking(socket) catch {
            closeSocket(socket);
            return error.SystemResources;
        };
        return .{ .socket = socket };
    }

    pub fn deinit(self: *Listener, io: std.Io) void {
        _ = io;
        closeSocket(self.socket);
    }
} else struct {
    server: std.Io.net.Server,

    pub fn listen(io: std.Io, socket_path: []const u8) !Listener {
        const address = try std.Io.net.UnixAddress.init(socket_path);
        return .{ .server = try address.listen(io, .{}) };
    }

    pub fn handle(self: *const Listener) Socket {
        return self.server.socket.handle;
    }

    pub fn accept(self: *Listener, io: std.Io) !Conn {
        return .{ .stream = try self.server.accept(io) };
    }

    pub fn deinit(self: *Listener, io: std.Io) void {
        self.server.deinit(io);
    }
};

/// Makes `path` a new folder that only this user can use: mode 0700, or on
/// Windows a protected access list that grants its owner alone, which every
/// file made inside inherits. A shared `TEMP` cannot then let another user
/// swap the endpoint file or `fxtool.exe`.
pub fn createPrivateDir(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !void {
    if (comptime !is_windows) return std.Io.Dir.cwd().createDir(io, path, .fromMode(0o700));
    const module = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("advapi32.dll")) orelse return error.Unexpected;
    const convert: *const ConvertSddl = @ptrCast(@alignCast(GetProcAddress(module, "ConvertStringSecurityDescriptorToSecurityDescriptorW") orelse return error.Unexpected));
    var descriptor: ?*anyopaque = null;
    // Protected (P), so nothing from the parent is inherited; full access
    // (FA) for the object's owner (OW), passed to files and folders inside.
    if (convert(std.unicode.utf8ToUtf16LeStringLiteral("D:P(A;OICI;FA;;;OW)"), 1, &descriptor, null) == 0) return error.Unexpected;
    defer _ = LocalFree(descriptor);
    const wide = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, path);
    defer gpa.free(wide);
    var attributes: SecurityAttributes = .{ .descriptor = descriptor };
    if (CreateDirectoryW(wide.ptr, &attributes) != 0) return;
    return switch (GetLastError()) {
        183 => error.PathAlreadyExists,
        2, 3 => error.FileNotFound,
        5 => error.AccessDenied,
        else => error.Unexpected,
    };
}

const ConvertSddl = fn ([*:0]const u16, u32, *?*anyopaque, ?*u32) callconv(.winapi) i32;
const SecurityAttributes = extern struct {
    length: u32 = @sizeOf(SecurityAttributes),
    descriptor: ?*anyopaque,
    inherit_handle: i32 = 0,
};
extern "kernel32" fn CreateDirectoryW(path: [*:0]const u16, attributes: ?*SecurityAttributes) callconv(.winapi) i32;
extern "kernel32" fn LocalFree(memory: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;

/// The host a Windows bridge listens on, and the only one a client connects to.
const endpoint_host = "127.0.0.1";

pub const ConnectError = std.Io.net.UnixAddress.ConnectError || std.Io.net.UnixAddress.InitError || std.Io.net.IpAddress.ConnectError || std.Io.File.OpenError || std.Io.File.Reader.Error || error{ BadEndpoint, StreamTooLong, EndOfStream, BridgeNotPrivate };

/// Connects to the bridge whose socket, or on Windows whose endpoint file,
/// is at `socket_path`. fork(byok): on POSIX the socket's folder must be this
/// user's alone, opened through no link (`ownPrivate`), so a folder another
/// user made at the same name after the bridge stopped gets no token and no
/// arguments.
pub fn connect(io: std.Io, socket_path: []const u8) ConnectError!std.Io.net.Stream {
    if (comptime !is_windows) {
        try checkSocketFolder(io, socket_path);
        const address = try std.Io.net.UnixAddress.init(socket_path);
        return address.connect(io);
    }
    const address = try readEndpoint(io, socket_path);
    return address.connect(io, .{ .mode = .stream });
}

/// The socket's folder is this user's alone; a folder that is gone, as after
/// its fx stopped, says so.
fn checkSocketFolder(io: std.Io, socket_path: []const u8) error{ FileNotFound, BridgeNotPrivate }!void {
    const folder_path = std.Io.Dir.path.dirname(socket_path) orelse return error.BridgeNotPrivate;
    var folder = std.Io.Dir.cwd().openDir(io, folder_path, .{ .follow_symlinks = false }) catch |err| return switch (err) {
        error.FileNotFound => error.FileNotFound,
        else => error.BridgeNotPrivate,
    };
    defer folder.close(io);
    if (!ownPrivate(folder.handle)) return error.BridgeNotPrivate;
}

/// fork(byok): whether the open file or folder on a POSIX system belongs to
/// this user and grants nothing to anyone else.
pub fn ownPrivate(handle: std.posix.fd_t) bool {
    if (comptime builtin.target.os.tag == .linux) {
        const linux = std.os.linux;
        var buf = std.mem.zeroes(linux.Statx);
        if (linux.errno(linux.statx(handle, "", linux.AT.EMPTY_PATH, linux.STATX.BASIC_STATS, &buf)) != .SUCCESS) return false;
        return buf.uid == linux.geteuid() and buf.mode & 0o077 == 0;
    } else {
        var buf = std.mem.zeroes(std.c.Stat);
        if (std.c.fstat(handle, &buf) != 0) return false;
        return buf.uid == std.c.geteuid() and buf.mode & 0o077 == 0;
    }
}

fn readEndpoint(io: std.Io, path: []const u8) !std.Io.net.IpAddress {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [64]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const text = reader.interface.takeDelimiterExclusive('\n') catch |err| switch (err) {
        error.ReadFailed => return reader.err orelse error.Unexpected,
        error.StreamTooLong => return error.BadEndpoint,
        error.EndOfStream => return error.BadEndpoint,
    };
    return parseEndpoint(text) orelse error.BadEndpoint;
}

/// `127.0.0.1:PORT` as an address. Any other host is refused, so a file
/// that names one cannot send a command's token off this machine.
fn parseEndpoint(text: []const u8) ?std.Io.net.IpAddress {
    const prefix = endpoint_host ++ ":";
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    const port = std.fmt.parseUnsigned(u16, text[prefix.len..], 10) catch return null;
    if (port == 0) return null;
    return .{ .ip4 = .loopback(port) };
}

// Windows: Winsock, loaded at run time.

const HANDLE = std.os.windows.HANDLE;
const handle_flag_inherit: u32 = 0x1;
extern "kernel32" fn SetHandleInformation(handle: Socket, mask: u32, flags: u32) callconv(.winapi) i32;
extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetProcAddress(module: HANDLE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;

const wsa = struct {
    const INVALID_SOCKET: Socket = std.math.maxInt(usize);
    const SOCKET_ERROR: i32 = -1;
    const AF_INET: i32 = 2;
    const SOCK_STREAM: i32 = 1;
    const IPPROTO_TCP: i32 = 6;
    const FLAG_OVERLAPPED: u32 = 0x01;
    const FLAG_NO_HANDLE_INHERIT: u32 = 0x80;
    const SOL_SOCKET: i32 = 0xffff;
    /// `~SO_REUSEADDR`: no other socket may bind the port while this one has it.
    const SO_EXCLUSIVEADDRUSE: i32 = ~@as(i32, 4);
    const SOMAXCONN: i32 = 0x7fffffff;
    const MSG_PEEK: i32 = 2;
    const FIONBIO: i32 = @bitCast(@as(u32, 0x8004667e));
    const EINTR: i32 = 10004;
    const EWOULDBLOCK: i32 = 10035;
    const EMFILE: i32 = 10024;
    const ENOBUFS: i32 = 10055;
    const ECONNABORTED: i32 = 10053;
    const ECONNRESET: i32 = 10054;
    const ESHUTDOWN: i32 = 10058;

    fn name(code: i32) []const u8 {
        return switch (code) {
            EINTR => "WSAEINTR",
            EWOULDBLOCK => "WSAEWOULDBLOCK",
            EMFILE => "WSAEMFILE",
            ENOBUFS => "WSAENOBUFS",
            ECONNABORTED => "WSAECONNABORTED",
            ECONNRESET => "WSAECONNRESET",
            ESHUTDOWN => "WSAESHUTDOWN",
            10038 => "WSAENOTSOCK",
            10057 => "WSAENOTCONN",
            10093 => "WSANOTINITIALISED",
            else => "WSAError",
        };
    }

    const SockaddrIn = extern struct {
        family: u16 = AF_INET,
        /// Network byte order.
        port: u16,
        /// Network byte order.
        addr: [4]u8,
        zero: [8]u8 = @splat(0),
    };
};

const Winsock = struct {
    WSAStartup: *const fn (u16, *[512]u8) callconv(.winapi) i32,
    WSASocketW: *const fn (i32, i32, i32, ?*anyopaque, u32, u32) callconv(.winapi) Socket,
    bind: *const fn (Socket, *const wsa.SockaddrIn, i32) callconv(.winapi) i32,
    listen: *const fn (Socket, i32) callconv(.winapi) i32,
    connect: *const fn (Socket, *const wsa.SockaddrIn, i32) callconv(.winapi) i32,
    accept: *const fn (Socket, ?*wsa.SockaddrIn, ?*i32) callconv(.winapi) Socket,
    getsockname: *const fn (Socket, *wsa.SockaddrIn, *i32) callconv(.winapi) i32,
    getpeername: *const fn (Socket, *wsa.SockaddrIn, *i32) callconv(.winapi) i32,
    setsockopt: *const fn (Socket, i32, i32, [*]const u8, i32) callconv(.winapi) i32,
    ioctlsocket: *const fn (Socket, i32, *u32) callconv(.winapi) i32,
    WSAPoll: *const fn ([*]PollFd, u32, i32) callconv(.winapi) i32,
    recv: *const fn (Socket, [*]u8, i32, i32) callconv(.winapi) i32,
    send: *const fn (Socket, [*]const u8, i32, i32) callconv(.winapi) i32,
    closesocket: *const fn (Socket) callconv(.winapi) i32,
    WSAGetLastError: *const fn () callconv(.winapi) i32,

    fn load() ?Winsock {
        const module = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("ws2_32.dll")) orelse return null;
        var api: Winsock = undefined;
        inline for (@typeInfo(Winsock).@"struct".field_names) |field| {
            const proc = GetProcAddress(module, field) orelse return null;
            @field(api, field) = @ptrCast(@alignCast(proc));
        }
        var data: [512]u8 align(8) = undefined;
        // Winsock 2.2; each start is counted, and fx never calls WSACleanup.
        if (api.WSAStartup(0x0202, &data) != 0) return null;
        return api;
    }
};

/// 0 not loaded, 1 loading, 2 loaded, 3 failed.
var winsock_state: std.atomic.Value(u8) = .init(0);
var winsock_api: Winsock = undefined;

fn winsock() error{WinsockUnavailable}!*const Winsock {
    while (true) switch (winsock_state.load(.acquire)) {
        2 => return &winsock_api,
        3 => return error.WinsockUnavailable,
        0 => if (winsock_state.cmpxchgStrong(0, 1, .acquire, .acquire) == null) {
            if (Winsock.load()) |api| {
                winsock_api = api;
                winsock_state.store(2, .release);
            } else winsock_state.store(3, .release);
        },
        else => std.atomic.spinLoopHint(),
    };
}

const Bound = struct { socket: Socket, port: u16 };

/// What `socket()` itself asks for (overlapped, so a poll on one thread does
/// not hold a send on another), and no inheritance by a child.
const socket_flags = wsa.FLAG_OVERLAPPED | wsa.FLAG_NO_HANDLE_INHERIT;

/// A listening TCP socket on 127.0.0.1 and a port the system picked, held
/// for this socket alone and passed to no child.
fn listenLoopback(backlog: i32) !Bound {
    const api = try winsock();
    const socket = api.WSASocketW(wsa.AF_INET, wsa.SOCK_STREAM, wsa.IPPROTO_TCP, null, 0, socket_flags);
    if (socket == wsa.INVALID_SOCKET) return error.SystemResources;
    errdefer closeSocket(socket);
    const exclusive: i32 = 1;
    if (api.setsockopt(socket, wsa.SOL_SOCKET, wsa.SO_EXCLUSIVEADDRUSE, std.mem.asBytes(&exclusive), @sizeOf(i32)) != 0) return error.Unexpected;
    const any_port: wsa.SockaddrIn = .{ .port = 0, .addr = .{ 127, 0, 0, 1 } };
    if (api.bind(socket, &any_port, @sizeOf(wsa.SockaddrIn)) != 0) return error.AddressUnavailable;
    if (api.listen(socket, backlog) != 0) return error.Unexpected;
    var bound: wsa.SockaddrIn = undefined;
    var len: i32 = @sizeOf(wsa.SockaddrIn);
    if (api.getsockname(socket, &bound, &len) != 0) return error.Unexpected;
    return .{ .socket = socket, .port = std.mem.bigToNative(u16, bound.port) };
}

/// A connected loopback pair: the accepted end reads, the connecting end
/// writes. Another local program could connect to the short-lived listener
/// first, so only the connection from this pair's own writing end is kept.
fn openWindowsPair() !Wake {
    const api = try winsock();
    const listener = try listenLoopback(4);
    defer closeSocket(listener.socket);
    const writer = api.WSASocketW(wsa.AF_INET, wsa.SOCK_STREAM, wsa.IPPROTO_TCP, null, 0, socket_flags);
    if (writer == wsa.INVALID_SOCKET) return error.SystemResources;
    errdefer closeSocket(writer);
    const target: wsa.SockaddrIn = .{ .port = std.mem.nativeToBig(u16, listener.port), .addr = .{ 127, 0, 0, 1 } };
    if (api.connect(writer, &target, @sizeOf(wsa.SockaddrIn)) != 0) return error.ConnectionRefused;
    var own: wsa.SockaddrIn = undefined;
    var own_len: i32 = @sizeOf(wsa.SockaddrIn);
    if (api.getsockname(writer, &own, &own_len) != 0) return error.Unexpected;
    for (0..8) |_| {
        var peer: wsa.SockaddrIn = undefined;
        var peer_len: i32 = @sizeOf(wsa.SockaddrIn);
        const reader = api.accept(listener.socket, &peer, &peer_len);
        if (reader == wsa.INVALID_SOCKET) return error.Unexpected;
        if (peer.port == own.port and std.mem.eql(u8, &peer.addr, &own.addr)) {
            _ = SetHandleInformation(reader, handle_flag_inherit, 0);
            return .{ .read_end = reader, .write_end = writer };
        }
        closeSocket(reader);
    }
    return error.Unexpected;
}

test "a Windows endpoint file names a loopback port, and nothing else" {
    try std.testing.expectEqual(@as(u16, 50123), parseEndpoint("127.0.0.1:50123").?.ip4.port);
    try std.testing.expect(parseEndpoint("127.0.0.1:0") == null);
    try std.testing.expect(parseEndpoint("10.0.0.1:50123") == null);
    try std.testing.expect(parseEndpoint("127.0.0.1:") == null);
    try std.testing.expect(parseEndpoint("127.0.0.1:70000") == null);
    try std.testing.expect(parseEndpoint("127.0.0.1:1x") == null);
}

test "a wake makes its read end readable, and a poll sees it" {
    const wake = try Wake.open();
    defer wake.close();
    var fds = [_]PollFd{pollFd(wake.read_end, poll_in)};
    try std.testing.expectEqual(Outcome.timed_out, try pollOnce(&fds, 0));
    try std.testing.expect(wake.signal() == null);
    try std.testing.expectEqual(@as(usize, 1), try poll(&fds, 5_000));
    try std.testing.expect(fds[0].revents & poll_in != 0);
}

test "a listener accepts a client's connection, and a closed client reads as gone" {
    const io = io_mod.getIo();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var dir_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buffer);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const socket_path = try std.mem.print(&path_buffer, "{s}{c}s", .{ dir_buffer[0..dir_len], std.Io.Dir.path.sep });
    var listener = try Listener.listen(io, socket_path);
    defer listener.deinit(io);
    defer std.Io.Dir.cwd().deleteFile(io, socket_path) catch {};
    if (comptime !is_windows) {
        // A folder others may enter is refused before anything is sent.
        try tmp.dir.setPermissions(io, .fromMode(0o755));
        try std.testing.expectError(error.BridgeNotPrivate, connect(io, socket_path));
        try tmp.dir.setPermissions(io, .fromMode(0o700));
    }

    const client = try connect(io, socket_path);
    var fds = [_]PollFd{pollFd(listener.handle(), poll_in)};
    try std.testing.expectEqual(@as(usize, 1), try poll(&fds, 5_000));
    const conn = try listener.accept(io);
    defer conn.close(io);

    var writer = client.writer(io, &.{});
    try writer.interface.writeAll("hi\n");
    var line: [8]u8 = undefined;
    var got: usize = 0;
    while (got < 3) {
        var ready = [_]PollFd{pollFd(conn.handle(), poll_in)};
        _ = try poll(&ready, 5_000);
        switch (recv(conn.handle(), line[got..])) {
            .bytes => |n| got += n,
            .again => {},
            else => return error.TestUnexpectedResult,
        }
    }
    try std.testing.expectEqualStrings("hi\n", line[0..3]);
    try std.testing.expect(peekByte(conn.handle()) == .again);
    try setNonBlocking(conn.handle());
    try std.testing.expect(sendNow(conn.handle(), "ok") == .bytes);

    client.close(io);
    var gone = [_]PollFd{pollFd(conn.handle(), poll_in)};
    _ = try poll(&gone, 5_000);
    const seen = gone[0].revents & poll_gone != 0 or peekByte(conn.handle()) == .closed;
    try std.testing.expect(seen);
}

test "a private folder is made once, and a second make finds it there" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buffer);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}{c}private", .{ dir_buffer[0..dir_len], std.Io.Dir.path.sep });
    try createPrivateDir(std.testing.allocator, io, path);
    try std.testing.expectError(error.PathAlreadyExists, createPrivateDir(std.testing.allocator, io, path));
    // A file made inside can be written and read back by its owner.
    var folder = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer folder.close(io);
    const file = try folder.createFile(io, "f", .{});
    file.close(io);
    try folder.deleteFile(io, "f");
}
