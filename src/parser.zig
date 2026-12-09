const std = @import("std");
const util = @import("util.zig");

const print = std.debug.print;

const findScalar = std.mem.findScalar;

const ParserOptions = struct {
    tags: bool,
};

const Tag = struct {
    key: []const u8,
    value: []const u8,
};

const SPACE = ' ';
const CRLF = "\r\n";
const MAX_IRC_BUFFER = 4096;

const IRCMessage = struct {
    tags: []Tag = &.{},
    source: ?[]const u8 = null,
    command: []const u8 = "",
    params: []const []const u8 = &.{},

    const Self = @This();
    pub const empty: Self = .{};

    pub fn inspect(self: Self) void {
        const type_info = @typeInfo(Self);
        // const field_types = type_info.@"struct".field_types;
        const field_names = type_info.@"struct".field_names;

        inline for (field_names) |field_name| {
            const f = @field(self, field_name);
            print("{s}: {any}", .{ field_name, f });
        }
    }
};

fn parseTags(tag_str: []const u8, buf: []Tag) void {
    var start: usize = 0;
    var i: usize = 0;
    while (findScalar(u8, tag_str, ';')) |tag_term| {
        const kv = tag_str[start..tag_term];
        start = tag_term + 1;

        const sep = findScalar(u8, kv, '=') orelse continue; // todo: log bad tag

        const key = kv[start..sep];
        const val = kv[sep + 1 ..];

        buf[i] = .{ .key = key, .value = val };

        i += 1;
    }
}

fn parse(raw: []const u8, params_buf: [][]const u8) !IRCMessage {
    var msg: IRCMessage = .empty;

    var tags_term: usize = raw.len;
    if (raw[0] == '@') {
        // parse tags
        tags_term = findScalar(u8, raw, ' ').?;
        parseTags(raw[1..tags_term], msg.tags); // TODO: log and ignore
    }
    const raw_after_tags = raw[0..tags_term];
    print("raw_after_tags = {s}\n", .{raw_after_tags});

    var src_term: usize = raw_after_tags.len;
    if (raw_after_tags[0] == ':') {
        // parse source aka prefix
        if (findScalar(u8, raw_after_tags, ' ')) |pos| {
            src_term = pos + 1;
            msg.source = raw_after_tags[1..pos];
        }
    }
    const raw_after_src = raw_after_tags[src_term..];
    print("raw_after_src = '{s}'\n", .{raw_after_src});

    const after_cmd = util.findSpace(raw_after_src).?; // TODO: bail if this fails
    msg.command = raw_after_src[0..after_cmd];
    print("cmd = '{s}'\n", .{msg.command});

    const raw_after_cmd = raw_after_src[after_cmd + 1 ..];
    print("raw_after_cmd = '{s}'\n", .{raw_after_cmd});
    const param_sentinel = std.mem.findScalar(u8, raw_after_cmd, ':') orelse raw_after_cmd.len;
    const raw_params_before_sentinel = raw_after_cmd[0 .. param_sentinel - 1]; // -1 here probably breaks lines without a sentinel

    print("raw_params_before_sentinel = '{s}'\n", .{raw_params_before_sentinel});
    var params = std.mem.splitAny(u8, raw_params_before_sentinel, " ");

    var i: usize = 0;
    while (params.next()) |p| {
        print("param {d} = '{s}'\n", .{ i, p });
        params_buf[i] = p;
        i += 1;
    }

    if (param_sentinel < raw_after_cmd.len) {
        const sentinel_to_end = raw_after_cmd[param_sentinel + 1 ..];
        print("sentinel_to_end = '{s}'\n", .{sentinel_to_end});
        params_buf[i] = sentinel_to_end;
        i += 1;
    }

    print("all params = {any}\n", .{params_buf[0..i]});
    msg.params = params_buf[0..i];

    return msg;
}

test "parse" {
    const testCase = struct { raw: []const u8, expected: IRCMessage };

    const test_cases = [_]testCase{
        .{
            .raw = ":n!u@h PRIVMSG #c :hi",
            .expected = IRCMessage{
                .command = "PRIVMSG",
                .source = "n!u@h",
                .params = &.{ "#c", "hi" },
            },
        },
    };

    for (test_cases) |tc| {
        var buf: [15][]const u8 = undefined;
        const parsed = try parse(tc.raw, &buf);

        for (tc.expected.tags, 0..) |e, i| {
            try std.testing.expectEqualStrings(e.key, parsed.tags[i].key);
            try std.testing.expectEqualStrings(e.value, parsed.tags[i].value);
        }

        // IRCMessage.source
        if (tc.expected.source) |e| {
            try std.testing.expectEqualStrings(e, parsed.source.?);
        }

        // IRCMessage.command
        try std.testing.expectEqualStrings(tc.expected.command, parsed.command);

        // for (tc.expected.params, 0..) |p, i| {
        //     try std.testing.expectEqualStrings(p, parsed.params[i]);
        // }
        try util.expectEqualSlicesOfStrings(tc.expected.params, parsed.params);
    }

    // var params: [15][]const u8 = undefined;
    // const parsed = try parse(":lair.nl.eu.dal.net PONG lair.nl.eu.dal.net :irc.dal.net", &params);
    // try std.testing.expectEqualStrings(parsed.command, "PONG");
    // try std.testing.expectEqualStrings("irc.dal.net", parsed.params[0]);
}
