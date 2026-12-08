const std = @import("std");
const net = std.Io.net;

const print = std.debug.print;

const SERVER_ADDR = "127.0.0.1";
const SERVER_PORT = 6667;
const BUFSIZ = 512;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const host = net.HostName{ .bytes = SERVER_ADDR };
    var stream = host.connect(io, SERVER_PORT, .{ .mode = .stream }) catch |err| {
        print("Couldn't connect: {t}", .{err});
        return;
    };

    print("connecting ...\n", .{});

    defer stream.close(io);
    var buf: [BUFSIZ]u8 = @splat(0);
    var stream_writer = stream.writer(io, &.{});
    const writer = &stream_writer.interface;

    print("identifying ...\n", .{});
    _ = try writer.write("NICK chadbot\r\nUSER chadbot 0 * :chad the chadbot");
    print("joining ...\n", .{});
    _ = try writer.write("JOIN #chad\r\n");

    var stream_reader = stream.reader(io, &buf);
    const reader = &stream_reader.interface;

    while (true) {
        print("reading ...\n", .{});
        const recv = (try reader.takeDelimiter('\n')).?;
        print("bytes read: {s}\n", .{recv});
    }

    print("connection closed\n", .{});
}
