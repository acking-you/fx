//! fork(byok): shell selection and argv for Unified Exec (`exec_command`).
//! Upstream's `terminal/shell_resolver.zig` knows only Bash and Zsh login
//! invocations for its hosted terminal; Unified Exec keeps byok's contract
//! (absolute bash, zsh, cmd or PowerShell; `-c`/`-lc cmd fx-exec`) here so the
//! upstream resolver stays untouched.
const std = @import("std");
const builtin = @import("builtin");
const shell_resolver = @import("../terminal/shell_resolver.zig");

pub const ResolveError = shell_resolver.ResolveError;

pub const CommandSyntax = enum {
    bash,
    zsh,
    cmd,
    powershell,

    /// Whether commands in this syntax take single quotes, `$x`, and
    /// `for ... do ... done`, as Bash and Zsh do.
    pub fn posix(self: CommandSyntax) bool {
        return switch (self) {
            .bash, .zsh => true,
            .cmd, .powershell => false,
        };
    }
};

pub fn commandSyntax(path: []const u8) ?CommandSyntax {
    const basename = std.Io.Dir.path.basename(path);
    if (std.ascii.eqlIgnoreCase(basename, "bash") or std.ascii.eqlIgnoreCase(basename, "bash.exe")) return .bash;
    if (std.ascii.eqlIgnoreCase(basename, "zsh") or std.ascii.eqlIgnoreCase(basename, "zsh.exe")) return .zsh;
    if (std.ascii.eqlIgnoreCase(basename, "cmd") or std.ascii.eqlIgnoreCase(basename, "cmd.exe")) return .cmd;
    if (std.ascii.eqlIgnoreCase(basename, "powershell") or
        std.ascii.eqlIgnoreCase(basename, "powershell.exe") or
        std.ascii.eqlIgnoreCase(basename, "pwsh") or
        std.ascii.eqlIgnoreCase(basename, "pwsh.exe")) return .powershell;
    return null;
}

pub fn fallbackLoginShell() []const u8 {
    if (builtin.target.os.tag == .windows) return "C:\\Windows\\System32\\cmd.exe";
    return if (builtin.target.os.tag == .macos) "/bin/zsh" else "/bin/bash";
}

pub fn isSupportedShell(path: []const u8) bool {
    return std.Io.Dir.path.isAbsolute(path) and commandSyntax(path) != null;
}

/// The user's configured login shell when it is a supported absolute path,
/// else the host's fallback shell.
pub fn configuredOrDefaultLoginShellInto(buffer: []u8) []const u8 {
    if (shell_resolver.configuredLoginShellInto(buffer)) |configured| {
        if (isSupportedShell(configured)) return configured;
    }
    return fallbackLoginShell();
}

pub const Invocation = struct {
    path: []const u8,
    values: [8][]const u8 = @splat(""),
    len: usize = 0,

    pub fn argv(self: *const Invocation) []const []const u8 {
        return self.values[0..self.len];
    }

    fn append(self: *Invocation, value: []const u8) void {
        self.values[self.len] = value;
        self.len += 1;
    }
};

/// Builds the captured command invocation used by Unified Exec. This keeps
/// shell selection, validation, and platform argument semantics in one owner.
pub fn commandInvocation(
    path: []const u8,
    login: bool,
    command: []const u8,
) ResolveError!Invocation {
    if (!std.Io.Dir.path.isAbsolute(path)) return error.RelativeShellPath;
    var invocation = Invocation{ .path = path };
    invocation.append(path);
    const kind = commandSyntax(path) orelse {
        // Unified Exec historically accepted any absolute Unix shell and
        // invoked it with the conventional sh-compatible flags. Preserve
        // that contract while requiring an explicitly supported invocation
        // shape on Windows, where cmd and PowerShell use different syntax.
        if (comptime builtin.target.os.tag == .windows) return error.UnsupportedShell;
        invocation.append(if (login) "-lc" else "-c");
        invocation.append(command);
        invocation.append("fx-exec");
        return invocation;
    };
    switch (kind) {
        .bash, .zsh => invocation.append(if (login) "-lc" else "-c"),
        .cmd => {
            invocation.append("/D");
            invocation.append("/S");
            invocation.append("/C");
        },
        .powershell => {
            invocation.append("-NoLogo");
            if (!login) invocation.append("-NoProfile");
            invocation.append("-NonInteractive");
            invocation.append("-Command");
        },
    }
    invocation.append(command);
    if (kind == .bash or kind == .zsh) invocation.append("fx-exec");
    return invocation;
}

test "unified exec invocation uses sh-compatible flags and names the script" {
    const bash = try commandInvocation("/bin/bash", false, "echo hi");
    try std.testing.expectEqualSlices([]const u8, &.{ "/bin/bash", "-c", "echo hi", "fx-exec" }, bash.argv());
    const zsh = try commandInvocation("/bin/zsh", true, "echo hi");
    try std.testing.expectEqualSlices([]const u8, &.{ "/bin/zsh", "-lc", "echo hi", "fx-exec" }, zsh.argv());
    const pwsh = try commandInvocation("/usr/bin/pwsh", false, "Get-Date");
    try std.testing.expectEqualSlices([]const u8, &.{ "/usr/bin/pwsh", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "Get-Date" }, pwsh.argv());
    try std.testing.expectError(error.RelativeShellPath, commandInvocation("bash", false, "true"));
    try std.testing.expect(isSupportedShell("/bin/bash"));
    try std.testing.expect(!isSupportedShell("bash"));
    try std.testing.expect(!isSupportedShell("/bin/fish"));
}

test "only the Bash and Zsh command syntaxes are posix" {
    try std.testing.expect(CommandSyntax.bash.posix());
    try std.testing.expect(CommandSyntax.zsh.posix());
    try std.testing.expect(!CommandSyntax.cmd.posix());
    try std.testing.expect(!CommandSyntax.powershell.posix());
}

test "resolver preserves generic Unix command invocations" {
    if (builtin.target.os.tag == .windows) return error.SkipZigTest;

    const command = try commandInvocation("/bin/sh", false, "printf ready");
    try std.testing.expectEqualSlices(
        []const u8,
        &.{ "/bin/sh", "-c", "printf ready", "fx-exec" },
        command.argv(),
    );

    const login = try commandInvocation("/usr/bin/fish", true, "printf ready");
    try std.testing.expectEqualSlices(
        []const u8,
        &.{ "/usr/bin/fish", "-lc", "printf ready", "fx-exec" },
        login.argv(),
    );
}
