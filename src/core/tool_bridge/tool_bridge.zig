//! fork(byok): front door for the session's tool bridge, ported from
//! upstream vercel-labs/fx with MCP taken out. A command that fx's shell
//! tool runs calls back into the running session with `fxtool` over a
//! per-session Unix socket, under the calling agent's permissions, to run any
//! tool the session has: a built-in one or a library host's own
//! (`docs/fork-port/code-mode.md`).
//!
//! - `core.zig`: the bridge's state machine, which upstream's
//!   `tests/tla/mcp_call/` models. It is upstream's, unchanged.
//! - `wire.zig`: the line format of a request and its reply.
//! - `bridge.zig`: the socket server and each command's registration.
//! - `capability.zig`: the handler interface a session hands in.
//! - `sweep.zig`: removes the folders a killed fx left.
//! - `client.zig`: the client side, which the `fxtool` helper runs.
//! - `helper.zig`: the `fxtool` program the build embeds.
//!
//! Outside code imports only this file; `scripts/check_boundaries.py`
//! enforces that.

pub const core = @import("core.zig");
pub const wire = @import("wire.zig");
pub const bridge = @import("bridge.zig");
pub const capability = @import("capability.zig");
pub const client = @import("client.zig");
pub const helper = @import("helper.zig");

test {
    _ = core;
    _ = wire;
    _ = bridge;
    _ = capability;
    _ = client;
    _ = helper;
    _ = @import("sweep.zig");
}
