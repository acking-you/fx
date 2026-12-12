//! A host tool's arguments that the model wrote as JSON text where the
//! tool's `inputSchema` names another type, sent as that type.

const std = @import("std");
const collections = @import("../shared/collections.zig");
const testing_allocator = @import("../shared/testing_allocator.zig");
const json_depth = @import("../shared/json_depth.zig");
const text_utils = @import("../shared/text_utils.zig");
const tool_repair = @import("tool_repair.zig");

const Allocator = std.mem.Allocator;

const max_schema_bytes: usize = 256 * 1024;
const max_argument_bytes: usize = 1024 * 1024;
/// The deepest text read as JSON: 128 levels of arrays and objects, where
/// `{}` is one level.
const max_input_depth: usize = 128;

/// The types an argument written as text can be sent as.
pub const RepairType = enum { number, integer, boolean, array, object };

pub const RepairedField = struct {
    name: []const u8,
    json_type: RepairType,
};

pub const RepairedArguments = struct {
    arguments_json: []const u8,
    /// The top-level fields sent as their schema's type, in argument order.
    fields: []const RepairedField,
};

/// Some models write a number, boolean, array, or object argument as JSON
/// text, such as `"40"` for a `number` field, and an SDK host tool that
/// checks types rejects the call. For each top-level argument whose property schema has a
/// single `type` other than `string`, a string that is exactly a value of
/// that type is sent as that value. A schema with such a `type` never accepts
/// a string there, so no value the schema accepts changes. Every other value
/// is left as the model wrote it, and numbers keep their text.
///
/// Null when nothing changes or either input isn't a JSON object, so the
/// caller sends the model's own bytes. Otherwise the arguments to send and
/// the fields that changed, allocated in `arena`.
/// (`sdk/tests/test-host-tools.mjs`)
pub fn repairArgumentTypes(arena: Allocator, input_schema_json: []const u8, arguments_json: []const u8) Allocator.Error!?RepairedArguments {
    if (arguments_json.len > max_argument_bytes or input_schema_json.len > max_schema_bytes) return null;
    var arguments = try parseRepairInput(arena, arguments_json) orelse return null;
    if (arguments != .object) return null;
    const schema = try parseRepairInput(arena, input_schema_json) orelse return null;
    if (schema != .object) return null;
    const properties = schema.object.get("properties") orelse return null;
    if (properties != .object) return null;

    var fields: collections.List(RepairedField) = .empty;
    var entries = arguments.object.iterator();
    while (entries.next()) |entry| {
        if (entry.value_ptr.* != .string) continue;
        const property = properties.object.get(entry.key_ptr.*) orelse continue;
        const json_type = singleRepairType(property) orelse continue;
        entry.value_ptr.* = try decodeAs(arena, entry.value_ptr.string, json_type) orelse continue;
        try fields.append(arena, .{ .name = entry.key_ptr.*, .json_type = json_type });
    }
    if (fields.items.len == 0) return null;
    // The arguments sent stay within the bounds the model's had to meet.
    var remaining: usize = 4096;
    checkValueBounds(arguments, 0, &remaining) catch return null;
    var out: std.Io.Writer.Allocating = .init(arena);
    text_utils.writeJsonCompact(arguments, &out.writer) catch return error.OutOfMemory;
    if (out.written().len > max_argument_bytes) return null;
    return .{ .arguments_json = out.written(), .fields = fields.items };
}

