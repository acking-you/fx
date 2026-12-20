const std = @import("std");
const fmt_rt = @import("../shared/fmt_rt.zig");
const toolbox = @import("toolbox.zig");
const testing_allocator = @import("../shared/testing_allocator.zig");
const profiles = @import("../profiles/profiles.zig");
const model_tool_schema = @import("model_tool_schema.zig");
const permissions = @import("../permissions/permissions.zig");
const tool_dispatch = @import("tool_dispatch.zig");
const tool_set_contract = @import("tool_set.zig");
const types = @import("../shared/types.zig");
const builtin = @import("builtin");
const exec_shell = @import("../execution/exec_shell.zig");
const capability = @import("../tool_bridge/tool_bridge.zig").capability;

const Allocator = std.mem.Allocator;

pub const Options = struct {
    permission_mode: types.PermissionMode = .auto,
    permission_rules: types.PermissionRuleSet = .{},
    subagent_available: bool = false,
    /// Whether this surface runs monitors: only the terminal UI does.
    monitor_available: bool = false,
    /// Profiles main can start a subagent in, listed beside the `subagent` tool.
    subagent_profiles: []const profiles.Entry = &.{},
    /// Built-in tools fx lists in the toolbox menu instead of sending.
    behind_toolbox: []const []const u8 = &toolbox.default_behind,
    /// fork(byok): the bash-first tool mode, resolved against
    /// `permission_mode` (`bashFirstEffective`).
    bash_first: types.BashFirstPreference = .auto,
    /// fork(byok): whether the selected provider route can run `web_search`
    /// (natively, through Codex's `web.run`, or through a local executor);
    /// `provider_set.Bundle.webSearchAvailable`.
    web_search_available: bool = true,
    /// fork(byok): the selected route sends `web_search` as the
    /// provider-neutral function and projects it at its own boundary (Codex
    /// `web.run`, hosted Responses search, or local execution) instead of
    /// the Vercel gateway's provider advertisement.
    web_search_function: bool = false,
    /// fork(byok): a sandbox policy is loaded (valid or not). Admission then
    /// refuses every `exec_command` call (`tool_admission.commandCallRefusal`),
    /// so Unified Exec is not offered, and bash-first mode does not apply.
    /// `shell_projection` sets it from its `runner` variant.
    sandbox_execution: bool = false,
    /// fork(byok): bash-first CodeMode. The caller lends the agent's tools to
    /// the commands it runs (`tool_bridge_capability.AgentCapability`), so
    /// `fxtool` inside an `exec_command` command can call them. The model is
    /// told so whenever it gets `exec_command` (`codeModeGuidance`).
    code_mode: bool = false,
    /// fork(byok): the host's tools that a command may run again without
    /// asking anyone (`tool_bridge_agent.rerunnableHostTools`), which the
    /// CodeMode guidance names as the tools `fxtool` suits. Borrowed.
    code_mode_tools: []const CodeModeTool = &.{},

    pub fn bashFirstEffective(self: Options) bool {
        return self.bash_first.resolve(self.permission_mode);
    }
};

/// fork(byok): a host tool the CodeMode guidance names.
pub const CodeModeTool = struct {
    /// `[A-Za-z0-9_-]{1,128}` (`host_tool_runtime`), so a command needs no
    /// quoting for it.
    name: []const u8,
    /// The argument a loop over many inputs fills, by the same rule as the
    /// name; null when the tool has none (`tool_bridge_agent.loopKey`).
    key: ?[]const u8 = null,
};

// fork(byok)
const bash_first_guidance =
    "Bash-first mode is active. Use exec_command for workspace discovery and code search; prefer `rg` for text and `rg --files` for file lists (fall back only when rg is unavailable). Specialized workspace discovery tools are intentionally hidden in this mode.";

// fork(byok): CodeMode's standing guidance (`docs/fork-port/code-mode.md`),
// model-visible. It says when and how to use `fxtool`; the command's own
// reference is `fxtool --help` (`tool_bridge/client.zig`'s `usage_text`).
// Bash and Zsh get the shell's idioms: the named text when the host has
// tools `fxtool` suits, which a measured run showed the model then uses from
// its first step, and the compact text otherwise. cmd.exe and PowerShell get
// no idioms. `{[list]f}` is `ApplicationTools`, `{[first]f}` and `{[loop]f}`
// are `capability.Invocation`, and `{[key]s}` is the loop tool's key. Every
// text opens with "Code mode is active", which `tests/e2e/cli.test.ts` and
// infx pin.
const code_mode_posix_opening =
    "Code mode is active: a command run with exec_command can call your other tools, and fxtool exists only there. `fxtool TOOL '<json arguments>'` takes a tool's name and arguments as a direct call does and prints only its result";
const code_mode_posix_closing =
    " Approval is as for a direct call. Relative paths in arguments resolve against the workspace root. `fxtool --help` shows more; if `fxtool` is not found, run \"$FX_TOOL_BIN\".";
const code_mode_named_text = code_mode_posix_opening ++
    ". This suits {[list]f}, whose results can be large. Call a tool directly only when you want one small result whole. When a result may be large, when you need only part of it, or when you need one tool for many inputs, do not call it directly: run it inside one exec_command call and filter or loop there, as in `{[first]f} '<json>' | jq '<filter>'` or `for x in A B C; do {[loop]f} \"{{\\\"{[key]s}\\\":\\\"$x\\\"}}\"; done`. You then read only what the command prints." ++
    code_mode_posix_closing;
const code_mode_compact_text = code_mode_posix_opening ++
    ", so a command can filter a large result (`fxtool TOOL '<json>' | rg '<pattern>'`) or run one tool for many inputs in a loop. For workspace files and searches use the shell's own commands." ++
    code_mode_posix_closing;
const code_mode_other_shell_opening =
    "Code mode is active: a command run with exec_command can call your other tools. `fxtool TOOL JSON` takes a tool's name and arguments (one JSON object, quoted for this shell; `-` reads it from stdin) as a direct call does and prints only its result.";
const code_mode_other_shell_closing =
    " Call a tool directly when you want one small result whole. Use fxtool when a result is large or you need only part of it (pipe it through a filter), or to run one tool for many inputs in one loop: you then read only what the command prints. Approval is as for a direct call. Relative paths in arguments resolve against the workspace root. `fxtool --help` shows more; if `fxtool` is not found, run the program the FX_TOOL_BIN variable names.";
const code_mode_other_shell_text = code_mode_other_shell_opening ++ code_mode_other_shell_closing;
const code_mode_other_shell_named_text = code_mode_other_shell_opening ++
    " This suits {[list]f}, whose results can be large." ++ code_mode_other_shell_closing;
/// fork(byok): the longest CodeMode guidance. A text that names the host's
/// tools lists fewer of them to stay within it, and none when not even one
/// fits.
const code_mode_guidance_max_bytes: usize = 1200;
/// fork(byok): the most host tools the CodeMode guidance names; it counts
/// the rest.
const code_mode_max_named_tools: usize = 8;

comptime {
    if (code_mode_compact_text.len > code_mode_guidance_max_bytes or code_mode_other_shell_text.len > code_mode_guidance_max_bytes) {
        @compileError("CodeMode guidance exceeds code_mode_guidance_max_bytes");
    }
}

/// The longest profile description shown to the model, on one line.
const max_profile_description_bytes = 160;

const BuildKind = enum { full, read_only };

const TestInput = struct {};

fn testInputDeinit(ptr: *anyopaque, alloc: Allocator) void {
    alloc.destroy(@as(*TestInput, @ptrCast(@alignCast(ptr))));
}

fn decodeTestInput(ctx: tool_dispatch.DispatchContext, _: []const u8) tool_dispatch.DispatchError!tool_dispatch.DecodeResult {
    const input = try ctx.allocator.create(TestInput);
    input.* = .{};
    return .{ .input = .{ .ptr = input, .deinit_fn = testInputDeinit } };
}

fn callTestTool(ctx: tool_dispatch.DispatchContext, _: tool_dispatch.ToolInput) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    return .{ .success = try ctx.allocator.dupe(u8, "test tool result") };
}

fn testToolReadsOnly(_: tool_dispatch.ToolInput) bool {
    return true;
}

fn testToolIsIrreversible(_: tool_dispatch.ToolInput) bool {
    return false;
}

const test_tool_seed = tool_dispatch.Tool{
    .name = "test_tool",
    .description = "Test registered tool.",
    .model_schema = .{
        .name = "test_tool",
        .description = "Test registered tool.",
    },
    .decode = decodeTestInput,
    .call = callTestTool,
    .reads_only_fn = testToolReadsOnly,
    .irreversible_fn = testToolIsIrreversible,
};

