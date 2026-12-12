//! fork(byok): the BYOK Responses binding, `~/.fx/gateway-auth.json`.
//!
//! The binding is a pair, a Responses base URL and its API key, saved
//! together by `fx/provider/configure` or `/provider gateway <url> <key>`.
//! fx serves it as one built-in configured connection named `byok`
//! (`definition`): the binding's URL and key win; without a binding the
//! connection reads `FX_RESPONSES_BASE_URL`/`OPENAI_BASE_URL` and
//! `OPENAI_API_KEY`. Every read goes to the profile under `io.homeDir()`, so
//! two embedded runtimes with different homes never share a binding.
const std = @import("std");
const debug_trace = @import("../shared/debug_trace.zig");
const host_target = @import("../hosts/target.zig");
const io_mod = @import("../shared/io.zig");
const leased_lock = @import("../shared/leased_lock.zig");
const profile_paths = @import("../shared/profile_paths.zig");
const text_utils = @import("../shared/text_utils.zig");
const configured_provider = @import("../config/configured_provider.zig");
const model_provider = @import("../config/model_provider.zig");
const secret = @import("secret.zig");
const session_presence = @import("session_presence.zig");
const subscription_session = @import("subscription_session.zig");
const environment_scope = @import("../shared/environment_scope.zig");

const Allocator = std.mem.Allocator;
const ProviderId = model_provider.ProviderId;
const schema_version: i64 = 1;
const max_auth_file_bytes: usize = 64 * 1024;
pub const max_base_url_bytes: usize = 2048;
pub const max_api_key_bytes: usize = 8192;
const mutation_lock_file_name = "gateway-auth.lock";
const mutation_lock_wait_ms: i64 = 2000;
const auth_file_name = profile_paths.gateway_auth_file_name;

/// The id of the synthesized connection. Settings may not define it.
pub const provider_id = "byok";
/// The environment variable the connection reads its key from when no
/// binding is saved.
pub const api_key_env = "OPENAI_API_KEY";
pub const default_base_url = "https://api.openai.com/v1";
/// The model a `byok` run takes when nothing names one and the server's
/// model list is not read (`provider_route.openai_default_model` in byok).
pub const default_model = "gpt-5.4";

pub const Binding = struct {
    base_url: []u8,
    api_key: []u8,

    pub fn deinit(self: *Binding, alloc: Allocator) void {
        alloc.free(self.base_url);
        secret.zeroAndFree(alloc, self.api_key);
        self.* = undefined;
    }
};

pub const DeleteOutcome = enum { deleted, missing, deleted_not_durable };

pub const ConfigureArgs = struct {
    base_url: []const u8,
    api_key: []const u8,
};

pub fn validate(base_url: []const u8, api_key: []const u8) error{InvalidGatewayAuthSession}!void {
    if (!validBaseUrl(base_url) or !validApiKey(api_key)) return error.InvalidGatewayAuthSession;
}

/// `/provider gateway <base-url> <api-key>`'s arguments after `gateway`: the
/// first word is the URL and the rest, trimmed, is the key.
pub fn parseConfigureArgs(text: []const u8) ?ConfigureArgs {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return null;
    const split = std.mem.findScalar(u8, trimmed, ' ') orelse return null;
    const base_url = std.mem.trim(u8, trimmed[0..split], " \t");
    const api_key = std.mem.trim(u8, trimmed[split + 1 ..], " \t\r\n");
    if (!validBaseUrl(base_url) or !validApiKey(api_key)) return null;
    return .{ .base_url = base_url, .api_key = api_key };
}

pub fn presence() @import("../hosts/host.zig").SecretStorePresence {
    return session_presence.profileFile(auth_file_name, max_auth_file_bytes);
}

