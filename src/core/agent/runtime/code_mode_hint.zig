//! fork(byok): CodeMode's just-in-time hints (`docs/fork-port/code-mode.md`).
//! The standing guidance tells a model once that a command can call its tools
//! with `fxtool`. A hint repeats the command where it pays: on the result of
//! a direct call that was too large to read whole, and on the result that
//! makes a third step of direct calls to one tool.
//!
//! The surface that owns the turn names the tools whose results may carry a
//! hint (`Config.code_mode_hint_tools`): only tools a command may call again
//! without asking anyone, and only where the model was shown the Bash and Zsh
//! idioms the hints use. This file decides and words the hint, and keeps the
//! turn's count of steps. It does no I/O and reads no clock.
const std = @import("std");
const capability = @import("../../tool_bridge/tool_bridge.zig").capability;

const Allocator = std.mem.Allocator;

/// Steps of one turn with a direct call of one tool before its result says
/// how to loop in a command.
pub const repeat_hint_after_steps: u32 = 3;
/// The tools whose steps a turn counts. A tool listed after them still gets
/// the whole-result hint, never the loop hint.
pub const max_tracked_tools: usize = 16;
/// The longest hint, with the longest tool name a host may declare.
pub const hint_max_bytes: usize = 512;

// The hints' words, model-visible, kept here in one place so a live run can
// tune them without touching `decide` or `TurnHints`. `{[name]s}` is the
// tool's name and `{[fxtool]s}` the words that call it (`fxtoolWords`); fx
// inserts nothing else. The arguments stay a placeholder: the model holds
// them in the call above the result, and fx puts no text it did not write
// into a command (R4.4). Both name `exec_command`, since a model otherwise
// tries `fxtool` in a shell of its provider's, where it does not exist.
const whole_result_text =
    "Code mode: to filter or total the whole result without reading it, run the tool inside an exec_command call (fxtool exists only there): `{[fxtool]s} {[name]s} '<same JSON arguments>' | jq '<filter>'`, or pipe it to rg, wc or head. Only what the command prints reaches you.";
const many_steps_text =
    "Code mode: {[name]s} was called directly in " ++ std.fmt.comptimePrint("{d}", .{repeat_hint_after_steps}) ++
    " steps of this turn. To make the remaining calls in one step, loop inside one exec_command call (fxtool exists only there) and print only what you need: `for x in A B C; do {[fxtool]s} {[name]s} \"{{\\\"KEY\\\":\\\"$x\\\"}}\"; done`.";
/// What stands between a result and its hint.
const separator = "\n\n";

pub const Kind = enum {
    /// The result is cut or was refused as too large: run the tool from a
    /// command and filter there.
    whole_result,
    /// The tool was called directly in `repeat_hint_after_steps` steps: loop
    /// over the remaining inputs in one command.
    many_steps,
};

/// One tool result, as the step that appends it knows it.
pub const Result = struct {
    /// The tool that ran.
    tool: []const u8,
    /// The model called the tool itself and fx ran the call.
    direct: bool,
    succeeded: bool,
    /// The model got a preview or a cut result, not the whole result.
    partial: bool,
    /// The host's result was refused as over the turn's limit
    /// (`tool_dispatch.host_result_over_limit_text`).
    over_limit: bool,
    /// The result carries an image, which a command cannot take.
    image: bool,
};

pub const Facts = struct {
    direct: bool,
    succeeded: bool,
    partial: bool,
    over_limit: bool,
    image: bool,
    /// Steps of this turn with a direct call of the tool that succeeded,
    /// this one included.
    steps: u32,
    /// The loop hint was already given for the tool this turn.
    loop_told: bool,
};

pub const Hint = struct {
    kind: Kind,
    tool: []const u8,
};