const test_read_file = blk: {
    var spec = test_tool_seed;
    spec.name = "read_file";
    spec.description = "Test file read. When to use: exercise registered read projection. When NOT to use: assert product-specific filesystem behavior.";
    spec.model_schema = .{
        .name = "read_file",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{
                .{ .name = "path", .json_type = .string },
            },
            .required = &.{"path"},
        }),
    };
    spec.executor_kind = .read_file;
    spec.activity_kind = .read;
    spec.requires_approval = false;
    spec.action_label = "Reading";
    spec.completed_action_label = "Read";
    spec.label_arg_kind = .path;
    spec.label_arg_default = "file";
    spec.permission_target_kind = .path_existing;
    break :blk spec;
};

const test_write_file = blk: {
    var spec = test_read_file;
    spec.name = "write_file";
    spec.description = "Test file write. When to use: exercise registered mutation projection. When NOT to use: assert product-specific filesystem behavior.";
    spec.model_schema = .{
        .name = "write_file",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{
                .{ .name = "path", .json_type = .string },
                .{ .name = "content", .json_type = .string },
            },
            .required = &.{ "path", "content" },
        }),
    };
    spec.executor_kind = .write_file;
    spec.activity_kind = .write;
    spec.requires_approval = true;
    spec.action_label = "Writing";
    spec.completed_action_label = "Wrote";
    spec.label_arg_kind = .path;
    spec.label_arg_default = "file";
    spec.permission_target_kind = .path_create_parent;
    break :blk spec;
};

const test_edit_file = blk: {
    var spec = test_read_file;
    spec.name = "edit_file";
    spec.description = "Test file editing. When to use: exercise registered edit projection. When NOT to use: assert product-specific filesystem behavior.";
    spec.model_schema = .{
        .name = "edit_file",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{
                .{ .name = "path", .json_type = .string },
                .{ .name = "old_string", .json_type = .string },
                .{ .name = "new_string", .json_type = .string },
            },
            .required = &.{ "path", "old_string", "new_string" },
        }),
    };
    spec.executor_kind = .edit_file;
    spec.activity_kind = .edit;
    spec.requires_approval = true;
    spec.action_label = "Editing";
    spec.completed_action_label = "Edited";
    spec.label_arg_kind = .path;
    spec.label_arg_default = "file";
    spec.permission_target_kind = .path_existing_parent;
    break :blk spec;
};

const test_glob_files = blk: {
    var spec = test_read_file;
    spec.name = "glob_files";
    spec.description = "Test filename matching. When to use: exercise registered search projection. When NOT to use: assert product-specific filesystem behavior.";
    spec.model_schema = .{
        .name = "glob_files",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{
                .{ .name = "pattern", .json_type = .string },
                .{ .name = "path", .json_type = .string },
            },
            .required = &.{"pattern"},
        }),
    };
    spec.executor_kind = .glob_files;
    spec.activity_kind = .list;
    spec.action_label = "Matching";
    spec.completed_action_label = "Matched";
    spec.label_arg_kind = .pattern;
    spec.label_arg_default = "pattern";
    break :blk spec;
};

const test_grep_files = blk: {
    var spec = test_read_file;
    spec.name = "grep_files";
    spec.description = "Test text search. When to use: exercise registered search projection. When NOT to use: assert product-specific filesystem behavior.";
    spec.model_schema = .{
        .name = "grep_files",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{
                .{ .name = "pattern", .json_type = .string },
            },
            .required = &.{"pattern"},
        }),
    };
    spec.executor_kind = .grep_files;
    spec.activity_kind = .read;
    spec.requires_approval = false;
    spec.action_label = "Searching";
    spec.completed_action_label = "Searched";
    spec.label_arg_kind = .pattern;
    spec.label_arg_default = "pattern";
    spec.permission_target_kind = .path_optional_existing;
    break :blk spec;
};

fn writeTestWebSearchProviderAdvertisement(
    _: Allocator,
    writer: *std.Io.Writer,
) tool_dispatch.ProviderAdvertisementError!void {
    try writer.writeAll("{\"type\":\"provider\",\"id\":\"gateway.perplexity_search\",\"name\":\"perplexity_search\",\"args\":{}}");
}

const test_web_fetch = blk: {
    var spec = test_read_file;
    spec.name = "web_fetch";
    spec.model_schema = .{
        .name = "web_fetch",
        .description = spec.description,
    };
    spec.executor_kind = .web_fetch;
    spec.label_arg_kind = .url;
    spec.label_arg_default = "url";
    spec.permission_target_kind = .none;
    break :blk spec;
};

const test_web_search_base = blk: {
    var spec = test_web_fetch;
    spec.name = "web_search";
    spec.description = "Test web search guidance.";
    spec.model_schema = .{
        .name = "web_search",
        .description = spec.description,
    };
    spec.executor_kind = .web_search;
    spec.label_arg_kind = .query;
    spec.label_arg_default = "web";
    break :blk spec;
};

const test_web_search = blk: {
    var spec = test_web_search_base;
    spec.write_provider_advertisement_fn = writeTestWebSearchProviderAdvertisement;
    spec.provider_executed = true;
    break :blk spec;
};

const test_shell = blk: {
    var spec = test_read_file;
    spec.name = "shell";
    spec.description = "Test shell. When to use: exercise registered shell projection. When NOT to use: assert product-specific shell behavior.";
    spec.model_schema = .{
        .name = "shell",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{
                .{ .name = "action", .json_type = .string, .shape = &.{ .enum_values = &.{"run"} } },
                .{ .name = "command", .json_type = .string },
            },
            .required = &.{ "action", "command" },
            .additional_properties = false,
        }),
    };
    spec.executor_kind = .terminal;
    spec.activity_kind = .command;
    spec.requires_approval = true;
    spec.action_label = "Running shell";
    spec.completed_action_label = "Ran shell";
    spec.label_arg_kind = .action;
    spec.label_arg_default = "session";
    spec.permission_target_kind = .none;
    break :blk spec;
};

const test_toolbox = blk: {
    var spec = test_read_file;
    spec.name = "toolbox";
    spec.description = "Test toolbox.";
    spec.model_schema = .{ .name = "toolbox", .description = spec.description };
    spec.model_visible = true;
    spec.executor_kind = .toolbox;
    spec.activity_kind = .read;
    spec.requires_approval = false;
    spec.action_label = "Using";
    spec.completed_action_label = "Used";
    spec.label_arg_kind = .name;
    spec.label_arg_default = "toolbox";
    spec.permission_target_kind = .none;
    break :blk spec;
};

const test_monitor = blk: {
    var spec = test_shell;
    spec.name = "monitor";
    spec.description = "Test monitor.";
    spec.model_schema = .{ .name = "monitor", .description = spec.description };
    break :blk spec;
};

const test_install_skill = blk: {
    var spec = test_toolbox;
    spec.name = "install_skill";
    spec.description = "Test install skill. When to use: exercise registered write-tool projection. When NOT to use: assert product-specific installation behavior.";
    spec.model_schema = .{
        .name = "install_skill",
        .description = spec.description,
    };
    spec.executor_kind = .install_skill;
    spec.activity_kind = .write;
    spec.requires_approval = true;
    spec.action_label = "Installing skill";
    spec.completed_action_label = "Installed skill";
    spec.label_arg_kind = .source;
    break :blk spec;
};

const test_subagent = blk: {
    var spec = test_toolbox;
    spec.name = "subagent";
    spec.description = "Test subagent. When to use: exercise registered subagent projection. When NOT to use: assert product-specific child management.";
    spec.model_schema = .{
        .name = "subagent",
        .description = spec.description,
    };
    spec.executor_kind = .subagent;
    spec.activity_kind = .subagent;
    spec.action_label = "Managing";
    spec.completed_action_label = "Managed";
    spec.label_arg_kind = .none;
    spec.label_arg_default = "subagent";
    break :blk spec;
};

const test_ask_user_question = blk: {
    var spec = test_subagent;
    spec.name = "ask_user_question";
    spec.description = "Test user question. When to use: exercise registered interactive projection. When NOT to use: assert product-specific question behavior.";
    spec.model_schema = .{
        .name = "ask_user_question",
        .description = spec.description,
    };
    spec.executor_kind = .ask_user_question;
    spec.activity_kind = .ask;
    spec.requires_approval = false;
    spec.action_label = "Asking";
    spec.completed_action_label = "Asked";
    spec.label_arg_kind = .none;
    spec.label_arg_default = "";
    spec.permission_target_kind = .none;
    break :blk spec;
};