/// Parses JSON with every number kept as its text. Null for text that isn't
/// JSON, and for text nested deeper than `max_input_depth`, whose parse
/// would cost many times its bytes. No arguments that deep pass `checkValueBounds`.
fn parseRepairInput(arena: Allocator, text: []const u8) Allocator.Error!?std.json.Value {
    if (json_depth.exceedsDepth(text, max_input_depth)) return null;
    return std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{
        .parse_numbers = false,
        .allocate = .alloc_always,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// The property's one `type`, when it names a type other than `string`. A
/// list of types, a missing `type`, and `string` or `null` give null.
fn singleRepairType(property: std.json.Value) ?RepairType {
    if (property != .object) return null;
    const kind = property.object.get("type") orelse return null;
    if (kind != .string) return null;
    return std.meta.stringToEnum(RepairType, kind.string);
}

/// `text` as a value of `json_type`, or null when it is not exactly one.
/// The rule is the tool input repair's, shared with built-in tools.
fn decodeAs(arena: Allocator, text: []const u8, json_type: RepairType) Allocator.Error!?std.json.Value {
    const expected: tool_repair.Expected = switch (json_type) {
        .number => .number,
        .integer => .integer,
        .boolean => .boolean,
        .array => .array,
        .object => .object,
    };
    return tool_repair.textAsType(arena, text, expected);
}

fn checkValueBounds(value: std.json.Value, depth: usize, remaining: *usize) error{LimitExceeded}!void {
    if (depth > 64 or remaining.* == 0) return error.LimitExceeded;
    remaining.* -= 1;
    switch (value) {
        .array => |array| for (array.items) |item| {
            try checkValueBounds(item, depth + 1, remaining);
        },
        .object => |object| {
            var iterator = object.iterator();
            while (iterator.next()) |entry| try checkValueBounds(entry.value_ptr.*, depth + 1, remaining);
        },
        else => {},
    }
}

const repair_test_schema =
    \\{"type":"object","properties":{
    \\"text":{"type":"string"},"limit":{"type":"number"},"count":{"type":"integer"},"verbose":{"type":"boolean"},
    \\"queries":{"type":"array","items":{"oneOf":[{"type":"string"},{"type":"object"}]}},"filter":{"type":"object"},
    \\"either":{"type":["string","number"]},"nullable":{"type":["integer","null"]},
    \\"branches":{"anyOf":[{"type":"number"},{"type":"boolean"}]},"untyped":{},"nothing":{"type":"null"}}}
;

/// Repairs `arguments` against `repair_test_schema` and compares the
/// arguments sent with `expected`; null expects the model's own bytes.
fn expectRepair(arguments: []const u8, expected: ?[]const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const repaired = try repairArgumentTypes(arena_state.allocator(), repair_test_schema, arguments);
    if (expected) |wanted| {
        const sent = repaired orelse {
            std.debug.print("no repair of {s}\n", .{arguments});
            return error.TestExpectedRepair;
        };
        try std.testing.expectEqualStrings(wanted, sent.arguments_json);
    } else if (repaired) |sent| {
        std.debug.print("unexpected repair of {s} to {s}\n", .{ arguments, sent.arguments_json });
        return error.TestUnexpectedRepair;
    }
}

/// `{"<field>":"<text>"}`, with the text escaped as a JSON string.
fn oneStringArgument(alloc: Allocator, field: []const u8, text: []const u8) ![]u8 {
    return alloc.print("{{\"{s}\":{f}}}", .{ field, std.json.fmt(text, .{}) });
}

test "host tool argument repair sends text as the one non-string type its schema names" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const repaired = (try repairArgumentTypes(arena_state.allocator(), repair_test_schema,
        \\{"text":"40","limit":"40","count":"7","verbose":"true","queries":"[\"sum:a{*}\"]","filter":"{\"env\":\"prod\"}"}
    )).?;
    try std.testing.expectEqualStrings(
        \\{"text":"40","limit":40,"count":7,"verbose":true,"queries":["sum:a{*}"],"filter":{"env":"prod"}}
    , repaired.arguments_json);
    const fields = [_]RepairedField{
        .{ .name = "limit", .json_type = .number },
        .{ .name = "count", .json_type = .integer },
        .{ .name = "verbose", .json_type = .boolean },
        .{ .name = "queries", .json_type = .array },
        .{ .name = "filter", .json_type = .object },
    };
    try std.testing.expectEqual(fields.len, repaired.fields.len);
    for (fields, repaired.fields) |wanted, field| {
        try std.testing.expectEqualStrings(wanted.name, field.name);
        try std.testing.expectEqual(wanted.json_type, field.json_type);
    }

    try expectRepair("{\"limit\":\"4.5\",\"count\":\"4.0\"}", "{\"limit\":4.5,\"count\":4.0}");
    try expectRepair("{\"limit\":\"-0\",\"count\":\"1e3\"}", "{\"limit\":-0,\"count\":1e3}");
    try expectRepair("{\"verbose\":\"false\"}", "{\"verbose\":false}");
    // A number keeps every digit the model wrote.
    try expectRepair(
        "{\"count\":\"123456789012345678901234567890\",\"limit\":\"1.000000000000000000001\"}",
        "{\"count\":123456789012345678901234567890,\"limit\":1.000000000000000000001}",
    );
    try expectRepair("{\"queries\":\"[]\",\"filter\":\"{}\"}", "{\"queries\":[],\"filter\":{}}");
}

test "host tool argument repair keeps text that isn't exactly a value of the field's type" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const kept = [_]struct { []const u8, []const []const u8 }{
        .{ "limit", &.{ "", " 40", "40 ", "0x10", "NaN", "Infinity", "+1", "01", "1.", ".5", "forty", "1e", "--1" } },
        .{ "count", &.{ "4.5", "1e-1", "7 ", "seven" } },
        .{ "verbose", &.{ "True", "TRUE", "yes", "1", "", " true", "null" } },
        .{ "queries", &.{ "[1", "{}", "1", "null", "\"[]\"", "" } },
        .{ "filter", &.{ "[1]", "{", "null", "\"x\"", "{\"a\":1}x", "" } },
    };
    for (kept) |case| {
        for (case[1]) |text| try expectRepair(try oneStringArgument(arena, case[0], text), null);
    }
}

