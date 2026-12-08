const std = @import("std");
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
    tags: ?[]Tag,
    source: ?[]const u8,
    command: []const u8,
    params: [][]const u8 = undefined,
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

fn findSpace(slice: []const u8) ?usize {
    return findScalar(u8, slice, ' ');
}

fn parse(raw: []const u8, params_buf: [][]const u8) !IRCMessage {
    var buf: IRCMessage = undefined;
    var tags_term: usize = raw.len;
    if (raw[0] == '@') {
        // parse tags
        tags_term = findScalar(u8, raw, ' ').?;
        parseTags(raw[0..tags_term], buf.tags.?); // TODO: log and ignore
    }
    const raw_after_tags = raw[0..tags_term];
    print("raw_after_tags = {s}\n", .{raw_after_tags});

    var src_term: usize = raw_after_tags.len;
    if (raw_after_tags[0] == ':') {
        // parse source aka prefix
        if (findScalar(u8, raw_after_tags, ' ')) |pos| {
            src_term = pos + 1;
            buf.source = raw_after_tags[0..pos];
        }
    }
    const raw_after_src = raw_after_tags[src_term..];
    print("raw_after_src = {s}\n", .{raw_after_src});

    const after_cmd = findSpace(raw_after_src).?; // TODO: bail if this fails
    buf.command = raw_after_src[0..after_cmd];

    const raw_after_cmd = raw_after_src[after_cmd..];
    const param_sentinel = std.mem.findScalar(u8, raw_after_cmd, ':') orelse raw_after_cmd.len;

    var params = std.mem.splitScalar(u8, raw_after_cmd[param_sentinel..], ' ');

    var i: usize = 0;
    while (params.next()) |p| {
        params_buf[i] = p;
        i += 1;
    }

    if (param_sentinel < raw_after_cmd.len) {
        params_buf[i] = raw_after_cmd[param_sentinel + 1 ..];
    }

    buf.params = params_buf[0..i];

    return buf;
}
test "parse" {
    var params: [15][]const u8 = undefined;
    const parsed = try parse(":lair.nl.eu.dal.net PONG lair.nl.eu.dal.net :irc.dal.net", &params);
    try std.testing.expectEqualStrings(parsed.command, "PONG");
    try std.testing.expectEqualStrings("irc.dal.net", parsed.params[0]);
}