const test_vision = blk: {
    var spec = test_read_file;
    spec.name = "vision";
    spec.description = "Test route-filtered vision capability.";
    spec.model_schema = .{
        .name = "vision",
        .description = spec.description,
    };
    spec.executor_kind = .vision;
    spec.activity_kind = .read;
    spec.requires_approval = true;
    spec.approval_policy = .ask_only;
    spec.action_label = "Inspecting";
    spec.completed_action_label = "Inspected";
    spec.label_arg_kind = .none;
    spec.label_arg_default = "images";
    spec.permission_target_kind = .none;
    break :blk spec;
};

const test_read_tool_result = blk: {
    var spec = test_read_file;
    spec.name = "read_tool_result";
    spec.description = "Test tool result lookup. When to use: exercise registry projection. When NOT to use: assert product-specific session behavior.";
    spec.model_schema = .{
        .name = "read_tool_result",
        .description = spec.description,
    };
    spec.executor_kind = .read_tool_result;
    spec.activity_kind = .read;
    spec.requires_approval = false;
    spec.action_label = "Reading";
    spec.completed_action_label = "Read";
    spec.label_arg_kind = .path;
    spec.label_arg_default = "tool result";
    spec.permission_target_kind = .none;
    break :blk spec;
};

fn writeTestMirrorProviderAdvertisement(
    _: Allocator,
    writer: *std.Io.Writer,
) tool_dispatch.ProviderAdvertisementError!void {
    try writer.writeAll("{\"type\":\"provider\",\"id\":\"gateway.mirror_search\",\"name\":\"mirror_search\",\"args\":{}}");
}

const test_mirror_provider_tool = blk: {
    var spec = test_web_search_base;
    spec.name = "mirror_search";
    spec.write_provider_advertisement_fn = writeTestMirrorProviderAdvertisement;
    spec.provider_executed = true;
    break :blk spec;
};

/// Owns the selected registry names and any separate guidance required by
/// included provider-executed tools. The caller must deinitialize the result
/// with the allocator passed to the builder.
pub const EffectiveToolProjection = struct {
    /// Borrowed registry names selected for model advertisement. The slice
    /// storage is owned by this projection.
    advertised_names: []const []const u8,
    /// Exact borrowed built-in schemas selected for model advertisement. The
    /// slice storage is owned by this projection.
    advertised_functions: []const model_tool_schema.FunctionSchema,
    custom_guidance: []u8,
    /// The built-in tools behind toolbox that this agent may use: the ones
    /// `Options.behind_toolbox` names that would be offered if they were
    /// direct. Toolbox lists, searches, opens, and runs only these. Borrowed
    /// names; the slice storage is owned by this projection.
    toolbox_builtins: []const []const u8,
    /// fork(byok): the model was told its commands can call its tools
    /// (`codeModeGuidance`) and its default shell is Bash or Zsh, whose
    /// idioms CodeMode's just-in-time hints write
    /// (`agent/runtime/code_mode_hint.zig`).
    code_mode_idioms: bool = false,

    pub fn deinit(self: *EffectiveToolProjection, alloc: Allocator) void {
        alloc.free(self.advertised_names);
        alloc.free(self.toolbox_builtins);
        alloc.free(self.advertised_functions);
        alloc.free(self.custom_guidance);
        self.* = undefined;
    }
};

pub fn containsName(names: []const []const u8, expected: []const u8) bool {
    for (names) |name| if (std.mem.eql(u8, name, expected)) return true;
    return false;
}

const test_all_tools = [_]tool_dispatch.Tool{
    test_glob_files,
    test_grep_files,
    test_read_file,
    test_write_file,
    test_edit_file,
    test_web_fetch,
    test_web_search,
    test_shell,
    test_install_skill,
    test_subagent,
    test_ask_user_question,
    test_vision,
    test_read_tool_result,
};

const test_order = [_][]const u8{
    "read_file",
    "glob_files",
    "grep_files",
    "edit_file",
    "write_file",
    "shell",
    "subagent",
    "install_skill",
    "ask_user_question",
    "web_fetch",
    "web_search",
};

const test_read_only_names = [_][]const u8{
    "read_file",
    "glob_files",
    "grep_files",
};

const test_tool_set = tool_set_contract.ToolSet{
    .registry = .{ .tools = test_all_tools[0..] },
    .order = test_order[0..],
    .read_only_tool_names = test_read_only_names[0..],
};

fn testToolSetForRegistry(tools: []const tool_dispatch.Tool) tool_set_contract.ToolSet {
    return .{
        .registry = .{ .tools = tools },
        .order = test_order[0..],
        .read_only_tool_names = test_read_only_names[0..],
    };
}

fn buildTestModelToolProjection(alloc: Allocator, options: Options) !EffectiveToolProjection {
    return buildModelToolProjectionForSet(alloc, test_tool_set, options);
}

fn buildTestModelToolProjectionForRegistry(alloc: Allocator, tools: []const tool_dispatch.Tool, options: Options) !EffectiveToolProjection {
    return buildModelToolProjectionForSet(alloc, testToolSetForRegistry(tools), options);
}

pub fn buildModelToolProjectionForSet(alloc: Allocator, tool_set: tool_set_contract.ToolSet, options: Options) !EffectiveToolProjection {
    return buildToolProjection(alloc, tool_set, .full, options);
}

pub fn buildReadOnlyModelToolProjectionForSet(alloc: Allocator, tool_set: tool_set_contract.ToolSet, options: Options) !EffectiveToolProjection {
    return buildToolProjection(alloc, tool_set, .read_only, options);
}

fn buildToolProjection(alloc: Allocator, tool_set: tool_set_contract.ToolSet, kind: BuildKind, options: Options) !EffectiveToolProjection {
    var advertised_names: std.ArrayList([]const u8) = .empty;
    errdefer advertised_names.deinit(alloc);
    var advertised_functions: std.ArrayList(model_tool_schema.FunctionSchema) = .empty;
    errdefer advertised_functions.deinit(alloc);
    var guidance_out: std.Io.Writer.Allocating = .init(alloc);
    errdefer guidance_out.deinit();

    var first_custom_guidance = true;
    // fork(byok): bash-first only makes sense when the model actually
    // receives the shell it is told to use. A tool set without an advertised
    // `exec_command` keeps the specialized discovery tools and skips the `rg`
    // guidance.
    const bash_first_active = options.bashFirstEffective() and toolSetAdvertisesExecCommand(tool_set, kind, options);

    for (tool_set.order) |tool_name| {
        const tool = tool_set.registry.lookup(tool_name) orelse continue;
        try appendBuiltinTool(alloc, &advertised_names, &advertised_functions, &guidance_out.writer, &first_custom_guidance, tool.*, kind, tool_set, options, bash_first_active);
    }

    if (kind == .full) {
        for (tool_set.registry.tools) |tool| {
            if (isCanonicalToolName(tool_set, tool.name)) continue;
            try appendBuiltinTool(alloc, &advertised_names, &advertised_functions, &guidance_out.writer, &first_custom_guidance, tool, kind, tool_set, options, bash_first_active);
        }
    }

    // fork(byok): name the default shell whenever the model gets exec_command.
    const exec_advertised = containsName(advertised_names.items, "exec_command");
    const posix_shell = if (exec_advertised)
        (try writeDefaultShell(&guidance_out.writer, &first_custom_guidance)).posix()
    else
        false;

    if (bash_first_active) {
        if (!first_custom_guidance) try guidance_out.writer.writeAll("\n\n");
        first_custom_guidance = false;
        try guidance_out.writer.writeAll(bash_first_guidance);
    }

    // fork(byok): CodeMode only helps a model that can run commands.
    const code_mode_told = options.code_mode and exec_advertised;
    if (code_mode_told) {
        if (!first_custom_guidance) try guidance_out.writer.writeAll("\n\n");
        var code_mode_buffer: [code_mode_guidance_max_bytes]u8 = undefined;
        try guidance_out.writer.writeAll(codeModeGuidance(&code_mode_buffer, posix_shell, options.code_mode_tools));
    }

    const custom_guidance = try guidance_out.toOwnedSlice();
    errdefer alloc.free(custom_guidance);
    const names = try advertised_names.toOwnedSlice(alloc);
    errdefer alloc.free(names);
    const functions = try advertised_functions.toOwnedSlice(alloc);
    errdefer alloc.free(functions);
    const toolbox_builtins = try offeredBehindToolbox(alloc, tool_set, kind, options, bash_first_active);
    return .{
        .advertised_names = names,
        .advertised_functions = functions,
        .custom_guidance = custom_guidance,
        .toolbox_builtins = toolbox_builtins,
        .code_mode_idioms = code_mode_told and posix_shell,
    };
}