test "host tool argument repair keeps every string its schema could accept" {
    // A string field, a type list, anyOf branches, no type, a null type, and
    // a field the schema doesn't name.
    try expectRepair(
        \\{"text":"40","either":"40","nullable":"40","branches":"40","untyped":"true","nothing":"null","unknown":"40"}
    , null);
    // Nested text stays as written, even where it holds a number.
    try expectRepair("{\"queries\":[\"40\",{\"count\":\"7\"}],\"filter\":{\"limit\":\"40\"}}", null);
    try expectRepair("{\"queries\":\"[\\\"40\\\"]\"}", "{\"queries\":[\"40\"]}");
}

test "host tool argument repair sends the model's bytes when nothing changes" {
    try expectRepair("{\"limit\":40,\"count\":7,\"verbose\":true,\"queries\":[],\"filter\":{}}", null);
    try expectRepair("{}", null);
    try expectRepair("[\"40\"]", null);
    try expectRepair("\"40\"", null);
    try expectRepair("{\"limit\":\"40\"", null);
    try expectRepair("", null);

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = "{\"limit\":\"40\"}";
    for ([_][]const u8{ "", "{", "[]", "{\"type\":\"object\"}", "{\"type\":\"object\",\"properties\":[]}", "{\"properties\":{\"limit\":\"number\"}}" }) |schema| {
        try std.testing.expect((try repairArgumentTypes(arena, schema, arguments)) == null);
    }
}

test "host tool argument repair keeps a decoded value past the argument bounds" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 64 levels of arrays fit under the top-level object; 65 do not.
    for ([_]struct { usize, bool }{ .{ 64, true }, .{ 65, false } }) |case| {
        const depth, const fits = case;
        var text: std.ArrayList(u8) = .empty;
        try text.appendNTimes(arena, '[', depth);
        try text.appendNTimes(arena, ']', depth);
        const repaired = try repairArgumentTypes(arena, repair_test_schema, try oneStringArgument(arena, "queries", text.items));
        try std.testing.expectEqual(fits, repaired != null);
    }
    // 4096 values in all.
    for ([_]struct { usize, bool }{ .{ 4094, true }, .{ 4095, false } }) |case| {
        const items, const fits = case;
        var text: std.ArrayList(u8) = .empty;
        try text.append(arena, '[');
        for (0..items) |index| try text.appendSlice(arena, if (index == 0) "0" else ",0");
        try text.append(arena, ']');
        const repaired = try repairArgumentTypes(arena, repair_test_schema, try oneStringArgument(arena, "queries", text.items));
        try std.testing.expectEqual(fits, repaired != null);
    }
}

test "host tool argument repair reads text as deep as a host tool may take, and no deeper" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { usize, bool }{
        .{ max_input_depth, true },
        .{ max_input_depth + 1, false },
    }) |case| {
        const depth, const read = case;
        var text: std.ArrayList(u8) = .empty;
        try text.appendNTimes(arena, '[', depth);
        try text.appendNTimes(arena, ']', depth);
        try std.testing.expectEqual(read, (try parseRepairInput(arena, text.items)) != null);
    }
}

/// The most bytes `repairArgumentTypes` holds at once for `arguments`, which it must send as the model wrote them.
fn unrepairedPeakBytes(arguments: []const u8) !usize {
    var live: testing_allocator.LiveBytes = .{ .child = testing_allocator.no_resize };
    var arena_state: std.heap.ArenaAllocator = .init(live.allocator());
    defer arena_state.deinit();
    try std.testing.expect((try repairArgumentTypes(arena_state.allocator(), repair_test_schema, arguments)) == null);
    return live.peak;
}

