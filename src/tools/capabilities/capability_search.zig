const std = @import("std");
const fmt_rt = @import("../../core/shared/fmt_rt.zig");
const io_mod = @import("../../core/shared/io.zig");
const text_utils = @import("../../core/shared/text_utils.zig");
const testing_allocator = @import("../../core/shared/testing_allocator.zig");
const result_store = @import("../../core/session/result_store.zig");
const capability_retrieval = @import("../../core/tooling/capability_retrieval.zig");
const lexical_relevance = @import("../../core/shared/lexical_relevance.zig");
const tool_dispatch = @import("../../core/tooling/tool_dispatch.zig");
const tool_result_limits = @import("../../core/tooling/tool_result_limits.zig");
const skill_search = @import("../skills/skill_search.zig");

const Allocator = std.mem.Allocator;
/// Searches skills for `request`, as toolbox search answers.
pub fn search(
    ctx: tool_dispatch.DispatchContext,
    request: capability_retrieval.Request,
) tool_dispatch.DispatchError!tool_dispatch.ToolResult {
    const output_cap = @min(
        ctx.max_tool_result_bytes,
        result_store.large_result_threshold_bytes,
    );
    // The skill result is only read to build the output, so it is made in
    // the scratch allocator and freed here.
    var scratch_ctx = ctx;
    scratch_ctx.allocator = ctx.scratch_allocator;
    const scratch = ctx.scratch_allocator;
    var skill_result: ?skill_search.SearchResult = null;
    if (request.includes(.skill)) {
        skill_result = skill_search.searchRequest(scratch_ctx, request, output_cap) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return executionFailure(ctx.allocator, "skill", err),
        };
    }
    defer if (skill_result) |*result| result.deinit(scratch);

    const combined = combineProjected(
        ctx.allocator,
        if (skill_result) |*result| result else null,
        output_cap,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return executionFailure(ctx.allocator, "combined", err),
    };
    return .{ .success = combined };
}

fn executionFailure(
    alloc: Allocator,
    domain: []const u8,
    err: anyerror,
) Allocator.Error!tool_dispatch.ToolResult {
    return .{ .failure = try fmt_rt.allocPrint(
        alloc,
        "The {s} search failed ({s}). Try it again, or open a skill by name with toolbox.",
        .{ domain, @errorName(err) },
    ) };
}

fn combineProjected(
    alloc: Allocator,
    skill_result: ?*const skill_search.SearchResult,
    max_bytes: usize,
) ![]u8 {
    const combined = renderCombined(
        alloc,
        if (skill_result) |result| result.itemsJson() else "",
        if (skill_result) |result| result.count else 0,
        if (skill_result) |result| result.total_matches else 0,
    ) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        else => return err,
    };
    if (combined.len <= max_bytes) return combined;
    alloc.free(combined);
    return error.CapabilitySearchResultLimitTooSmall;
}

fn renderCombined(
    alloc: Allocator,
    skills_json: []const u8,
    skill_count: usize,
    skill_total_matches: usize,
) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try out.writer.writeAll("{\"skills\":[");
    try out.writer.writeAll(skills_json);
    try fmt_rt.print(
        &out.writer,
        "],\"counts\":{{\"skills\":{d}}},\"total_matches\":{{\"skills\":{d}}}",
        .{ skill_count, skill_total_matches },
    );
    if (skill_total_matches == 0) try out.writer.writeAll(",\"state\":\"no_match\"");
    try out.writer.writeByte('}');
    return out.toOwnedSlice();
}