/// The saved binding, or null when there is none or it cannot be read.
pub fn load(alloc: Allocator) !?Binding {
    if (comptime host_target.is_wasm) return null;
    const home = io_mod.homeDir() orelse return null;
    var home_dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{}) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer home_dir.close(io_mod.getIo());
    var fx_dir = home_dir.openDir(io_mod.getIo(), profile_paths.rootName(), .{ .follow_symlinks = false }) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer fx_dir.close(io_mod.getIo());
    var current = (try session_presence.openCurrent(fx_dir, auth_file_name)) orelse return null;
    defer current.file.close(io_mod.getIo());
    const stat = current.stat;
    if (stat.kind != .file or stat.nlink != 1 or io_mod.permissionsMode(stat.permissions) & 0o077 != 0) {
        debug_trace.logf("auth", "BYOK binding load failed step=permissions err=InsecureAuthFile", .{});
        return error.InsecureAuthFile;
    }
    var file = current.file;
    var wiping: secret.Wiping = .init(alloc);
    const bytes = try io_mod.readFileToEnd(wiping.allocator(), &file, max_auth_file_bytes);
    defer secret.zeroAndFree(alloc, bytes);
    return parse(alloc, bytes) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            debug_trace.logf("auth", "BYOK binding load failed step=parse err={t}", .{err});
            return null;
        },
    };
}

/// Saves the pair, replacing any binding. The file is private to the user.
pub fn save(alloc: Allocator, base_url: []const u8, api_key: []const u8) !void {
    if (comptime host_target.is_wasm) return error.GatewayAuthUnavailable;
    try validate(base_url, api_key);
    const text = try stringify(alloc, .{ .base_url = @constCast(base_url), .api_key = @constCast(api_key) });
    defer secret.zeroAndFree(alloc, text);
    const home = io_mod.homeDir() orelse return error.HomeNotSet;
    var home_dir = io_mod.VerifiedDir{
        .dir = try std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{ .iterate = true }),
    };
    defer home_dir.close();
    var fx_dir = try io_mod.openOrCreateVerifiedPrivateDir(&home_dir, profile_paths.rootName());
    defer fx_dir.close();
    var taken = try leased_lock.acquire(&fx_dir, mutation_lock_file_name, io_mod.awakeMilliTimestamp(), mutation_lock_wait_ms, .{}, "auth", "BYOK binding");
    defer taken.lock.release();
    try io_mod.durableReplaceVerified(alloc, &fx_dir, auth_file_name, text);
}

/// Removes the saved binding, if any.
pub fn delete() !DeleteOutcome {
    if (comptime host_target.is_wasm) return .missing;
    const home = io_mod.homeDir() orelse return .missing;
    var home_dir = io_mod.VerifiedDir{
        .dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return .missing,
            else => return err,
        },
    };
    defer home_dir.close();
    var fx_dir = subscription_session.openExistingPrivateFxDir(&home_dir) catch |err| switch (err) {
        error.FileNotFound => return .missing,
        else => return err,
    };
    defer fx_dir.close();
    var taken = try leased_lock.acquire(&fx_dir, mutation_lock_file_name, io_mod.awakeMilliTimestamp(), mutation_lock_wait_ms, .{}, "auth", "BYOK binding");
    defer taken.lock.release();
    fx_dir.dir.deleteFile(io_mod.getIo(), auth_file_name) catch |err| switch (err) {
        error.FileNotFound => return .missing,
        else => return err,
    };
    const durable: io_mod.DurableOps = .{};
    durable.sync_dir(durable.ctx, fx_dir.dir) catch return .deleted_not_durable;
    return .deleted;
}