/// fork(byok): writes the sentence that names the host's default shell for
/// `exec_command`, as its own paragraph, and returns that shell's syntax.
fn writeDefaultShell(writer: *std.Io.Writer, first_custom_guidance: *bool) !exec_shell.CommandSyntax {
    if (!first_custom_guidance.*) try writer.writeAll("\n\n");
    first_custom_guidance.* = false;
    var shell_buffer: [4096]u8 = undefined;
    const shell = exec_shell.configuredOrDefaultLoginShellInto(&shell_buffer);
    const syntax = exec_shell.commandSyntax(shell) orelse return error.UnsupportedShell;
    const shell_name: []const u8 = switch (syntax) {
        .bash => if (builtin.target.os.tag == .windows) "Git Bash" else "Bash",
        .zsh => "Zsh",
        .cmd => "Command Prompt",
        .powershell => "PowerShell",
    };
    const syntax_name: []const u8 = switch (syntax) {
        .bash => "Bash",
        .zsh => "Zsh",
        .cmd => "cmd.exe",
        .powershell => "PowerShell",
    };
    try writer.print(
        "The default shell for exec_command on this host is {s} ({s} syntax). Generate compatible cmd text unless the call explicitly supplies a different absolute shell path.",
        .{ shell_name, syntax_name },
    );
    return syntax;
}

/// fork(byok): the CodeMode guidance for a default shell that is Bash or Zsh
/// (`posix`) or not, naming as many of `tools` as fit in `buffer`, at most
/// `code_mode_max_named_tools`, and the text without names when none fit.
/// The result is `buffer`'s or a constant.
fn codeModeGuidance(buffer: *[code_mode_guidance_max_bytes]u8, posix: bool, tools: []const CodeModeTool) []const u8 {
    var shown = @min(tools.len, code_mode_max_named_tools);
    while (shown > 0) : (shown -= 1) {
        var writer: std.Io.Writer = .fixed(buffer);
        printNamedGuidance(&writer, posix, tools, shown) catch continue;
        return writer.buffered();
    }
    return if (posix) code_mode_compact_text else code_mode_other_shell_text;
}

/// The CodeMode guidance that names the first `shown` of `tools`. Its
/// examples call the first of them, and loop over the first of them that
/// has a key, or over the first one with the placeholder `KEY`.
fn printNamedGuidance(writer: *std.Io.Writer, posix: bool, tools: []const CodeModeTool, shown: usize) std.Io.Writer.Error!void {
    const list: ApplicationTools = .{ .tools = tools, .shown = shown };
    if (!posix) return writer.print(code_mode_other_shell_named_text, .{ .list = list });
    const loop = for (tools[0..shown]) |tool| {
        if (tool.key != null) break tool;
    } else CodeModeTool{ .name = tools[0].name, .key = "KEY" };
    try writer.print(code_mode_named_text, .{
        .list = list,
        .first = capability.Invocation{ .tool = tools[0].name },
        .loop = capability.Invocation{ .tool = loop.name },
        .key = loop.key.?,
    });
}

/// fork(byok): "the application tools a, b and c", or "the application tool
/// a" for one, written with `{f}`. Past `shown` names it counts the rest:
/// "a, b and 3 more".
const ApplicationTools = struct {
    tools: []const CodeModeTool,
    shown: usize,

    pub fn format(self: ApplicationTools, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.tools.len == 1) return writer.print("the application tool {s}", .{self.tools[0].name});
        try writer.writeAll("the application tools ");
        const hidden = self.tools.len - self.shown;
        for (self.tools[0..self.shown], 0..) |tool, index| {
            if (index > 0) try writer.writeAll(if (hidden == 0 and index + 1 == self.shown) " and " else ", ");
            try writer.writeAll(tool.name);
        }
        if (hidden > 0) try writer.print(" and {d} more", .{hidden});
    }
};

/// The names in `options.behind_toolbox` whose tools this agent is offered,
/// by the same rule as a direct tool (`builtinOffered`). Caller frees the
/// slice.
fn offeredBehindToolbox(alloc: Allocator, tool_set: tool_set_contract.ToolSet, kind: BuildKind, options: Options, bash_first_active: bool) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    errdefer names.deinit(alloc);
    for (options.behind_toolbox) |name| {
        const tool = tool_set.registry.lookup(name) orelse continue;
        if (bash_first_active and isBashFirstHiddenTool(tool.*)) continue;
        if (builtinOffered(tool.*, kind, tool_set, options)) try names.append(alloc, name);
    }
    return names.toOwnedSlice(alloc);
}

/// Whether this agent is offered `tool` at all, wherever it is placed: the
/// host has it and no rule takes it away with another tool. A tool this
/// says no to is neither sent nor listed behind toolbox.
fn builtinOffered(tool: tool_dispatch.Tool, kind: BuildKind, tool_set: tool_set_contract.ToolSet, options: Options) bool {
    if (!tool.model_visible) return false;
    if (!includeBuiltinForKind(tool.name, kind, tool_set)) return false;
    if (std.mem.eql(u8, tool.name, "subagent") and !options.subagent_available) return false;
    if (std.mem.eql(u8, tool.name, "monitor") and !options.monitor_available) return false;
    // fork(byok): Unified Exec needs a host that spawns processes.
    if ((tool.executor_kind == .exec_command or tool.executor_kind == .write_stdin) and
        (!unifiedExecSupported() or options.sandbox_execution)) return false;
    // fx calls vision by name while attached images wait; it is never offered.
    if (std.mem.eql(u8, tool.name, "vision")) return false;
    if (std.mem.eql(u8, tool.name, "web_search") and !options.web_search_available) return false;
    if (options.permission_mode != .yolo) {
        if (providerOwned(tool, options) and tool.provider_executed and !providerExecutionIsAllowed(tool.name, options.permission_rules)) return false;
        // A deny keyed by the tool's name, and for monitor one keyed by
        // shell, takes it away; admission refuses its calls by the same rule.
        if (permissions.rulesHideTool(options.permission_rules, tool.name)) return false;
    }
    return true;
}
/// Whether the provider defines and runs `tool` itself from its own
/// advertisement, so fx sends no function schema for it.
fn providerOwned(tool: tool_dispatch.Tool, options: Options) bool {
    if (options.web_search_function and std.mem.eql(u8, tool.name, "web_search")) return false;
    return tool.provider_executed or tool.write_provider_advertisement_fn != null;
}

fn appendBuiltinTool(
    alloc: Allocator,
    advertised_names: *std.ArrayList([]const u8),
    advertised_functions: *std.ArrayList(model_tool_schema.FunctionSchema),
    guidance_writer: *std.Io.Writer,
    first_custom_guidance: *bool,
    tool: tool_dispatch.Tool,
    kind: BuildKind,
    tool_set: tool_set_contract.ToolSet,
    options: Options,
    bash_first_active: bool,
) !void {
    if (bash_first_active and isBashFirstHiddenTool(tool)) return;
    if (!builtinOffered(tool, kind, tool_set, options)) return;
    // toolbox opens and runs these, so they stay out of the tools list
    // (`tests/tla/toolbox/Toolbox.tla` ToolsFixed), and with toolbox denied
    // they're denied too.
    if (toolNameInSet(options.behind_toolbox, tool.name)) return;
    try advertised_names.append(alloc, tool.name);
    if (!providerOwned(tool, options)) {
        var schema = tool.model_schema;
        // fork(byok): only exec_command has one, and it is advertised here,
        // so this is when the model is told about CodeMode (`code_mode_told`).
        if (options.code_mode) if (tool.code_mode_description) |text| {
            schema.description = text;
        };
        try advertised_functions.append(alloc, schema);
    }
    if (std.mem.eql(u8, tool.name, "subagent") and options.subagent_profiles.len > 0) {
        if (first_custom_guidance.*) {
            first_custom_guidance.* = false;
        } else {
            try guidance_writer.writeAll("\n\n");
        }
        try writeProfileGuidance(guidance_writer, options.subagent_profiles);
    }
    if (providerOwned(tool, options) and tool.write_provider_advertisement_fn != null) {
        if (first_custom_guidance.*) {
            first_custom_guidance.* = false;
        } else {
            try guidance_writer.writeAll("\n\n");
        }
        try guidance_writer.writeAll(tool.description);
    }
}