/// The hint a result earns, if any. A failure earns one only when it is the
/// over-limit refusal, where the tool ran and a command can take what the
/// turn could not. The whole-result hint comes before the loop hint, which
/// stays owed.
pub fn decide(f: Facts) ?Kind {
    if (!f.direct or f.image) return null;
    if (!f.succeeded) return if (f.over_limit) .whole_result else null;
    if (f.partial) return .whole_result;
    if (f.steps >= repeat_hint_after_steps and !f.loop_told) return .many_steps;
    return null;
}

/// One turn's hint state. It owns no memory: `tools` is borrowed from the
/// turn's `Config`, and the counts sit in a fixed array.
pub const TurnHints = struct {
    /// The tools whose direct results may carry a hint, in the surface's order.
    tools: []const []const u8,
    /// The step of the turn that is running; 0 before the first.
    step: u32 = 0,
    seen: [max_tracked_tools]Seen = @splat(.{}),

    const Seen = struct {
        steps: u32 = 0,
        last_step: u32 = 0,
        told: bool = false,
    };

    /// Starts the next step. Calls of one step count once however many they are.
    pub fn beginStep(self: *TurnHints) void {
        self.step +|= 1;
    }

    /// Records `result` and returns the hint it earns. A tool the surface did
    /// not list never earns one.
    pub fn after(self: *TurnHints, result: Result) ?Hint {
        const index = for (self.tools, 0..) |tool, at| {
            if (std.mem.eql(u8, tool, result.tool)) break at;
        } else return null;
        const seen: ?*Seen = if (index < max_tracked_tools) &self.seen[index] else null;
        if (seen) |counted| {
            if (result.direct and result.succeeded and !result.image and counted.last_step != self.step) {
                counted.steps +|= 1;
                counted.last_step = self.step;
            }
        }
        const kind = decide(.{
            .direct = result.direct,
            .succeeded = result.succeeded,
            .partial = result.partial,
            .over_limit = result.over_limit,
            .image = result.image,
            .steps = if (seen) |counted| counted.steps else 0,
            .loop_told = if (seen) |counted| counted.told else false,
        }) orelse return null;
        if (kind == .many_steps) if (seen) |counted| {
            counted.told = true;
        };
        return .{ .kind = kind, .tool = self.tools[index] };
    }
};

/// How a command calls `tool`: a tool named like one of fxtool's verbs runs
/// only through `call`.
fn fxtoolWords(tool: []const u8) []const u8 {
    return if (capability.namedLikeVerb(tool)) "fxtool call" else "fxtool";
}

/// Writes the hint's text.
pub fn write(writer: *std.Io.Writer, hint: Hint) std.Io.Writer.Error!void {
    const words = .{ .fxtool = fxtoolWords(hint.tool), .name = hint.tool };
    switch (hint.kind) {
        .whole_result => try writer.print(whole_result_text, words),
        .many_steps => try writer.print(many_steps_text, words),
    }
}

/// `content`, a blank line, and the hint's text, in `arena`.
pub fn append(arena: Allocator, content: []const u8, hint: Hint) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    // An allocating writer fails only when its allocator does.
    appendTo(&out.writer, content, hint) catch return error.OutOfMemory;
    return out.written();
}

fn appendTo(writer: *std.Io.Writer, content: []const u8, hint: Hint) std.Io.Writer.Error!void {
    try writer.writeAll(content);
    try writer.writeAll(separator);
    try write(writer, hint);
}

const testing = std.testing;

fn testFacts(steps: u32) Facts {
    return .{ .direct = true, .succeeded = true, .partial = false, .over_limit = false, .image = false, .steps = steps, .loop_told = false };
}

fn testResult(tool: []const u8) Result {
    return .{ .tool = tool, .direct = true, .succeeded = true, .partial = false, .over_limit = false, .image = false };
}

fn testText(buffer: []u8, hint: Hint) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    try write(&writer, hint);
    return writer.buffered();
}

