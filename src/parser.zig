const std = @import("std");

const ParserOptions = struct {
    tags: bool,
};

const Tag = struct {
    key: []const u8,
    value: []const u8,
};

const SPACE = ' ';
const CRLF = "\r\n";

const IRCMessage = struct {
    tags: ?[]Tag,
    command: []u8,
    source: ?[]u8,
    target: ?[]u8,
    params: []u8,

    const Self = @This();

    fn parse(str: []const u8, opts: ParserOptions) Self {
        if (str[0] == '@') {
            // parse tags
            //
            const tagsBegin: usize = 0;
            const tagsEnd: usize = std.mem.findScalar(u8, str, ' ');
        }

        if (str[0] == ':') {
            // parse source aka prefix
        }
    }
};

test "parse" {
    //
    const expected: IRCMessage = .{
        .command = "PONG",
        .source = "lair.nl.eu.dal.net",
        .target = "lair.nl.eu.dal.net",
    };

    const parsed: IRCMessage = .parse(":lair.nl.eu.dal.net PONG lair.nl.eu.dal.net :irc.dal.net");
    try std.testing.expectEqualDeep(expected, parsed);
}
