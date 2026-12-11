const std = @import("std");
const net = std.Io.net;
const print = std.debug.print;

const ircbot = @import("ircbot");

const SERVER_ADDR = "127.0.0.1";
const SERVER_PORT = 6667;
const BUFSIZ = 512;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const host = net.HostName{ .bytes = SERVER_ADDR };

    var rq: [1024][]const u8 = undefined;
    var wq: [1024][]const u8 = undefined;

    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    var client: ircbot.client.Client = .{
        .nick = "foo",
        .user = "bar",
        .real = "foobar",
        .alloc = arena.allocator(),
        .cap_req = &.{
            "message-tags",
            "server-time",
        },
        .read_queue = .init(&rq),
        .write_queue = .init(&wq),
        .io = io,
    };
    defer client.deinit();

    print("connecting ...\n", .{});

    try client.connect(host, SERVER_PORT);
}
