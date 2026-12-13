const provider_set = @import("../core/gateway/provider_set.zig");
const gateway = @import("gateway.zig");
const openai_codex = @import("../gateway/openai_codex.zig");
const openai_codex_models = @import("../gateway/openai_codex_models.zig");
const openai_codex_permission_reviewer = @import("../gateway/openai_codex_permission_reviewer.zig");
const xai_grok = @import("../gateway/xai_grok.zig");
const xai_grok_models = @import("../gateway/xai_grok_models.zig");
const xai_grok_permission_reviewer = @import("../gateway/xai_grok_permission_reviewer.zig");
const google_gemini = @import("../gateway/google_gemini.zig");
const google_gemini_models = @import("../gateway/google_gemini_models.zig");
const google_gemini_permission_reviewer = @import("../gateway/google_gemini_permission_reviewer.zig");
const provider_catalog = @import("../core/auth/provider_catalog.zig");
const chat_completions = @import("../gateway/chat_completions.zig");
const configured_provider = @import("../core/config/configured_provider.zig");
const model_capabilities = @import("../core/config/model_capabilities.zig");
const openai_codex_search = @import("../gateway/openai_codex_search.zig");
const configured_responses_search = @import("../gateway/configured_responses_search.zig");

/// fork(byok): Grok's subscription Responses route runs its hosted
/// `web_search` by default. A loaded catalog entry decides per model
/// (`supports_backend_search`).
fn grokFallbackModelCapabilities(_: []const u8) model_capabilities.Capabilities {
    return .{ .supports_web_search = true };
}

fn configuredBundle(_: ?*anyopaque, definition: *const configured_provider.Definition) provider_set.Bundle {
    return chat_completions.bundle(definition);
}

pub const native = provider_set.Set{
    .configured_fn = configuredBundle,
    .gateway = gateway.provider_bundle,
    .codex = .{
        .capabilities = openai_codex.bundle_capabilities,
        .presentation = provider_catalog.find(.codex),
        .auth_strategy = .chatgpt,
        .title_model = openai_codex_models.title_model,
        .agent_stream = openai_codex.agent_stream_provider,
        .cli_model_catalog = openai_codex_models.cli_model_catalog_provider,
        .model_catalog = openai_codex_models.model_catalog_provider,
        .permission_reviewer = openai_codex_permission_reviewer.provider,
        // fork(byok): Codex calls its reserved `web.run` namespace, which fx
        // runs through the account-bound `/alpha/search`.
        .web_search = .{ .projection = .codex_namespace, .executor = openai_codex_search.provider },
    },
    .grok = .{
        .presentation = provider_catalog.find(.grok),
        .auth_strategy = .grok,
        .fallback_model_capabilities_fn = grokFallbackModelCapabilities,
        .title_model = xai_grok_models.title_model,
        .agent_stream = xai_grok.agent_stream_provider,
        .cli_model_catalog = xai_grok_models.cli_model_catalog_provider,
        .model_catalog = xai_grok_models.model_catalog_provider,
        .permission_reviewer = xai_grok_permission_reviewer.provider,
        // fork(byok): xAI's hosted search, else the configured local search.
        .web_search = .{ .projection = .hosted, .executor = configured_responses_search.provider },
    },
    .google = .{
        .capabilities = google_gemini.bundle_capabilities,
        .presentation = provider_catalog.find(.google),
        .title_model = google_gemini_models.title_model,
        .agent_stream = google_gemini.agent_stream_provider,
        .cli_model_catalog = google_gemini_models.cli_model_catalog_provider,
        .model_catalog = google_gemini_models.model_catalog_provider,
        .permission_reviewer = google_gemini_permission_reviewer.provider,
    },
};

test "only the gateway and Codex catalogs are authoritative for subagent overrides" {
    const std = @import("std");
    try std.testing.expect(native.gateway.capabilities.authoritative_model_catalog);
    try std.testing.expect(native.codex.capabilities.authoritative_model_catalog);
    try std.testing.expect(!native.grok.capabilities.authoritative_model_catalog);
}

test "fork(byok): each native route says how it runs web_search" {
    const std = @import("std");
    try std.testing.expect(native.gateway.web_search.gateway_advertisement);
    try std.testing.expect(native.gateway.webSearchAvailable(.{}));
    try std.testing.expectEqual(.codex_namespace, native.codex.web_search.projection);
    try std.testing.expect(native.codex.web_search.executor.?.execute_fn == openai_codex_search.provider.execute_fn);
    try std.testing.expectEqual(.hosted, native.grok.web_search.projection);
    try std.testing.expect(native.grok.webSearchAvailable(native.grok.fallbackModelCapabilities("grok-4.6")));
    try std.testing.expect(!native.google.webSearchAvailable(.{}));
}