test "host tool argument repair holds no more memory for text nested past the depth limit than for text that is not JSON" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Within the 1 MiB the arguments may take; parsed, each level takes many times its two bytes.
    const levels = 250_000;
    var deep: std.ArrayList(u8) = .empty;
    try deep.appendNTimes(arena, '[', levels);
    try deep.appendNTimes(arena, ']', levels);
    const not_json = try arena.dupe(u8, deep.items);
    @memset(not_json, 'x');

    const deep_peak = try unrepairedPeakBytes(try oneStringArgument(arena, "queries", deep.items));
    const not_json_peak = try unrepairedPeakBytes(try oneStringArgument(arena, "queries", not_json));
    if (deep_peak > not_json_peak) {
        std.debug.print("a deep text held {d} bytes at most, over the {d} of a text that is not JSON\n", .{ deep_peak, not_json_peak });
        return error.TestPeakOverLimit;
    }
}

fn repairArgumentTypesAllocationFailures(alloc: Allocator) !void {
    var arena_state: std.heap.ArenaAllocator = .init(alloc);
    defer arena_state.deinit();
    _ = try repairArgumentTypes(arena_state.allocator(), repair_test_schema,
        \\{"limit":"40","count":"7","verbose":"true","queries":"[\"a\",{\"b\":[1]}]","filter":"{\"env\":\"prod\"}","text":"x"}
    );
}

test "host tool argument repair reports running out of memory instead of sending the model's text" {
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, repairArgumentTypesAllocationFailures, .{});
}

const fuzz_repair_schema =
    \\{"type":"object","properties":{"s":{"type":"string"},"n":{"type":"number"},"i":{"type":"integer"},
    \\"b":{"type":"boolean"},"a":{"type":"array"},"o":{"type":"object"},"l":{"type":["string","number"]},"u":{}}}
;
const fuzz_repair_fields = [_][]const u8{ "s", "n", "i", "b", "a", "o", "l", "u", "x" };
const fuzz_repair_pieces = [_][]const u8{
    "40", "-0",        "4.5", "4.0",       "1e3", "1e-1", "01",   " 40",   "0x10", "true",                           "false",     "True",
    "[]", "[1,\"a\"]", "{}",  "{\"a\":1}", "[",   "{",    "null", "\"x\"", "NaN",  "123456789012345678901234567890", "[[[[1]]]]", "",
};

/// The most bytes of an input that `fuzzArgumentRepair` reads. A saved input past it
/// reads as empty.
const host_argument_repair_buffer_bytes = 512;

fn fuzzArgumentRepair(_: void, smith: *std.testing.Smith) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var raw: [host_argument_repair_buffer_bytes]u8 = undefined;
    const text = raw[0..smith.slice(&raw)];
    // The bytes as the arguments, and as a schema.
    try expectRepairLaws(arena, fuzz_repair_schema, text);
    try expectRepairLaws(arena, text, "{\"n\":\"40\",\"a\":\"[]\"}");

    // Each field gets nothing, the bytes or a piece as a string, or a piece as
    // JSON when it is JSON.
    var arguments: std.Io.Writer.Allocating = .init(arena);
    try arguments.writer.writeByte('{');
    var first = true;
    for (fuzz_repair_fields) |field| {
        const choice = smith.valueRangeAtMost(u8, 0, 3);
        if (choice == 0) continue;
        const piece = fuzz_repair_pieces[smith.index(fuzz_repair_pieces.len)];
        const value = switch (choice) {
            1 => try jsonStringAlloc(arena, text),
            2 => try jsonStringAlloc(arena, piece),
            else => if ((try parseRepairInput(arena, piece)) != null) piece else try jsonStringAlloc(arena, piece),
        };
        if (!first) try arguments.writer.writeByte(',');
        first = false;
        try arguments.writer.print("\"{s}\":{s}", .{ field, value });
    }
    try arguments.writer.writeByte('}');
    try expectRepairLaws(arena, fuzz_repair_schema, arguments.written());
}

fn jsonStringAlloc(arena: Allocator, text: []const u8) ![]u8 {
    return arena.print("{f}", .{std.json.fmt(text, .{})});
}