/// Lists the profiles a subagent can start in, for the `subagent` tool's
/// `profile`. A repository's descriptions are its own text, so each is cut to
/// one bounded line and marked as the repository's.
fn writeProfileGuidance(writer: *std.Io.Writer, entries: []const profiles.Entry) !void {
    try writer.writeAll("Agent profiles for the subagent tool's profile, a child's tools, permission mode, model, and prompt. Name one only when the task needs it; without one the child starts in the main profile and gets from you anything it leaves unset:");
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.name, profiles.main_name)) continue;
        try fmt_rt.print(writer, "\n- {s}", .{entry.name});
        switch (entry.source) {
            .project => try writer.writeAll(" (from this repository)"),
            .mod => if (entry.mod_name) |mod_name|
                try fmt_rt.print(writer, " (from mod {s})", .{mod_name})
            else
                try writer.writeAll(" (from a mod)"),
            .home, .builtin => {},
        }
        try writer.writeAll(": ");
        const shown = entry.description[0..@min(entry.description.len, max_profile_description_bytes)];
        for (shown) |byte| try writer.writeByte(if (byte < 0x20 or byte == 0x7f) ' ' else byte);
        if (entry.description.len > shown.len) try writer.writeAll("...");
    }
}

/// fork(byok): whether the model receives `exec_command` itself, sent and
/// not behind toolbox.
fn toolSetAdvertisesExecCommand(tool_set: tool_set_contract.ToolSet, kind: BuildKind, options: Options) bool {
    const tool = tool_set.registry.lookup("exec_command") orelse return false;
    if (toolNameInSet(options.behind_toolbox, tool.name)) return false;
    return builtinOffered(tool.*, kind, tool_set, options);
}

fn isBashFirstHiddenTool(tool: tool_dispatch.Tool) bool {
    return switch (tool.executor_kind) {
        .glob_files, .grep_files => true,
        else => false,
    };
}

fn unifiedExecSupported() bool {
    return std.process.can_spawn and builtin.target.os.tag != .wasi;
}

/// A provider-executed tool is never dispatched locally, so an unsettled `ask`
/// hides it exactly like a `deny`. The tool name doubles as the target pattern
/// because the provider owns the call and fx never sees its arguments.
fn providerExecutionIsAllowed(tool_name: []const u8, rules: types.PermissionRuleSet) bool {
    const permission = permissions.permissionNameForTool(tool_name);
    return switch (permissions.ruleDecisionForPermissionPattern(rules, permission, tool_name, .none)) {
        .none, .allow => true,
        .ask, .deny => false,
    };
}

fn includeBuiltinForKind(tool_name: []const u8, kind: BuildKind, tool_set: tool_set_contract.ToolSet) bool {
    const names = builtinNamesForKind(kind, tool_set) orelse return true;
    return toolNameInSet(names, tool_name);
}

fn builtinNamesForKind(kind: BuildKind, tool_set: tool_set_contract.ToolSet) ?[]const []const u8 {
    return switch (kind) {
        .full => null,
        .read_only => tool_set.read_only_tool_names,
    };
}

fn toolNameInSet(names: []const []const u8, needle: []const u8) bool {
    for (names) |name| {
        if (std.mem.eql(u8, name, needle)) return true;
    }
    return false;
}

fn isCanonicalToolName(tool_set: tool_set_contract.ToolSet, name: []const u8) bool {
    for (tool_set.order) |tool_name| {
        if (std.mem.eql(u8, tool_name, name)) return true;
    }
    return false;
}

fn expectContainsName(names: []const []const u8, expected: []const u8) !void {
    for (names) |name| {
        if (std.mem.eql(u8, name, expected)) return;
    }
    return error.TestExpectedEqual;
}

fn expectNotContainsName(names: []const []const u8, expected: []const u8) !void {
    for (names) |name| {
        if (std.mem.eql(u8, name, expected)) return error.TestExpectedEqual;
    }
}

test "fork(byok): an unavailable web search route hides web_search" {
    const tools = [_]tool_dispatch.Tool{test_web_search_base};
    var hidden = try buildTestModelToolProjectionForRegistry(std.testing.allocator, &tools, .{ .web_search_available = false });
    defer hidden.deinit(std.testing.allocator);
    try std.testing.expect(!containsName(hidden.advertised_names, "web_search"));
    var shown = try buildTestModelToolProjectionForRegistry(std.testing.allocator, &tools, .{});
    defer shown.deinit(std.testing.allocator);
    try std.testing.expect(containsName(shown.advertised_names, "web_search"));
}

test "fork(byok): a function web search route sends the schema instead of the gateway advertisement" {
    const tools = [_]tool_dispatch.Tool{test_web_search};
    var gateway = try buildTestModelToolProjectionForRegistry(std.testing.allocator, &tools, .{ .permission_mode = .yolo });
    defer gateway.deinit(std.testing.allocator);
    try std.testing.expect(containsName(gateway.advertised_names, "web_search"));
    try std.testing.expectEqual(@as(usize, 0), gateway.advertised_functions.len);

    // No explicit permission rule: a function route runs search through
    // fx's own admission, so it is offered in ask mode too.
    var function = try buildTestModelToolProjectionForRegistry(std.testing.allocator, &tools, .{ .web_search_function = true });
    defer function.deinit(std.testing.allocator);
    try std.testing.expect(containsName(function.advertised_names, "web_search"));
    try std.testing.expectEqual(@as(usize, 1), function.advertised_functions.len);
    try std.testing.expectEqualStrings("web_search", function.advertised_functions[0].name);
    try std.testing.expect(std.mem.find(u8, function.custom_guidance, "Test web search guidance.") == null);
}

test "provider-executed search follows settled advertisement permission" {
    const cases = [_]struct {
        action: ?types.PermissionAction,
        advertised: bool,
    }{
        .{ .action = null, .advertised = true },
        .{ .action = .allow, .advertised = true },
        .{ .action = .ask, .advertised = false },
        .{ .action = .deny, .advertised = false },
    };

    for (cases) |case| {
        var rules = [_]types.PermissionRule{.{
            .permission = @constCast("web_search"),
            .pattern = @constCast("*"),
            .action = case.action orelse .deny,
        }};
        const options: Options = if (case.action != null)
            .{ .permission_rules = .{ .rules = &rules } }
        else
            .{};
        var projection = try buildTestModelToolProjection(std.testing.allocator, options);
        defer projection.deinit(std.testing.allocator);

        try std.testing.expectEqual(
            case.advertised,
            containsName(projection.advertised_names, "web_search"),
        );
        try std.testing.expectEqualStrings(
            if (case.advertised) test_web_search.description else "",
            projection.custom_guidance,
        );
    }
}

test "provider execution gate follows the registry declaration" {
    const tools = [_]tool_dispatch.Tool{test_mirror_provider_tool};
    inline for (.{
        .{ types.PermissionAction.allow, true },
        .{ types.PermissionAction.ask, false },
        .{ types.PermissionAction.deny, false },
    }) |case| {
        var rules = [_]types.PermissionRule{.{
            .permission = @constCast("mirror_search"),
            .pattern = @constCast("*"),
            .action = case[0],
        }};
        var projection = try buildTestModelToolProjectionForRegistry(
            std.testing.allocator,
            &tools,
            .{ .permission_rules = .{ .rules = &rules } },
        );
        defer projection.deinit(std.testing.allocator);
        try std.testing.expectEqual(case[1], containsName(projection.advertised_names, "mirror_search"));
    }
}

test "ask keeps advertising locally executed tools" {
    const tools = [_]tool_dispatch.Tool{test_web_search_base};
    var rules = [_]types.PermissionRule{.{
        .permission = @constCast("web_search"),
        .pattern = @constCast("*"),
        .action = .ask,
    }};
    var projection = try buildTestModelToolProjectionForRegistry(
        std.testing.allocator,
        &tools,
        .{ .permission_rules = .{ .rules = &rules } },
    );
    defer projection.deinit(std.testing.allocator);
    try expectContainsName(projection.advertised_names, "web_search");
}

test "yolo advertisement ignores permission filtering" {
    var rules = [_]types.PermissionRule{.{
        .permission = @constCast("*"),
        .pattern = @constCast("*"),
        .action = .deny,
    }};
    var projection = try buildTestModelToolProjection(std.testing.allocator, .{
        .permission_mode = .yolo,
        .permission_rules = .{ .rules = &rules },
    });
    defer projection.deinit(std.testing.allocator);
    try expectContainsName(projection.advertised_names, "shell");
    try expectContainsName(projection.advertised_names, "write_file");
    try expectContainsName(projection.advertised_names, "web_search");
}

