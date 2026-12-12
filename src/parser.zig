const std = @import("std");
const util = @import("util.zig");

const print = std.debug.print;
const findScalar = std.mem.findScalar;

pub const Tag = struct {
    key: []const u8,
    value: []const u8,
};

const SPACE = ' ';
const CRLF = "\r\n";
const MAX_TAGS = 32;
const MAX_IRC_BUFFER = 4096;

pub const IRCMessage = struct {
    tags: []const Tag = &.{},
    source: ?[]const u8 = null,
    command: []const u8 = "",
    params: []const []const u8 = &.{},
    raw: ?[]const u8 = null,

    const Self = @This();
    pub const empty: Self = .{};

    pub fn getTag(self: *const Self, key: []const u8) ?[]const u8 {
        for (self.tags) |tag| {
            if (std.mem.eql(u8, tag.key, key)) {
                return tag.value;
            }
        }

        return null;
    }

    pub fn write(self: *const Self, w: *std.Io.Writer) !void {
        if (self.tags.len > 0) {
            try w.writeByte('@');
            for (self.tags, 0..) |tag, i|
                try w.print(
                    "{s}={s}{c}",
                    .{ tag.key, tag.value, @as(u8, if (i == self.tags.len - 1) ' ' else ';') },
                ); // TODO: handle escaping properly
        }

        if (self.source) |src|
            _ = try w.print(":{s} ", .{src});

        _ = try w.write(self.command);

        if (self.params.len > 0) {
            const last = self.params[self.params.len - 1];
            const last_empty = last.len == 0;
            const last_has_space = !last_empty and util.findSpace(last) != null;
            const last_begins_colon = !last_empty and last[0] == ':';
            const needs_sentinel = last_empty or last_has_space or last_begins_colon;

            for (self.params[0 .. self.params.len - 1]) |param|
                _ = try w.print(" {s}", .{param});

            if (needs_sentinel)
                _ = try w.print(" :{s}", .{last})
            else
                _ = try w.print(" {s}", .{last});
        }
    }

    pub fn arg(self: *const Self, pos: usize) ?[]const u8 {
        if (pos >= self.params.len)
            return null;
        return self.params[pos];
    }
};

fn parseTags(tag_str: []const u8, buf: []Tag) usize {
    var i: usize = 0;
    var it = std.mem.splitScalar(u8, tag_str, ';');

    while (it.next()) |kv| {
        if (i >= buf.len) {
            print("parseTags: max tag length reached, skipping remaining tags\n", .{});
            break;
        }

        const sep = findScalar(u8, kv, '=') orelse {
            print("parseTags: malformed tag, no '=' found: {s}\n", .{kv});
            continue;
        };

        const key = kv[0..sep];
        const val = kv[sep + 1 ..];

        buf[i] = .{ .key = key, .value = val };

        i += 1;
    }

    return i;
}

test "parseTags" {
    const str = "@a=b;@c=d";
    var buf: [2]Tag = undefined;

    try std.testing.expectEqual(2, parseTags(str, &buf));
}

test "getTag" {
    var msg: IRCMessage = .{
        .tags = &.{
            .{
                .key = "foo",
                .value = "bar",
            },
        },
    };

    try std.testing.expectEqualStrings("bar", msg.getTag("foo").?);
}

const ParseError = error{MalformedTags};

fn leftTrimSpaces(slice_to_trim: []const u8) []const u8 {
    return std.mem.trimStart(u8, slice_to_trim, " ");
}