test "capability search reports bounded skill results" {
    const alloc = std.testing.allocator;
    const skills =
        "{\"skills\":[{\"name\":\"mail-helper\",\"description\":\"Send email\",\"location\":\"/skills/mail-helper\"}],\"count\":1,\"total_matches\":2,\"more_available\":true,\"next_cursor\":\"c1:s:1:1:1\"}";
    const skill_result = testSkillResult(skills, 1, 2);
    const output = try combineProjected(alloc, &skill_result, 4096);
    defer alloc.free(output);

    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, output, .{});
    defer parsed.deinit();
    const skill_items = parsed.value.object.get("skills").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), skill_items.len);
    try std.testing.expectEqualStrings("mail-helper", skill_items[0].object.get("name").?.string);
    try std.testing.expectEqual(@as(i64, 2), parsed.value.object.get("total_matches").?.object.get("skills").?.integer);
    try std.testing.expect(parsed.value.object.get("more_available") == null);
    try std.testing.expect(parsed.value.object.get("next_cursors") == null);

    const projected_again = try tool_result_limits.prepareModelOutput(
        alloc,
        "capability_search",
        output,
        output.len,
    );
    defer alloc.free(@constCast(projected_again));
    try std.testing.expectEqualStrings(output, projected_again);

    try std.testing.expectError(
        error.CapabilitySearchResultLimitTooSmall,
        combineProjected(alloc, &skill_result, output.len - 1),
    );
}

test "capability search combined projection releases every allocation failure" {
    const Case = struct {
        fn run(alloc: Allocator) !void {
            const skills =
                "{\"skills\":[{\"name\":\"mail-helper\",\"description\":\"Send email\",\"location\":\"/skills/mail-helper\"}],\"count\":1,\"total_matches\":1,\"more_available\":false,\"next_cursor\":null}";
            const skill_result = testSkillResult(skills, 1, 1);
            const output = try combineProjected(alloc, &skill_result, 1024);
            alloc.free(output);
        }
    };
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, Case.run, .{});
}

test "capability search marks an empty search as terminal" {
    const alloc = std.testing.allocator;
    const skills =
        "{\"skills\":[],\"count\":0,\"total_matches\":0,\"more_available\":false,\"next_cursor\":null}";
    const skill_result = testSkillResult(skills, 0, 0);
    const output = try combineProjected(alloc, &skill_result, 4096);
    defer alloc.free(output);
    try std.testing.expectEqualStrings(
        \\{"skills":[],"counts":{"skills":0},"total_matches":{"skills":0},"state":"no_match"}
    ,
        output,
    );
}

test "capability search reads a skill with a 62 KiB description in the scratch allocator and leaves only its output in the turn" {
    // The frontmatter of a skill may hold up to 64 KiB, so this description is as long as one can be.
    const skill_text = "---\nname: long\ndescription: " ++ text_utils.repeat("x", 62 * 1024) ++ "\n---\nBODY\n";
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io_mod.getIo(), "skills/long");
    var file = try tmp.dir.createFile(io_mod.getIo(), "skills/long/SKILL.md", .{});
    defer file.close(io_mod.getIo());
    try file.writeStreamingAll(io_mod.getIo(), skill_text);
    const root = try io_mod.dirRealpathAlloc(std.testing.allocator, tmp.dir, ".");
    defer std.testing.allocator.free(root);
    const skills_dir = try io_mod.dirRealpathAlloc(std.testing.allocator, tmp.dir, "skills");
    defer std.testing.allocator.free(skills_dir);

    // The query matches only this skill, so the skills the environment adds stay out of the result.
    const query = try lexical_relevance.prepare("long");
    var turn: testing_allocator.TurnArena = .init();
    defer turn.deinit();
    const ctx: tool_dispatch.DispatchContext = .{
        .allocator = turn.allocator(),
        .scratch_allocator = std.testing.allocator,
        .workspace_root = root,
        .skills_dir = skills_dir,
    };
    const result = try search(ctx, .{ .query = &query, .kind = .skill });
    switch (result) {
        .success => |output| {
            try std.testing.expect(std.mem.find(u8, output, "\"name\":\"long\"") != null);
            // The skill search shows 1 KiB of a description, not the 62 KiB in the file.
            try std.testing.expect(std.mem.find(u8, output, text_utils.repeat("x", 1025)) == null);
        },
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(turn.requested_bytes < 4096);
}

fn testSkillResult(output: []const u8, count: usize, total_matches: usize) skill_search.SearchResult {
    const items_start = "{\"skills\":[".len;
    const items_end = std.mem.find(u8, output, "],\"count\":") orelse unreachable;
    return .{
        .model_output = @constCast(output),
        .items_start = items_start,
        .items_end = items_end,
        .count = count,
        .total_matches = total_matches,
    };
}