pub fn parse(alloc: Allocator, bytes: []const u8) !Binding {
    var wiping: secret.Wiping = .init(alloc);
    var parsed = try std.json.parseFromSlice(std.json.Value, wiping.allocator(), bytes, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidGatewayAuthSession;
    const object = parsed.value.object;
    const version = object.get("version") orelse return error.InvalidGatewayAuthSession;
    if (version != .integer or version.integer != schema_version) return error.InvalidGatewayAuthSession;
    const base_url = try dupeRequiredString(alloc, object, "base_url");
    errdefer alloc.free(base_url);
    if (!validBaseUrl(base_url)) return error.InvalidGatewayAuthSession;
    const api_key = try dupeRequiredString(alloc, object, "api_key");
    errdefer secret.zeroAndFree(alloc, api_key);
    if (!validApiKey(api_key)) return error.InvalidGatewayAuthSession;
    return .{ .base_url = base_url, .api_key = api_key };
}

pub fn stringify(alloc: Allocator, binding: Binding) ![]u8 {
    var wiping: secret.Wiping = .init(alloc);
    var out: std.Io.Writer.Allocating = .init(wiping.allocator());
    errdefer out.deinit();
    try out.writer.writeAll("{\"version\":1,\"base_url\":");
    try text_utils.writeJsonCompact(binding.base_url, &out.writer);
    try out.writer.writeAll(",\"api_key\":");
    try text_utils.writeJsonCompact(binding.api_key, &out.writer);
    try out.writer.writeAll("}\n");
    return out.toOwnedSlice();
}

/// The key the `byok` connection sends to `base_url`, the URL its
/// definition was built with: the binding's when one is saved, else
/// `OPENAI_API_KEY`, else null. Null too when the pair now names another URL,
/// as after a configure by another fx on the same home: the key never goes to
/// a host it was not saved for, and the connection reads both again on its
/// next switch. Caller owns and wipes it.
pub fn loadApiKeyFor(alloc: Allocator, base_url: []const u8) !?[]u8 {
    if (load(alloc) catch null) |found| {
        var binding = found;
        const bound_url = normalizeBaseUrl(alloc, binding.base_url) catch |err| {
            binding.deinit(alloc);
            return err;
        };
        defer alloc.free(bound_url);
        if (!std.mem.eql(u8, bound_url, base_url)) {
            debug_trace.logf("auth", "BYOK key withheld: the saved binding names another base URL", .{});
            binding.deinit(alloc);
            return null;
        }
        alloc.free(binding.base_url);
        return binding.api_key;
    }
    const value = io_mod.envOverrideText(api_key_env) orelse return null;
    if (!validApiKey(value)) return null;
    const env_url = try resolveBaseUrl(alloc);
    defer alloc.free(env_url);
    if (!std.mem.eql(u8, env_url, base_url)) {
        debug_trace.logf("auth", "BYOK key withheld: the environment names another base URL", .{});
        return null;
    }
    return try alloc.dupe(u8, value);
}

/// Whether `token` is still the key the pair for `base_url` holds, checked
/// before each request: a connection built before another fx saved a new pair
/// on the same home sends neither key to the old URL.
pub fn sendsTo(base_url: []const u8, token: []const u8) bool {
    var wiping: secret.Wiping = .init(std.heap.page_allocator);
    const alloc = wiping.allocator();
    const key = (loadApiKeyFor(alloc, base_url) catch return false) orelse return false;
    defer secret.zeroAndFree(alloc, key);
    return std.mem.eql(u8, key, token);
}

/// Where the key came from, for `fx/provider/status`.
pub const KeySource = enum { binding, environment, none };

pub fn keySource(alloc: Allocator) KeySource {
    if (load(alloc) catch null) |found| {
        var binding = found;
        binding.deinit(alloc);
        return .binding;
    }
    if (io_mod.envOverrideText(api_key_env)) |value| if (validApiKey(value)) return .environment;
    return .none;
}

/// The connection's base URL, by the binding's precedence, normalized to
/// an API prefix: no trailing `/` and no trailing `/responses`. Caller owns it.
pub fn resolveBaseUrl(alloc: Allocator) ![]u8 {
    if (load(alloc) catch null) |found| {
        var binding = found;
        defer binding.deinit(alloc);
        return normalizeBaseUrl(alloc, binding.base_url);
    }
    for ([_][]const u8{ "FX_RESPONSES_BASE_URL", "OPENAI_BASE_URL" }) |name| {
        const raw = io_mod.envOverrideText(name) orelse continue;
        const normalized = try normalizeBaseUrl(alloc, raw);
        if (validBaseUrl(normalized)) return normalized;
        alloc.free(normalized);
    }
    return alloc.dupe(u8, default_base_url);
}

pub fn normalizeBaseUrl(alloc: Allocator, raw: []const u8) ![]u8 {
    var value = std.mem.trim(u8, raw, " \t\r\n");
    value = std.mem.trimEnd(u8, value, "/");
    if (std.mem.endsWith(u8, value, "/responses")) value = value[0 .. value.len - "/responses".len];
    value = std.mem.trimEnd(u8, value, "/");
    return alloc.dupe(u8, value);
}

/// The synthesized `byok` connection, its slices owned by `owned`.
pub fn definition(owned: Allocator, scratch: Allocator) !configured_provider.Definition {
    const base_url = try resolveBaseUrl(scratch);
    defer scratch.free(base_url);
    return .{
        .id = provider_id,
        .protocol = .@"openai-responses",
        .base_url = try owned.dupe(u8, base_url),
        .auth = .byok_profile,
        .fetch_models = true,
    };
}

/// `registry` with the `byok` connection appended. Consumes `registry`; the
/// result owns an arena. A settings or mod entry named `byok` is dropped,
/// so the built-in connection always answers to its name.
pub fn withDefinition(alloc: Allocator, registry: ?configured_provider.Registry) !configured_provider.Registry {
    var base = registry orelse configured_provider.Registry{};
    errdefer base.deinit(alloc);
    const arena = if (base.arena) |existing| existing else blk: {
        std.debug.assert(base.definitions.len == 0);
        const created = try alloc.create(std.heap.ArenaAllocator);
        created.* = .init(alloc);
        base.arena = created;
        break :blk created;
    };
    if (!hasRoom(base.definitions)) return base;
    const owned = arena.allocator();
    var definitions: std.ArrayList(configured_provider.Definition) = .empty;
    try definitions.ensureTotalCapacity(owned, base.definitions.len + 1);
    for (base.definitions) |def| {
        if (std.ascii.eqlIgnoreCase(def.id, provider_id)) continue;
        definitions.appendAssumeCapacity(def);
    }
    definitions.appendAssumeCapacity(try definition(owned, alloc));
    base.definitions = definitions.items;
    return base;
}

/// The connection takes a slot under `configured_provider.max_providers`,
/// which bounds fixed tables (`command_auth`, the picker); when settings and
/// mods fill every slot it is left out.
fn hasRoom(definitions: []const configured_provider.Definition) bool {
    if (definitions.len < configured_provider.max_providers) return true;
    for (definitions) |def| if (std.ascii.eqlIgnoreCase(def.id, provider_id)) return true;
    debug_trace.logf("auth", "BYOK connection skipped: {d} configured providers fill every slot", .{definitions.len});
    return false;
}

/// Points `registry`'s `byok` connection at the binding saved now, for a
/// registry the caller keeps using. Nothing is freed: earlier definitions
/// stay valid in the registry's arena for whoever still borrows them, and a
/// failure leaves `registry` as it was.
pub fn refreshDefinition(alloc: Allocator, registry: *configured_provider.Registry) !void {
    var created: ?*std.heap.ArenaAllocator = null;
    errdefer if (created) |arena| {
        arena.deinit();
        alloc.destroy(arena);
    };
    const arena = registry.arena orelse blk: {
        const fresh = try alloc.create(std.heap.ArenaAllocator);
        fresh.* = .init(alloc);
        created = fresh;
        break :blk fresh;
    };
    if (!hasRoom(registry.definitions)) {
        if (created) |fresh| {
            fresh.deinit();
            alloc.destroy(fresh);
        }
        return;
    }
    const owned = arena.allocator();
    var definitions: std.ArrayList(configured_provider.Definition) = .empty;
    try definitions.ensureTotalCapacity(owned, registry.definitions.len + 1);
    for (registry.definitions) |def| {
        if (std.ascii.eqlIgnoreCase(def.id, provider_id)) continue;
        definitions.appendAssumeCapacity(def);
    }
    definitions.appendAssumeCapacity(try definition(owned, alloc));
    registry.definitions = definitions.items;
    registry.arena = arena;
}

// ----------------------------------------------------------------------------
// Wire names, shared by ACP, the embedded runtime and the TUI's `/provider`.

/// The provider a wire name selects. `registry` holds the configured
/// connections; a configured name it lacks is unknown.
pub fn providerFromWire(name: []const u8, registry: configured_provider.Registry) ?ProviderId {
    if (std.mem.eql(u8, name, "gateway") or std.mem.eql(u8, name, provider_id)) {
        const byok = model_provider.parse(provider_id) orelse return null;
        return byok.bind(registry) catch null;
    }
    if (std.mem.eql(u8, name, "vercel")) return .gateway;
    if (std.mem.eql(u8, name, "codex")) return .codex;
    if (std.mem.eql(u8, name, "grok")) return .grok;
    if (std.mem.eql(u8, name, "google")) return .google;
    const parsed = model_provider.parse(name) orelse return null;
    // fx's own names in another case are not wire names.
    if (parsed != .configured) return null;
    return parsed.bind(registry) catch null;
}

/// The provider a launch names, before any registry is read: `gateway` is the
/// `byok` connection, `vercel` is AI Gateway.
/// It takes the same names as `providerFromWire`, in the same case.
pub fn launchProviderFromWire(name: []const u8) ?ProviderId {
    if (std.mem.eql(u8, name, "gateway") or std.mem.eql(u8, name, provider_id)) return model_provider.parse(provider_id);
    if (std.mem.eql(u8, name, "vercel")) return .gateway;
    if (std.mem.eql(u8, name, "codex")) return .codex;
    if (std.mem.eql(u8, name, "grok")) return .grok;
    if (std.mem.eql(u8, name, "google")) return .google;
    const parsed = model_provider.parse(name) orelse return null;
    // fx's own names in another case are not wire names.
    if (parsed != .configured) return null;
    return parsed;
}

/// The wire name of `provider`. Borrows a configured name from `provider`.
pub fn providerToWire(provider: *const ProviderId) []const u8 {
    return switch (provider.*) {
        .gateway => "vercel",
        .codex => "codex",
        .grok => "grok",
        .google => "google",
        .configured => if (isProvider(provider.*)) "gateway" else provider.label(),
    };
}

pub fn isProvider(provider: ProviderId) bool {
    return provider == .configured and std.ascii.eqlIgnoreCase(provider.label(), provider_id);
}

fn dupeRequiredString(alloc: Allocator, object: std.json.ObjectMap, key: []const u8) ![]u8 {
    const value = object.get(key) orelse return error.InvalidGatewayAuthSession;
    if (value != .string or value.string.len == 0) return error.InvalidGatewayAuthSession;
    return alloc.dupe(u8, value.string);
}

pub fn validBaseUrl(value: []const u8) bool {
    if (value.len == 0 or value.len > max_base_url_bytes) return false;
    for (value) |byte| {
        if (std.ascii.isWhitespace(byte) or std.ascii.isControl(byte)) return false;
    }
    if (std.ascii.startsWithIgnoreCase(value, "ws://") or std.ascii.startsWithIgnoreCase(value, "wss://")) return false;
    _ = configured_provider.validateBaseUrl(value) catch return false;
    return true;
}

pub fn validApiKey(value: []const u8) bool {
    if (value.len == 0 or value.len > max_api_key_bytes) return false;
    for (value) |byte| {
        if (std.ascii.isControl(byte)) return false;
    }
    return true;
}

test "BYOK binding round trips and refuses a malformed file" {
    const alloc = std.testing.allocator;
    const encoded = try stringify(alloc, .{ .base_url = @constCast("https://gateway.example.test/v1"), .api_key = @constCast("sk-test") });
    defer alloc.free(encoded);
    try std.testing.expectEqualStrings("{\"version\":1,\"base_url\":\"https://gateway.example.test/v1\",\"api_key\":\"sk-test\"}\n", encoded);
    var decoded = try parse(alloc, encoded);
    defer decoded.deinit(alloc);
    try std.testing.expectEqualStrings("https://gateway.example.test/v1", decoded.base_url);
    try std.testing.expectEqualStrings("sk-test", decoded.api_key);
    try std.testing.expectError(error.InvalidGatewayAuthSession, parse(alloc, "{\"version\":2,\"base_url\":\"https://a.test/v1\",\"api_key\":\"k\"}"));
    try std.testing.expectError(error.InvalidGatewayAuthSession, parse(alloc, "{\"version\":1,\"base_url\":\"ftp://a.test/v1\",\"api_key\":\"k\"}"));
}

test "BYOK configure args split URL and remaining key" {
    const parsed = parseConfigureArgs("https://gateway.example.test/v1 sk test key") orelse
        return error.TestExpectedConfigureArgs;
    try std.testing.expectEqualStrings("https://gateway.example.test/v1", parsed.base_url);
    try std.testing.expectEqualStrings("sk test key", parsed.api_key);
    try std.testing.expect(parseConfigureArgs("https://gateway.example.test/v1") == null);
    try std.testing.expect(parseConfigureArgs("") == null);
    try std.testing.expect(parseConfigureArgs("http://example.test/v1 key") == null);
    try std.testing.expect(parseConfigureArgs("http://127.0.0.1:8080/v1 key") != null);
}

test "BYOK validation bounds the URL and key" {
    try validate("https://api.example.test/v1", "k");
    try std.testing.expectError(error.InvalidGatewayAuthSession, validate("wss://api.example.test/v1", "k"));
    try std.testing.expectError(error.InvalidGatewayAuthSession, validate("https://api.example.test/v1", "a\nb"));
    try std.testing.expectError(error.InvalidGatewayAuthSession, validate("https://api.example.test/v1", ""));
    var long_key: [max_api_key_bytes + 1]u8 = @splat('k');
    try std.testing.expectError(error.InvalidGatewayAuthSession, validate("https://api.example.test/v1", &long_key));
}

test "BYOK base URL normalization strips a trailing responses path" {
    const alloc = std.testing.allocator;
    const a = try normalizeBaseUrl(alloc, "https://api.example.test/v1/responses/");
    defer alloc.free(a);
    try std.testing.expectEqualStrings("https://api.example.test/v1", a);
    const b = try normalizeBaseUrl(alloc, "http://127.0.0.1:9/v1/");
    defer alloc.free(b);
    try std.testing.expectEqualStrings("http://127.0.0.1:9/v1", b);
}

test "BYOK refreshDefinition replaces the connection and keeps earlier definitions alive" {
    const alloc = std.testing.allocator;
    var registry = try withDefinition(alloc, null);
    defer registry.deinit(alloc);
    const earlier = registry.definitions;
    try refreshDefinition(alloc, &registry);
    try std.testing.expectEqual(@as(usize, 1), registry.definitions.len);
    try std.testing.expectEqualStrings(provider_id, registry.definitions[0].id);
    // A caller that borrowed the earlier slice still reads it.
    try std.testing.expectEqualStrings(provider_id, earlier[0].id);

    // A borrowed view gains an arena of its own and never frees the view.
    var view: configured_provider.Registry = .{ .definitions = earlier };
    defer view.deinit(alloc);
    try refreshDefinition(alloc, &view);
    try std.testing.expectEqual(@as(usize, 1), view.definitions.len);
}

test "BYOK connection never pushes the registry past max_providers" {
    const alloc = std.testing.allocator;
    var full: [configured_provider.max_providers]configured_provider.Definition = undefined;
    for (&full) |*def| def.* = .{ .id = "taken", .protocol = .@"openai-responses", .base_url = "https://example.test/v1", .auth = .none };
    var view: configured_provider.Registry = .{ .definitions = &full };
    try refreshDefinition(alloc, &view);
    try std.testing.expectEqual(configured_provider.max_providers, view.definitions.len);
    try std.testing.expect(view.arena == null);
    try std.testing.expect(view.get(provider_id) == null);
}

test "BYOK key goes only to the base URL its pair names" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(io_mod.getIo(), ".", alloc);
    defer alloc.free(home);
    var values = std.process.Environ.Map.init(alloc);
    try values.put("HOME", home);
    try values.put(api_key_env, "sk-env");
    const environment = try environment_scope.Environment.create(alloc, values);
    defer environment.release();
    const guard = environment_scope.enter(environment);
    defer guard.leave();

    const from_env = (try loadApiKeyFor(alloc, default_base_url)).?;
    defer secret.zeroAndFree(alloc, from_env);
    try std.testing.expectEqualStrings("sk-env", from_env);

    try save(alloc, "https://gateway.example.test/v1/responses", "sk-gateway");
    // A definition built before the save still names the old URL.
    try std.testing.expect(try loadApiKeyFor(alloc, default_base_url) == null);
    const bound = (try loadApiKeyFor(alloc, "https://gateway.example.test/v1")).?;
    defer secret.zeroAndFree(alloc, bound);
    try std.testing.expectEqualStrings("sk-gateway", bound);
    try std.testing.expect(sendsTo("https://gateway.example.test/v1", "sk-gateway"));
    try std.testing.expect(!sendsTo(default_base_url, "sk-env"));
    try std.testing.expect(!sendsTo(default_base_url, "sk-gateway"));
}