pub fn parse(raw: []const u8, tags_buf: []Tag, params_buf: [][]const u8) !IRCMessage {
    var msg: IRCMessage = .empty;
    const raw_trimmed = leftTrimSpaces(raw);

    var tags_term: usize = 0;
    if (raw_trimmed[0] == '@') {
        // parse tags
        tags_term = findScalar(u8, raw_trimmed, ' ') orelse return ParseError.MalformedTags;
        const tag_count = parseTags(raw_trimmed[1..tags_term], tags_buf);
        msg.tags = tags_buf[0..tag_count];

        tags_term += 1;
    }
    const raw_after_tags = leftTrimSpaces(raw_trimmed[tags_term..]);
    //    print("raw_after_tags = '{s}'\n", .{raw_after_tags});

    var src_term: usize = 0;
    if (raw_after_tags[0] == ':') {
        // parse source aka prefix
        if (findScalar(u8, raw_after_tags, ' ')) |pos| {
            src_term = pos + 1;
            msg.source = raw_after_tags[1..pos];
        }
    }
    const raw_after_src = leftTrimSpaces(raw_after_tags[src_term..]);
    //    print("raw_after_src = '{s}'\n", .{raw_after_src});

    const after_cmd = util.findSpace(raw_after_src).?; // TODO: bail if this fails
    msg.command = raw_after_src[0..after_cmd];
    //print("cmd = '{s}'\n", .{msg.command});

    const raw_after_cmd = leftTrimSpaces(raw_after_src[after_cmd + 1 ..]);
    //print("raw_after_cmd = '{s}'\n", .{raw_after_cmd});
    // const param_sentinel = std.mem.findScalar(u8, raw_after_cmd, ':') orelse raw_after_cmd.len;

    var param_sentinel = raw_after_cmd.len;
    if (std.mem.findScalar(u8, raw_after_cmd, ':')) |pos| {
        param_sentinel = pos - 1;
    }

    const raw_params_before_sentinel = raw_after_cmd[0..param_sentinel];

    //   print("raw_params_before_sentinel = '{s}'\n", .{raw_params_before_sentinel});
    var params = std.mem.splitAny(u8, raw_params_before_sentinel, " ");

    var i: usize = 0;
    while (params.next()) |p| {
        if (p.len == 0) continue;
        //print("param {d} = '{s}'\n", .{ i, p });
        params_buf[i] = p;
        i += 1;
    }

    if (param_sentinel < raw_after_cmd.len) {
        const sentinel_to_end = raw_after_cmd[param_sentinel + 2 ..];
        //      print("sentinel_to_end = '{s}'\n", .{sentinel_to_end});
        params_buf[i] = sentinel_to_end;
        i += 1;
    }

    msg.params = params_buf[0..i];
    msg.raw = raw;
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
        .{
            .raw = "@id=234AB :n!u@h PRIVMSG #chan :Hey what's up!",
            .expected = IRCMessage{
                .command = "PRIVMSG",
                .source = "n!u@h",
                .params = &.{ "#chan", "Hey what's up!" },
                .tags = &.{
                    .{
                        .key = "id",
                        .value = "234AB",
                    },
                },
            },
        },
        .{
            .raw = "PING ABCDEF",
            .expected = IRCMessage{
                .command = "PING",
                .params = &.{"ABCDEF"},
            },
        },
        .{
            .raw = "@time=1234;account=poops? PING ABCDEF",
            .expected = IRCMessage{
                .command = "PING",
                .params = &.{"ABCDEF"},
                .tags = &.{
                    .{
                        .key = "time",
                        .value = "1234",
                    },
                    .{
                        .key = "account",
                        .value = "poops?",
                    },
                },
            },
        },
        .{
            .raw = "  :n!u@h     PRIVMSG   #c   :TOO MANY SPACES!!! ",
            .expected = IRCMessage{
                .command = "PRIVMSG",
                .source = "n!u@h",
                .params = &.{ "#c", "TOO MANY SPACES!!! " },
            },
        },
    };

    for (test_cases) |tc| {
        var param_buf: [15][]const u8 = undefined;
        var tags_buf: [32]Tag = undefined;

        const parsed = try parse(tc.raw, &tags_buf, &param_buf);

        for (tc.expected.tags, 0..) |e, i| {
            try std.testing.expectEqualStrings(e.key, parsed.tags[i].key);
            try std.testing.expectEqualStrings(e.value, parsed.tags[i].value);
        }

        // IRCMessage.source
        try util.expectEqualOptionalStrings(tc.expected.source, parsed.source);

        // IRCMessage.command
        try std.testing.expectEqualStrings(tc.expected.command, parsed.command);
        try util.expectEqualSlicesOfStrings(tc.expected.params, parsed.params);
    }
}

test "write" {
    const testCase = struct { expected: []const u8, from: IRCMessage };
    const test_cases = [_]testCase{
        .{
            .expected = "PRIVMSG #c :hello world",
            .from = .{
                .command = "PRIVMSG",
                .params = &.{ "#c", "hello world" },
            },
        },
        .{
            .expected = "KLINE ADD Joseph11 * ::colon",
            .from = .{
                .command = "KLINE",
                .params = &.{ "ADD", "Joseph11", "*", ":colon" },
            },
        },
        .{
            // empty sentinel
            .expected = "@key1=val1;key2=val2 CMD P0 * P2 :",
            .from = .{
                .tags = &.{
                    .{ .key = "key1", .value = "val1" },
                    .{ .key = "key2", .value = "val2" },
                },
                .command = "CMD",
                .params = &.{ "P0", "*", "P2", "" },
            },
        },
    };

    for (test_cases) |tc| {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try tc.from.write(&w);

        try std.testing.expectEqualStrings(tc.expected, w.buffered());
    }
}