test "a hint goes only to a direct result that was too large or that makes a third step" {
    var facts = testFacts(1);
    try testing.expectEqual(@as(?Kind, null), decide(facts));
    facts.steps = 2;
    try testing.expectEqual(@as(?Kind, null), decide(facts));
    facts.steps = repeat_hint_after_steps;
    try testing.expectEqual(@as(?Kind, .many_steps), decide(facts));
    facts.loop_told = true;
    try testing.expectEqual(@as(?Kind, null), decide(facts));

    // A cut result says how to take it whole, before any loop hint.
    var partial = testFacts(repeat_hint_after_steps);
    partial.partial = true;
    try testing.expectEqual(@as(?Kind, .whole_result), decide(partial));

    // A failure earns a hint only as the over-limit refusal: a stored
    // failure's preview is an error to read, not a result to filter.
    var failed = testFacts(repeat_hint_after_steps);
    failed.succeeded = false;
    try testing.expectEqual(@as(?Kind, null), decide(failed));
    failed.partial = true;
    try testing.expectEqual(@as(?Kind, null), decide(failed));
    failed.over_limit = true;
    try testing.expectEqual(@as(?Kind, .whole_result), decide(failed));

    // A command cannot take an image, and a call fx did not run is not direct.
    var image = partial;
    image.image = true;
    try testing.expectEqual(@as(?Kind, null), decide(image));
    var indirect = partial;
    indirect.direct = false;
    indirect.over_limit = true;
    try testing.expectEqual(@as(?Kind, null), decide(indirect));
}

test "a turn counts a tool's steps, not its calls, and gives the loop hint once" {
    const tools = [_][]const u8{ "list_orders", "get_order" };
    var hints: TurnHints = .{ .tools = &tools };

    // A tool the surface did not list never earns a hint.
    hints.beginStep();
    var unlisted = testResult("refund_order");
    unlisted.partial = true;
    try testing.expectEqual(@as(?Hint, null), hints.after(unlisted));

    // Three calls in one step are one step.
    for (0..3) |_| try testing.expectEqual(@as(?Hint, null), hints.after(testResult("get_order")));

    // The third step carries the hint, and no later step repeats it.
    hints.beginStep();
    try testing.expectEqual(@as(?Hint, null), hints.after(testResult("get_order")));
    hints.beginStep();
    const third = hints.after(testResult("get_order")) orelse return error.TestExpectedHint;
    try testing.expectEqual(Kind.many_steps, third.kind);
    try testing.expectEqualStrings("get_order", third.tool);
    try testing.expectEqual(@as(?Hint, null), hints.after(testResult("get_order")));
    hints.beginStep();
    try testing.expectEqual(@as(?Hint, null), hints.after(testResult("get_order")));

    // Each tool has its own count.
    try testing.expectEqual(@as(?Hint, null), hints.after(testResult("list_orders")));
}

test "failed and image results do not count as steps, and a cut result leaves the loop hint owed" {
    const tools = [_][]const u8{"get_order"};
    var hints: TurnHints = .{ .tools = &tools };
    var failed = testResult("get_order");
    failed.succeeded = false;
    var image = testResult("get_order");
    image.image = true;
    for (0..4) |_| {
        hints.beginStep();
        try testing.expectEqual(@as(?Hint, null), hints.after(failed));
        try testing.expectEqual(@as(?Hint, null), hints.after(image));
    }

    hints.beginStep();
    try testing.expectEqual(@as(?Hint, null), hints.after(testResult("get_order")));
    hints.beginStep();
    try testing.expectEqual(@as(?Hint, null), hints.after(testResult("get_order")));
    // The third step's result is cut: it says how to take it whole.
    hints.beginStep();
    var partial = testResult("get_order");
    partial.partial = true;
    try testing.expectEqual(Kind.whole_result, (hints.after(partial) orelse return error.TestExpectedHint).kind);
    // The loop hint comes with the next result that is not cut.
    hints.beginStep();
    try testing.expectEqual(Kind.many_steps, (hints.after(testResult("get_order")) orelse return error.TestExpectedHint).kind);
}