/// What holds for every repair: an object goes out with the same fields in
/// the same order; only the fields it names change, each from text to a
/// value of the one non-string type its schema names; the rest are as the
/// model wrote them; and repairing the result changes nothing more.
fn expectRepairLaws(arena: Allocator, schema_json: []const u8, arguments_json: []const u8) !void {
    const repaired = try repairArgumentTypes(arena, schema_json, arguments_json) orelse return;
    try std.testing.expect(repaired.fields.len > 0);
    const before = (try parseRepairInput(arena, arguments_json)).?;
    const after = (try parseRepairInput(arena, repaired.arguments_json)) orelse return error.TestRepairNotJson;
    try std.testing.expect(before == .object and after == .object);
    try std.testing.expectEqual(before.object.count(), after.object.count());
    const properties = (try parseRepairInput(arena, schema_json)).?.object.get("properties").?.object;
    var changed: usize = 0;
    for (before.object.keys(), before.object.values(), after.object.keys(), after.object.values()) |name, old, new_name, new| {
        try std.testing.expectEqualStrings(name, new_name);
        const field = for (repaired.fields) |candidate| {
            if (std.mem.eql(u8, candidate.name, name)) break candidate;
        } else null;
        if (field) |repair| {
            changed += 1;
            try std.testing.expect(old == .string);
            try std.testing.expectEqual(singleRepairType(properties.get(name).?).?, repair.json_type);
            try std.testing.expect(switch (repair.json_type) {
                .number, .integer => new == .number_string and std.mem.eql(u8, new.number_string, old.string),
                .boolean => new == .bool,
                .array => new == .array,
                .object => new == .object,
            });
        } else {
            var old_text: std.Io.Writer.Allocating = .init(arena);
            var new_text: std.Io.Writer.Allocating = .init(arena);
            try text_utils.writeJsonCompact(old, &old_text.writer);
            try text_utils.writeJsonCompact(new, &new_text.writer);
            try std.testing.expectEqualStrings(old_text.written(), new_text.written());
        }
    }
    try std.testing.expectEqual(repaired.fields.len, changed);
    try std.testing.expect((try repairArgumentTypes(arena, schema_json, repaired.arguments_json)) == null);
}

test "host tool argument repair keeps its laws on fuzzed schemas and arguments" {
    // Each field's choice (0 none, 1 the bytes, 2 a piece as a string, 3 a piece as JSON) and piece, in the
    // order of `fuzz_repair_fields`: s n i b a o l u x. First values of the wrong type for every field
    // ("40" as JSON for s, "4.5", "4.0", "true", "[1,\"a\"]" and "{}" as strings, "40" and null as JSON,
    // the bytes), then strings that are not quite numbers, booleans or arrays ("0x10", "01", "True", "[").
    const tails: []const []const @import("fuzz_seed").Read = &.{
        &.{},
        &.{ .{ .int = 3 }, .{ .int = 0 }, .{ .int = 2 }, .{ .int = 2 }, .{ .int = 2 }, .{ .int = 3 }, .{ .int = 2 }, .{ .int = 9 }, .{ .int = 2 }, .{ .int = 13 }, .{ .int = 2 }, .{ .int = 14 }, .{ .int = 3 }, .{ .int = 0 }, .{ .int = 3 }, .{ .int = 18 }, .{ .int = 1 }, .{ .int = 0 } },
        &.{ .{ .int = 0 }, .{ .int = 2 }, .{ .int = 8 }, .{ .int = 2 }, .{ .int = 6 }, .{ .int = 2 }, .{ .int = 11 }, .{ .int = 2 }, .{ .int = 16 } },
    };
    const seeds = @import("fuzz_seed").slicesThen(.{
        "",
        "40",
        "{\"n\":\"40\",\"i\":\"4.5\",\"b\":\"true\",\"a\":\"[1]\",\"o\":\"{}\",\"s\":\"40\",\"l\":\"40\"}",
        "{\"type\":\"object\",\"properties\":{\"n\":{\"type\":\"number\"},\"a\":{\"type\":\"array\"}}}",
        "[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]",
    }, tails);
    try @import("fuzz_seed").expectSeedsReadWhole({}, fuzzArgumentRepair, &seeds);
    try std.testing.fuzz({}, fuzzArgumentRepair, .{ .corpus = &(seeds ++ @import("fuzz_corpus").host_argument_repair.*) });
}

test "every saved input of the host_argument_repair fuzz target starts with the length of the bytes it holds, within its buffer" {
    try @import("fuzz_seed").expectSavedSlicesWithin(@import("fuzz_corpus").host_argument_repair, host_argument_repair_buffer_bytes);
}

// A server's JSON is written again by `std.json.Stringify`, which holds 256 levels in a safe build, so a
