const std = @import("std");
const net = std.Io.net;
const print = std.debug.print;

const ircbot = @import("ircbot");

const SERVER_ADDR = "irchad.chat";
const SERVER_PORT = 6697;
const BUFSIZ = 512;

fn eq(s1: []const u8, s2: []const u8) bool {
    return std.mem.eql(u8, s1, s2);
}

fn runZig(io: std.Io, code: []const u8, out: []u8) ![]const u8 {
    var proc = try std.process.spawn(
        io,
        .{
            .argv = &.{ "python", "zig.py" },
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
        },
    );
    var stdin_buf: [256]u8 = undefined;

    var stdin = proc.stdin.?.writerStreaming(io, &stdin_buf);
    try stdin.interface.writeAll(code);
    try stdin.interface.flush();
    proc.stdin.?.close(io);

    proc.stdin = null; // is this right?

    var reader = proc.stderr.?.readerStreaming(io, &.{});
    var r = &reader.interface;
    const n = try r.readSliceShort(out);
    const text = out[0..n];

    return text;
}

test "runZig" {
    const io = std.testing.io;
    const code =
        \\std.debug.print("hello, world!\n", .{});
    ;

    var out_buf: [256]u8 = undefined;
    const result = try runZig(io, code, &out_buf);
    try std.testing.expectEqualStrings("hello, world!\n", result);
}

const Bot = struct {
    client: *ircbot.client.Client = undefined,
    io: std.Io,

    const Self = @This();
    pub fn callback(ctx: *anyopaque, msg: *const ircbot.IRCMessage) !void {
        const self: *Self = @ptrCast(@alignCast(ctx));
        if (eq(msg.command, "PRIVMSG")) {
            const target = msg.arg(0) orelse return;
            const content = msg.arg(1) orelse return;

            if (std.mem.startsWith(u8, content, "!zig ")) {
                const code = content[4..];
                var out_buf: [256]u8 = undefined;
                std.debug.print("compiling {s}\n", .{code});
                const result = try runZig(self.io, code, &out_buf);
                std.debug.print("result =  {s}\n", .{result});

                try self.client.send(&.{
                    .command = "PRIVMSG",
                    .params = &.{ target, result },
                });
            }
        } else {}
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const host = net.HostName{ .bytes = SERVER_ADDR };

    var rq: [1024][]const u8 = undefined;
    var wq: [1024][]const u8 = undefined;

    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    const alloc = arena.allocator();

    var bot: Bot = .{ .io = io };
    var client: ircbot.client.Client = .{
        .nick = "zevon",
        .user = "warren",
        .real = "https://github.com/usrbinsam/ircbot",
        .alloc = alloc,
        .batches = .empty,
        .cap_req = &.{
            "batch",
            "message-tags",
            "server-time",
        },
        .read_queue = .init(&rq),
        .write_queue = .init(&wq),
        .io = io,
        .ctx = &bot,
        .command_handler = Bot.callback,
    };
    bot.client = &client;

    defer bot.client.deinit();

    print("connecting ...\n", .{});

    try bot.client.connect(host, SERVER_PORT, true);
}
