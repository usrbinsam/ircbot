const std = @import("std");
const irc = @import("irc.zig");
const parser = @import("parser.zig");

const MAX_LINE_SIZE = 8191 + 512;
const MAX_QUEUE_SIZE = MAX_LINE_SIZE * 30;
/// Client is a small state-machine that takes in
/// an IRCMessage and updates its internal state
/// and potentially responds to the message.
/// i.e., it'll emit
pub const Client = struct {
    const Self = @This();

    alloc: std.mem.Allocator,

    io: std.Io,
    reader: *std.Io.Reader = undefined,
    writer: *std.Io.Writer = undefined,

    read_queue: std.Io.Queue([]const u8),
    write_queue: std.Io.Queue([]const u8),

    /// server `PASS` command
    pass: ?[]const u8 = null,

    /// list of capabilities to request
    cap_req: []const []const u8 = undefined,

    /// list of capabilities enabled
    cap_enabled: std.ArrayList([]const u8) = .empty,

    nick: []const u8,
    user: []const u8,
    real: []const u8,

    // initial client registration
    registered: bool = false,

    // consumer callback
    ctx: ?*anyopaque,
    command_handler: ?*const fn (ctx: *anyopaque, msg: *const parser.IRCMessage) anyerror!void,

    pub fn send(self: *Self, message: *const parser.IRCMessage) !void {
        // FIXME: alloc / copy is probably avoidable here
        var buf: [MAX_LINE_SIZE]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try message.write(&w);
        const line: []const u8 = try self.alloc.dupe(u8, w.buffered());
        try self.write_queue.putOne(self.io, line);
    }

    fn register(self: *Self) !void {
        if (self.cap_req.len > 0) {
            const caps = try std.mem.join(self.alloc, " ", self.cap_req);
            defer self.alloc.free(caps);
            try self.send(&.{ .command = "CAP", .params = &.{ "REQ", caps } });
        }

        if (self.pass) |pw| {
            try self.send(&.{ .command = "PASS", .params = &.{pw} });
        }

        try self.send(&.{ .command = "NICK", .params = &.{self.nick} });
        try self.send(&.{ .command = "USER", .params = &.{ self.user, "0", "*", self.real } });
        try self.send(&.{ .command = "CAP", .params = &.{"END"} });
    }

    fn readLoop(self: *Self) void {
        while (true) {
            const line = (self.reader.takeDelimiter('\n') catch |e| {
                std.debug.print("readLoop: takeDelimiter failed: {any}\n", .{e});
                return;
            }) orelse return;

            const copied: []const u8 = self.alloc.dupe(u8, line) catch |err| {
                std.debug.print("readLoop: dupe failed: {any}\n", .{err});
                return;
            };
            self.read_queue.putOne(self.io, copied) catch |e| {
                std.debug.print("readLoop: putOne failed: {any}\n", .{e});
            };
        }
    }

    fn writeLoop(self: *Self) void {
        while (true) {
            const msg = self.write_queue.getOne(self.io) catch |err| {
                std.debug.print("writeLoop: {any}\n", .{err});
                return;
            };

            self.writer.print("{s}\r\n", .{msg}) catch |err| {
                std.debug.print("writeLoop: {any}\n", .{err});
                return;
            };

            self.alloc.free(msg);
        }
    }

    fn mainLoop(self: *Self) void {
        while (true) {
            const raw = self.read_queue.getOne(self.io) catch |err| {
                std.debug.print("Client: read queue error: {any}\n", .{err});
                break;
            };
            errdefer self.alloc.free(raw);
            var tags_buf: [32]parser.Tag = undefined;
            var params_buf: [20][]const u8 = undefined;
            var message = parser.parse(raw, &tags_buf, &params_buf) catch |err| {
                std.debug.print("Client: malformed IRC line: {s} - {any}\n", .{ raw, err });
                continue;
            };
            self.handle(&message) catch |err| {
                std.debug.print("mainLoop: handle error: {any}\n", .{err});
                continue;
            };

            self.alloc.free(raw);
        }
    }

    // not ergonomic
    pub fn init(
        self: *Self,
        io: std.Io,
        reader: *std.Io.Reader,
        writer: *std.Io.Writer,
        alloc: std.mem.Allocator,
        read_q: std.Io.Queue([]const u8),
        write_q: std.Io.Queue([]const u8),
    ) !void {
        self.io = io;
        self.reader = reader;
        self.writer = writer;
        self.alloc = alloc;
        self.read_queue = read_q;
        self.write_queue = write_q;
    }

    /// Connect to an IRC server. Blocks until disconnected.
    pub fn connect(self: *Self, host_name: std.Io.net.HostName, port: u16, use_tls: bool) !void {
        var stream = try host_name.connect(self.io, port, .{ .mode = .stream });
        var stream_writer = stream.writer(self.io, &.{});

        var buf: [std.crypto.tls.Client.min_buffer_len + MAX_LINE_SIZE]u8 = undefined;
        var stream_reader = stream.reader(self.io, &buf);
        if (use_tls) {
            var bundle: std.crypto.Certificate.Bundle = .empty;

            const now = std.Io.Clock.real.now(self.io);
            try bundle.rescan(
                self.alloc,
                self.io,
                now,
            );
            defer bundle.deinit(self.alloc);

            var lock: std.Io.RwLock = .init;
            var entropy: [std.crypto.tls.Client.Options.entropy_len]u8 = undefined;
            self.io.random(&entropy);

            var write_buf2: [std.crypto.tls.max_ciphertext_record_len]u8 = undefined;
            var read_buf2: [std.crypto.tls.max_ciphertext_record_len]u8 = undefined;

            var tls = try std.crypto.tls.Client.init(
                &stream_reader.interface,
                &stream_writer.interface,
                .{
                    .host = .{ .explicit = host_name.bytes },
                    .ca = .{
                        .bundle = .{
                            .gpa = self.alloc,
                            .io = self.io,
                            .lock = &lock,
                            .bundle = &bundle,
                        },
                    },
                    .read_buffer = &read_buf2,
                    .write_buffer = &write_buf2,
                    .entropy = &entropy,
                    .realtime_now = now,
                },
            );
            std.debug.print("tls client init \n", .{});

            defer tls.end() catch {};

            self.reader = &tls.reader;
            self.writer = &tls.writer;
        } else {
            self.writer = &stream_writer.interface;
            self.reader = &stream_reader.interface;
        }

        try self.register();
        self.startLoops();
    }

    fn startLoops(self: *Self) void {
        var read_fut = self.io.async(Client.readLoop, .{self});
        var write_fut = self.io.async(Client.writeLoop, .{self});
        var ml_fut = self.io.async(Client.mainLoop, .{self});

        defer _ = read_fut.cancel(self.io);
        defer _ = write_fut.cancel(self.io);
        defer _ = ml_fut.cancel(self.io);

        _ = read_fut.await(self.io);
    }

    pub fn handle(self: *Self, msg: *parser.IRCMessage) !void {
        if (self.command_handler) |f|
            f(self.ctx.?, msg) catch {};

        const cmd = std.meta.stringToEnum(irc.Command, msg.command) orelse return;
        switch (cmd) {
            .CAP => {
                if (msg.params.len >= 2) {
                    if (std.mem.eql(u8, msg.params[1], "ACK")) {
                        var it = std.mem.splitScalar(u8, msg.params[2], ' ');
                        while (it.next()) |item| {
                            if (item.len == 0) continue;
                            const copy: []const u8 = try self.alloc.dupe(u8, item);
                            errdefer self.alloc.free(copy);
                            try self.cap_enabled.append(self.alloc, copy);
                        }
                    }
                }
            },
            .@"001" => {
                self.registered = true;
            },
            .PING => {
                var response: parser.IRCMessage = .{ .command = "PONG" };
                if (msg.arg(0)) |token| {
                    response.params = &.{token};
                }
                try self.send(&response);
            },
        }
    }

    pub fn deinit(self: *Self) void {
        for (self.cap_enabled.items) |item|
            self.alloc.free(item);
        self.cap_enabled.deinit(self.alloc);
    }
};

test "client" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var write_buf: [(512 + 8192) * 4]u8 = undefined;
    var w: std.Io.Writer = .fixed(&write_buf);
    var r: std.Io.Reader = .fixed("CAP * ACK :multi-prefix server-time message-tags");

    var rq: [MAX_QUEUE_SIZE][]const u8 = undefined;
    var wq: [MAX_QUEUE_SIZE][]const u8 = undefined;

    var client: Client = .{
        .ctx = null,
        .command_handler = null,
        .nick = "foo",
        .user = "bar",
        .real = "foobar",
        .alloc = gpa,
        .cap_req = &.{ "message-tags", "server-time" },
        .reader = &r,
        .writer = &w,
        .read_queue = .init(&rq),
        .write_queue = .init(&wq),
        .io = io,
    };
    defer client.deinit();

    var f = io.async(Client.startLoops, .{&client});
    try client.register();

    _ = f.await(io);
    //std.debug.print("written: {s}\n", .{w.buffered()});
    try std.testing.expectEqualStrings("CAP REQ :message-tags server-time\r\nNICK foo\r\nUSER bar 0 * foobar\r\nCAP END\r\n", w.buffered());
}