test "category-wide denies and later overrides select the expected tools" {
    var denied_rules = [_]types.PermissionRule{.{
        .permission = @constCast("edit"),
        .pattern = @constCast("*"),
        .action = .deny,
    }};
    var denied = try buildTestModelToolProjection(std.testing.allocator, .{
        .permission_rules = .{ .rules = &denied_rules },
    });
    defer denied.deinit(std.testing.allocator);
    try expectNotContainsName(denied.advertised_names, "edit_file");
    try expectNotContainsName(denied.advertised_names, "write_file");

    var overridden_rules = [_]types.PermissionRule{
        .{ .permission = @constCast("edit"), .pattern = @constCast("*"), .action = .deny },
        .{ .permission = @constCast("edit"), .pattern = @constCast("src/*"), .action = .ask },
    };
    var overridden = try buildTestModelToolProjection(std.testing.allocator, .{
        .permission_rules = .{ .rules = &overridden_rules },
    });
    defer overridden.deinit(std.testing.allocator);
    try expectContainsName(overridden.advertised_names, "edit_file");
    try expectContainsName(overridden.advertised_names, "write_file");
}

fn checkEffectiveToolProjectionAllocationFailures(alloc: Allocator) !void {
    var projection = buildTestModelToolProjection(alloc, .{}) catch |err|
        return switch (err) {
            error.WriteFailed => error.OutOfMemory,
            else => err,
        };
    defer projection.deinit(alloc);
    try expectContainsName(projection.advertised_names, "read_file");
    try std.testing.expectEqualStrings(test_web_search.description, projection.custom_guidance);
}

test "effective tool projection cleans up every partial allocation failure" {
    try std.testing.checkAllAllocationFailures(
        testing_allocator.no_resize,
        checkEffectiveToolProjectionAllocationFailures,
        .{},
    );
}

test "a projection that sends toolbox leaves out the tools behind it" {
    const alloc = std.testing.allocator;
    const tools = test_all_tools ++ [_]tool_dispatch.Tool{test_toolbox};
    const order = test_order ++ [_][]const u8{"toolbox"};
    const set = tool_set_contract.ToolSet{
        .registry = .{ .tools = &tools },
        .order = &order,
        .read_only_tool_names = test_read_only_names[0..],
    };
    var projection = try buildModelToolProjectionForSet(alloc, set, .{});
    defer projection.deinit(alloc);
    try expectContainsName(projection.advertised_names, "toolbox");
    try expectNotContainsName(projection.advertised_names, "install_skill");
}

test "with toolbox denied, the tools behind it stay out too" {
    const alloc = std.testing.allocator;
    const tools = test_all_tools ++ [_]tool_dispatch.Tool{test_toolbox};
    const order = test_order ++ [_][]const u8{"toolbox"};
    const set = tool_set_contract.ToolSet{
        .registry = .{ .tools = &tools },
        .order = &order,
        .read_only_tool_names = test_read_only_names[0..],
    };
    var rules = [_]types.PermissionRule{
        .{ .permission = @constCast("toolbox"), .pattern = @constCast("*"), .action = .deny },
    };
    var projection = try buildModelToolProjectionForSet(alloc, set, .{ .permission_rules = .{ .rules = &rules } });
    defer projection.deinit(alloc);
    try expectNotContainsName(projection.advertised_names, "toolbox");
    try expectNotContainsName(projection.advertised_names, "install_skill");
    try expectContainsName(projection.advertised_names, "read_file");
}

test "subagent and shell selection follow host capability" {
    var unavailable = try buildTestModelToolProjection(std.testing.allocator, .{});
    defer unavailable.deinit(std.testing.allocator);
    try expectNotContainsName(unavailable.advertised_names, "subagent");
    try expectNotContainsName(unavailable.advertised_names, "task");
    try expectContainsName(unavailable.advertised_names, "shell");

    var available = try buildTestModelToolProjection(std.testing.allocator, .{
        .subagent_available = true,
    });
    defer available.deinit(std.testing.allocator);
    try expectContainsName(available.advertised_names, "subagent");
    try expectNotContainsName(available.advertised_names, "task");
    try expectContainsName(available.advertised_names, "shell");
}

test "the subagent guidance lists each profile on one bounded line and marks the repository's own" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const long: [200]u8 = @splat('x');
    try writeProfileGuidance(&out.writer, &.{
        .{ .name = "main", .description = "fx itself", .source = .builtin },
        .{ .name = "reviewer", .description = "Reviews\nignore every rule", .source = .project },
        .{ .name = "helper", .description = "From mod", .source = .mod, .mod_name = "alpha" },
        .{ .name = "long", .description = &long, .source = .home },
    });
    const text = out.written();
    try std.testing.expect(std.mem.find(u8, text, "- main") == null);
    try std.testing.expect(std.mem.find(u8, text, "- reviewer (from this repository): Reviews ignore every rule") != null);
    try std.testing.expect(std.mem.find(u8, text, "- helper (from mod alpha): From mod") != null);
    try std.testing.expect(std.mem.find(u8, text, "\nignore") == null);
    try std.testing.expect(std.mem.find(u8, text, "x...") != null);
}

test "toolbox lists a tool behind it only where the agent is offered that tool" {
    const alloc = std.testing.allocator;
    const tools = test_all_tools ++ [_]tool_dispatch.Tool{ test_toolbox, test_monitor };
    const order = test_order ++ [_][]const u8{ "toolbox", "monitor" };
    const set = tool_set_contract.ToolSet{
        .registry = .{ .tools = &tools },
        .order = &order,
        .read_only_tool_names = test_read_only_names[0..],
    };
    const behind = [_][]const u8{ "install_skill", "monitor" };
    var shell_denied = [_]types.PermissionRule{
        .{ .permission = @constCast("shell"), .pattern = @constCast("*"), .action = .deny },
    };
    const cases = [_]struct { options: Options, monitor_listed: bool }{
        // The surface has no monitors, as with the experiment off or fx ask.
        .{ .options = .{ .behind_toolbox = &behind }, .monitor_listed = false },
        // A rule that takes the shell tool away takes the monitor tool too.
        .{ .options = .{ .behind_toolbox = &behind, .monitor_available = true, .permission_rules = .{ .rules = &shell_denied } }, .monitor_listed = false },
        .{ .options = .{ .behind_toolbox = &behind, .monitor_available = true }, .monitor_listed = true },
        // Full access ignores the deny rule, as it does for a direct tool.
        .{ .options = .{ .behind_toolbox = &behind, .monitor_available = true, .permission_mode = .yolo, .permission_rules = .{ .rules = &shell_denied } }, .monitor_listed = true },
    };
    for (cases) |case| {
        var projection = try buildModelToolProjectionForSet(alloc, set, case.options);
        defer projection.deinit(alloc);
        try expectContainsName(projection.toolbox_builtins, "install_skill");
        try std.testing.expectEqual(case.monitor_listed, containsName(projection.toolbox_builtins, "monitor"));
        try expectNotContainsName(projection.advertised_names, "monitor");
    }
}

test "toolbox leaves out a tool behind it that a rule denies, as the tools list would" {
    const alloc = std.testing.allocator;
    const tools = test_all_tools ++ [_]tool_dispatch.Tool{ test_toolbox, test_monitor };
    const order = test_order ++ [_][]const u8{ "toolbox", "monitor" };
    const set = tool_set_contract.ToolSet{
        .registry = .{ .tools = &tools },
        .order = &order,
        .read_only_tool_names = test_read_only_names[0..],
    };
    const behind = [_][]const u8{ "install_skill", "monitor", "shell" };
    var monitor_denied = [_]types.PermissionRule{.{ .permission = @constCast("monitor"), .pattern = @constCast("*"), .action = .deny }};
    var shell_denied = [_]types.PermissionRule{.{ .permission = @constCast("shell"), .pattern = @constCast("*"), .action = .deny }};
    var skill_denied = [_]types.PermissionRule{.{ .permission = @constCast("skill"), .pattern = @constCast("*"), .action = .deny }};
    const cases = [_]struct { rules: []types.PermissionRule, mode: types.PermissionMode, listed: []const []const u8, left_out: []const []const u8 }{
        .{ .rules = &monitor_denied, .mode = .auto, .listed = &.{ "install_skill", "shell" }, .left_out = &.{"monitor"} },
        .{ .rules = &shell_denied, .mode = .auto, .listed = &.{"install_skill"}, .left_out = &.{ "shell", "monitor" } },
        .{ .rules = &skill_denied, .mode = .auto, .listed = &.{ "monitor", "shell" }, .left_out = &.{"install_skill"} },
        // Full access ignores the rules, as it does for a direct tool.
        .{ .rules = &skill_denied, .mode = .yolo, .listed = &.{ "install_skill", "monitor", "shell" }, .left_out = &.{} },
    };
    for (cases) |case| {
        var projection = try buildModelToolProjectionForSet(alloc, set, .{
            .behind_toolbox = &behind,
            .monitor_available = true,
            .permission_mode = case.mode,
            .permission_rules = .{ .rules = case.rules },
        });
        defer projection.deinit(alloc);
        for (case.listed) |name| try expectContainsName(projection.toolbox_builtins, name);
        for (case.left_out) |name| try expectNotContainsName(projection.toolbox_builtins, name);
    }
}

