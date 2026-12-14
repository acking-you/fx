//! POSIX-style file permission helpers that also build for Windows. Kept free
//! of imports beyond std so any module can use it; the session manager, the
//! flight recorder lab, and the mod store (src/core/mods/pins.zig) build
//! standalone and carry their own copy.
const std = @import("std");
const builtin = @import("builtin");

/// File permission bits in the repository's POSIX vocabulary. Windows has no
/// mode bits: a file is either read-only or writable by its owner, and access
/// isolation comes from the user profile's ACL, so a writable Windows file
/// reads as 0o600 and a read-only one as 0o400.
pub const PermissionMode = if (builtin.target.os.tag == .windows) u32 else std.posix.mode_t;

pub fn permissionsFromMode(mode: u32) std.Io.File.Permissions {
    if (comptime builtin.target.os.tag == .windows) {
        const attributes: std.os.windows.FILE.ATTRIBUTE = .{ .READONLY = mode & 0o222 == 0 };
        return @fromBackingInt(@intCast(@as(std.os.windows.DWORD, @bitCast(attributes))));
    }
    return std.Io.File.Permissions.fromMode(@intCast(mode));
}

pub fn permissionsMode(permissions: std.Io.File.Permissions) PermissionMode {
    if (comptime builtin.target.os.tag == .windows) return if (permissions.toAttributes().READONLY) 0o400 else 0o600;
    return permissions.toMode();
}

/// True when the permission bits equal `mode`. On Windows only writability is
/// comparable, so a check for a private 0o600 file or 0o700 directory holds
/// for any writable entry.
pub fn permissionsModeIs(permissions: std.Io.File.Permissions, mode: u32) bool {
    if (comptime builtin.target.os.tag == .windows) return !permissions.toAttributes().READONLY == (mode & 0o222 != 0);
    return permissions.toMode() & 0o777 == mode;
}