test "a tool listed after the tracked ones gets the whole-result hint and never the loop hint" {
    var names: [max_tracked_tools + 1][]const u8 = undefined;
    var storage: [max_tracked_tools + 1][8]u8 = undefined;
    for (&names, &storage, 0..) |*name, *bytes, index| name.* = try std.mem.print(bytes, "tool_{d}", .{index});
    var hints: TurnHints = .{ .tools = &names };
    const last = names[max_tracked_tools];
    for (0..repeat_hint_after_steps + 2) |_| {
        hints.beginStep();
        try testing.expectEqual(@as(?Hint, null), hints.after(testResult(last)));
    }
    var partial = testResult(last);
    partial.partial = true;
    try testing.expectEqual(Kind.whole_result, (hints.after(partial) orelse return error.TestExpectedHint).kind);

    // The last tracked tool still counts.
    const tracked = names[max_tracked_tools - 1];
    for (0..repeat_hint_after_steps - 1) |_| {
        hints.beginStep();
        try testing.expectEqual(@as(?Hint, null), hints.after(testResult(tracked)));
    }
    hints.beginStep();
    try testing.expectEqual(Kind.many_steps, (hints.after(testResult(tracked)) orelse return error.TestExpectedHint).kind);
}

test "the hints name exec_command and write the fxtool call for the tool" {
    var buffer: [hint_max_bytes]u8 = undefined;
    const whole = try testText(&buffer, .{ .kind = .whole_result, .tool = "list_orders" });
    try testing.expectEqualStrings(
        "Code mode: to filter or total the whole result without reading it, run the tool inside an exec_command call (fxtool exists only there): `fxtool list_orders '<same JSON arguments>' | jq '<filter>'`, or pipe it to rg, wc or head. Only what the command prints reaches you.",
        whole,
    );
    try testing.expectEqual(@as(usize, 269), whole.len);

    const many = try testText(&buffer, .{ .kind = .many_steps, .tool = "get_order" });
    try testing.expectEqualStrings(
        "Code mode: get_order was called directly in 3 steps of this turn. To make the remaining calls in one step, loop inside one exec_command call (fxtool exists only there) and print only what you need: `for x in A B C; do fxtool get_order \"{\\\"KEY\\\":\\\"$x\\\"}\"; done`.",
        many,
    );
    try testing.expectEqual(@as(usize, 261), many.len);

    // A tool named like one of fxtool's verbs runs only through `call`.
    for ([_]Kind{ .whole_result, .many_steps }) |kind| {
        const verb = try testText(&buffer, .{ .kind = kind, .tool = "search" });
        try testing.expect(std.mem.find(u8, verb, "`fxtool call search '") != null or std.mem.find(u8, verb, "do fxtool call search \"") != null);
        try testing.expect(std.mem.find(u8, verb, "fxtool search") == null);
    }
}

test "a hint for the longest host tool name stays within hint_max_bytes" {
    const longest: [@import("../../tooling/host_tool_runtime.zig").max_name_bytes]u8 = @splat('n');
    var buffer: [hint_max_bytes]u8 = undefined;
    const whole = try testText(&buffer, .{ .kind = .whole_result, .tool = &longest });
    try testing.expectEqual(@as(usize, 386), whole.len);
    const many = try testText(&buffer, .{ .kind = .many_steps, .tool = &longest });
    try testing.expectEqual(@as(usize, 499), many.len);
}

test "append keeps the result and adds the hint after a blank line" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const hint: Hint = .{ .kind = .whole_result, .tool = "list_orders" };
    var buffer: [hint_max_bytes]u8 = undefined;
    const text = try testText(&buffer, hint);
    const appended = try append(arena_state.allocator(), "the result", hint);
    try testing.expect(std.mem.startsWith(u8, appended, "the result\n\nCode mode: "));
    try testing.expectEqualStrings(text, appended["the result".len + separator.len ..]);
}