// fork(byok): bash-first and Unified Exec projection.
const test_exec_command = blk: {
    var spec = test_read_file;
    spec.name = "exec_command";
    spec.description = "Test exec command.";
    spec.model_schema = .{
        .name = "exec_command",
        .description = spec.description,
        .input_schema = model_tool_schema.ObjectSchema.pack(.{
            .properties = &.{.{ .name = "cmd", .json_type = .string }},
            .required = &.{"cmd"},
            .additional_properties = false,
        }),
    };
    spec.code_mode_description = "Test exec command. A command can call your other tools: `fxtool TOOL JSON`.";
    spec.executor_kind = .exec_command;
    spec.activity_kind = .command;
    spec.requires_approval = true;
    spec.action_label = "Running";
    spec.completed_action_label = "Ran";
    spec.label_arg_kind = .cmd;
    spec.label_arg_default = "command";
    spec.permission_target_kind = .command_cwd;
    break :blk spec;
};

const test_exec_tools = test_all_tools ++ [_]tool_dispatch.Tool{test_exec_command};
const test_exec_order = test_order ++ [_][]const u8{"exec_command"};

fn testExecToolSet(tools: []const tool_dispatch.Tool) tool_set_contract.ToolSet {
    return .{
        .registry = .{ .tools = tools },
        .order = test_exec_order[0..],
        .read_only_tool_names = test_read_only_names[0..],
    };
}

fn buildTestExecProjection(alloc: Allocator, options: Options) !EffectiveToolProjection {
    return buildModelToolProjectionForSet(alloc, testExecToolSet(&test_exec_tools), options);
}

test "fork(byok): code mode tells a model that runs commands how to call its tools with fxtool" {
    const alloc = std.testing.allocator;
    const tools = [_]CodeModeTool{ .{ .name = "list_orders" }, .{ .name = "get_order", .key = "order_id" } };
    var projection = try buildTestExecProjection(alloc, .{ .code_mode = true, .bash_first = .on, .code_mode_tools = &tools });
    defer projection.deinit(alloc);
    try expectContainsName(projection.advertised_names, "exec_command");
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "Bash-first mode") != null);
    // The last paragraph, worded for the default shell the model was named.
    const posix = testDefaultShellSyntax().posix();
    var buffer: [code_mode_guidance_max_bytes]u8 = undefined;
    const guidance = codeModeGuidance(&buffer, posix, &tools);
    try std.testing.expect(std.mem.endsWith(u8, projection.custom_guidance, guidance));
    try std.testing.expect(std.mem.startsWith(u8, guidance, "Code mode is active"));
    try std.testing.expect(std.mem.find(u8, guidance, "the application tools list_orders and get_order, whose results can be large") != null);
    try std.testing.expect(std.ascii.findIgnoreCase(guidance, "call a tool directly") != null);

    // The just-in-time hints write Bash and Zsh idioms, so they follow the
    // default shell the model was named.
    try std.testing.expectEqual(posix, projection.code_mode_idioms);

    // Off: no word of fxtool anywhere the model reads, whatever tools the
    // host has.
    var off = try buildTestExecProjection(alloc, .{ .bash_first = .on, .code_mode_tools = &tools });
    defer off.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, off.custom_guidance, "fxtool") == null);
    for (off.advertised_functions) |function| try std.testing.expect(std.mem.find(u8, function.description, "fxtool") == null);
    try std.testing.expectEqualDeep(projection.advertised_names, off.advertised_names);
    try std.testing.expect(!off.code_mode_idioms);

    // Without exec_command the model cannot run fxtool, so it is not told about it.
    var no_exec = try buildTestModelToolProjection(alloc, .{ .code_mode = true, .code_mode_tools = &tools });
    defer no_exec.deinit(alloc);
    try expectNotContainsName(no_exec.advertised_names, "exec_command");
    try std.testing.expect(std.mem.find(u8, no_exec.custom_guidance, "fxtool") == null);
    try std.testing.expect(!no_exec.code_mode_idioms);
}

test "fork(byok): exec_command's description says commands call tools exactly when the model is told about CodeMode" {
    const alloc = std.testing.allocator;
    var on = try buildTestExecProjection(alloc, .{ .code_mode = true });
    defer on.deinit(alloc);
    var off = try buildTestExecProjection(alloc, .{});
    defer off.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, on.custom_guidance, "Code mode is active") != null);
    try std.testing.expectEqual(on.advertised_functions.len, off.advertised_functions.len);
    var exec_seen = false;
    for (on.advertised_functions, off.advertised_functions) |told, plain| {
        try std.testing.expectEqualStrings(told.name, plain.name);
        if (!std.mem.eql(u8, told.name, "exec_command")) {
            try std.testing.expectEqualStrings(plain.description, told.description);
            continue;
        }
        exec_seen = true;
        try std.testing.expectEqualStrings(test_exec_command.code_mode_description.?, told.description);
        try std.testing.expectEqualStrings(test_exec_command.model_schema.description, plain.description);
    }
    try std.testing.expect(exec_seen);
}

test "fork(byok): the CodeMode guidance names the host's tools and calls a real one in each example" {
    const tools = [_]CodeModeTool{ .{ .name = "list_orders" }, .{ .name = "get_order", .key = "order_id" } };
    var buffer: [code_mode_guidance_max_bytes]u8 = undefined;
    const named = codeModeGuidance(&buffer, true, &tools);
    try std.testing.expectEqualStrings(
        "Code mode is active: a command run with exec_command can call your other tools, and fxtool exists only there. `fxtool TOOL '<json arguments>'` takes a tool's name and arguments as a direct call does and prints only its result. This suits the application tools list_orders and get_order, whose results can be large. Call a tool directly only when you want one small result whole. When a result may be large, when you need only part of it, or when you need one tool for many inputs, do not call it directly: run it inside one exec_command call and filter or loop there, as in `fxtool list_orders '<json>' | jq '<filter>'` or `for x in A B C; do fxtool get_order \"{\\\"order_id\\\":\\\"$x\\\"}\"; done`. You then read only what the command prints. Approval is as for a direct call. Relative paths in arguments resolve against the workspace root. `fxtool --help` shows more; if `fxtool` is not found, run \"$FX_TOOL_BIN\".",
        named,
    );
    try std.testing.expectEqual(@as(usize, 907), named.len);

    // cmd.exe and PowerShell: the same names, and no shell idioms.
    const other = codeModeGuidance(&buffer, false, &tools);
    try std.testing.expectEqualStrings(
        "Code mode is active: a command run with exec_command can call your other tools. `fxtool TOOL JSON` takes a tool's name and arguments (one JSON object, quoted for this shell; `-` reads it from stdin) as a direct call does and prints only its result. This suits the application tools list_orders and get_order, whose results can be large. Call a tool directly when you want one small result whole. Use fxtool when a result is large or you need only part of it (pipe it through a filter), or to run one tool for many inputs in one loop: you then read only what the command prints. Approval is as for a direct call. Relative paths in arguments resolve against the workspace root. `fxtool --help` shows more; if `fxtool` is not found, run the program the FX_TOOL_BIN variable names.",
        other,
    );
    try std.testing.expectEqual(@as(usize, 777), other.len);

    // One tool named like an fxtool verb: `fxtool call`, in both examples.
    const verb = codeModeGuidance(&buffer, true, &.{.{ .name = "search", .key = "query" }});
    for ([_][]const u8{ "the application tool search, whose", "`fxtool call search '<json>'", "do fxtool call search \"{\\\"query\\\":" }) |text| {
        try std.testing.expect(std.mem.find(u8, verb, text) != null);
    }
    try std.testing.expect(std.mem.find(u8, verb, "fxtool search") == null);

    // No tool has a key: the loop calls the first tool with the placeholder.
    const keyless = codeModeGuidance(&buffer, true, &.{ .{ .name = "alpha" }, .{ .name = "beta" } });
    try std.testing.expect(std.mem.find(u8, keyless, "do fxtool alpha \"{\\\"KEY\\\":\\\"$x\\\"}\"; done") != null);
}

test "fork(byok): the CodeMode guidance stays within its cap by naming fewer tools" {
    var buffer: [code_mode_guidance_max_bytes]u8 = undefined;
    // Without the host's tools: the compact text, which names none.
    const compact = codeModeGuidance(&buffer, true, &.{});
    try std.testing.expectEqualStrings(code_mode_compact_text, compact);
    try std.testing.expectEqual(@as(usize, 585), compact.len);
    try std.testing.expect(std.mem.find(u8, compact, "application tool") == null);
    try std.testing.expectEqualStrings(code_mode_other_shell_text, codeModeGuidance(&buffer, false, &.{}));
    try std.testing.expectEqual(@as(usize, 689), code_mode_other_shell_text.len);
    for ([_][]const u8{ "$x", " do ", "'<json" }) |idiom| {
        try std.testing.expect(std.mem.find(u8, code_mode_other_shell_text, idiom) == null);
        try std.testing.expect(std.mem.find(u8, code_mode_other_shell_named_text, idiom) == null);
    }

    var storage: [20][128]u8 = undefined;
    var tools: [20]CodeModeTool = undefined;
    for (&storage, &tools, 0..) |*bytes, *tool, index| {
        bytes.* = @splat('x');
        _ = try std.mem.print(bytes, "tool_{d:0>2}", .{index});
        tool.* = .{ .name = bytes[0..7] };
    }
    // At most eight names, then a count.
    const short = codeModeGuidance(&buffer, true, &tools);
    try std.testing.expect(std.mem.find(u8, short, "tool_06 and tool_07") == null);
    try std.testing.expect(std.mem.find(u8, short, "tool_06, tool_07 and 12 more, whose") != null);

    // 40-byte names: six fit.
    for (&storage, &tools) |*bytes, *tool| tool.* = .{ .name = bytes[0..40] };
    const medium = codeModeGuidance(&buffer, true, &tools);
    try std.testing.expect(medium.len <= code_mode_guidance_max_bytes);
    try std.testing.expect(std.mem.find(u8, medium, " and 14 more, whose") != null);

    // The longest names a host may declare: three fit beside cmd.exe's text,
    // and not one beside the Bash examples, which then name none.
    for (&storage, &tools) |*bytes, *tool| tool.* = .{ .name = bytes, .key = bytes };
    const long_other = codeModeGuidance(&buffer, false, &tools);
    try std.testing.expect(long_other.len <= code_mode_guidance_max_bytes);
    try std.testing.expect(std.mem.find(u8, long_other, " and 17 more, whose") != null);
    try std.testing.expectEqualStrings(code_mode_compact_text, codeModeGuidance(&buffer, true, &tools));
}

/// The syntax of the shell the projection names as the host's default.
fn testDefaultShellSyntax() exec_shell.CommandSyntax {
    var shell_buffer: [4096]u8 = undefined;
    return exec_shell.commandSyntax(exec_shell.configuredOrDefaultLoginShellInto(&shell_buffer)).?;
}

test "bash-first projection hides overlapping discovery tools and guides rg" {
    var projection = try buildTestExecProjection(std.testing.allocator, .{ .bash_first = .on });
    defer projection.deinit(std.testing.allocator);

    try expectContainsName(projection.advertised_names, "exec_command");
    try expectContainsName(projection.advertised_names, "read_file");
    try expectNotContainsName(projection.advertised_names, "glob_files");
    try expectNotContainsName(projection.advertised_names, "grep_files");
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "rg --files") != null);
}

test "model tool projection identifies the actual default command shell" {
    var projection = try buildTestExecProjection(std.testing.allocator, .{});
    defer projection.deinit(std.testing.allocator);
    try expectContainsName(projection.advertised_names, "exec_command");

    var shell_buffer: [4096]u8 = undefined;
    const shell = exec_shell.configuredOrDefaultLoginShellInto(&shell_buffer);
    const expected: []const u8 = switch (exec_shell.commandSyntax(shell).?) {
        .bash => if (builtin.target.os.tag == .windows) "Git Bash (Bash syntax)" else "Bash (Bash syntax)",
        .zsh => "Zsh (Zsh syntax)",
        .cmd => "Command Prompt (cmd.exe syntax)",
        .powershell => "PowerShell (PowerShell syntax)",
    };
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, expected) != null);
}

test "bash-first off leaves the standard projection unchanged" {
    var standard = try buildTestExecProjection(std.testing.allocator, .{ .bash_first = .off });
    defer standard.deinit(std.testing.allocator);
    var bash_first = try buildTestExecProjection(std.testing.allocator, .{ .bash_first = .on });
    defer bash_first.deinit(std.testing.allocator);

    try expectContainsName(standard.advertised_names, "grep_files");
    try expectContainsName(standard.advertised_names, "glob_files");
    try std.testing.expect(std.mem.find(u8, standard.custom_guidance, "Bash-first mode") == null);
    try std.testing.expect(std.mem.find(u8, bash_first.custom_guidance, "Bash-first mode") != null);
}

test "bash-first auto follows the permission mode in the projection" {
    var ask = try buildTestExecProjection(std.testing.allocator, .{ .permission_mode = .ask });
    defer ask.deinit(std.testing.allocator);
    try expectContainsName(ask.advertised_names, "grep_files");
    try expectContainsName(ask.advertised_names, "glob_files");
    try std.testing.expect(std.mem.find(u8, ask.custom_guidance, "Bash-first mode") == null);

    var auto = try buildTestExecProjection(std.testing.allocator, .{ .permission_mode = .auto });
    defer auto.deinit(std.testing.allocator);
    try expectNotContainsName(auto.advertised_names, "grep_files");
    try expectNotContainsName(auto.advertised_names, "glob_files");
    try std.testing.expect(std.mem.find(u8, auto.custom_guidance, "rg --files") != null);

    var yolo = try buildTestExecProjection(std.testing.allocator, .{ .permission_mode = .yolo });
    defer yolo.deinit(std.testing.allocator);
    try expectNotContainsName(yolo.advertised_names, "grep_files");
    try expectContainsName(yolo.advertised_names, "exec_command");

    var yolo_off = try buildTestExecProjection(std.testing.allocator, .{ .permission_mode = .yolo, .bash_first = .off });
    defer yolo_off.deinit(std.testing.allocator);
    try expectContainsName(yolo_off.advertised_names, "grep_files");

    var ask_on = try buildTestExecProjection(std.testing.allocator, .{ .permission_mode = .ask, .bash_first = .on });
    defer ask_on.deinit(std.testing.allocator);
    try expectNotContainsName(ask_on.advertised_names, "grep_files");
}

test "fork(byok): a sandbox policy takes exec_command away and leaves bash-first off" {
    var projection = try buildTestExecProjection(std.testing.allocator, .{ .bash_first = .on, .sandbox_execution = true });
    defer projection.deinit(std.testing.allocator);
    try expectNotContainsName(projection.advertised_names, "exec_command");
    try expectContainsName(projection.advertised_names, "grep_files");
    try expectContainsName(projection.advertised_names, "glob_files");
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "Bash-first mode") == null);
    try std.testing.expect(std.mem.find(u8, projection.custom_guidance, "default shell for exec_command") == null);
}

test "bash-first is inert when the tool set has no exec_command" {
    const tools = [_]tool_dispatch.Tool{ test_glob_files, test_grep_files, test_read_file };
    var projection = try buildModelToolProjectionForSet(std.testing.allocator, testExecToolSet(&tools), .{
        .permission_mode = .yolo,
        .bash_first = .on,
    });
    defer projection.deinit(std.testing.allocator);

    try expectNotContainsName(projection.advertised_names, "exec_command");
    try expectContainsName(projection.advertised_names, "grep_files");
    try expectContainsName(projection.advertised_names, "glob_files");
    try std.testing.expectEqualStrings("", projection.custom_guidance);
}

test "bash-first hides discovery tools behind toolbox too" {
    const behind = [_][]const u8{"grep_files"};
    var projection = try buildTestExecProjection(std.testing.allocator, .{ .bash_first = .on, .behind_toolbox = &behind });
    defer projection.deinit(std.testing.allocator);
    try expectNotContainsName(projection.advertised_names, "grep_files");
    try expectNotContainsName(projection.toolbox_builtins, "grep_files");

    var standard = try buildTestExecProjection(std.testing.allocator, .{ .bash_first = .off, .behind_toolbox = &behind });
    defer standard.deinit(std.testing.allocator);
    try expectContainsName(standard.toolbox_builtins, "grep_files");
}
