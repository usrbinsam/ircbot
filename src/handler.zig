const std = @import("std");
const irc = @import("irc.zig");
const parser = @import("parser.zig");

const MAX_LINE_SIZE = 8191 + 512;
const MAX_QUEUE_SIZE = MAX_LINE_SIZE * 30;
/// Client is a small state-machine that takes in
/// an IRCMessage and updates its internal state
/// and potentially responds to the message.
/// i.e., it'll emit
pub const Batch = struct {
    alloc: std.mem.Allocator,

    id: []const u8,
    type: []const u8,
    params: ?[]const []const u8 = null,
    messages: std.ArrayList(parser.IRCMessage) = .empty,

    const Self = @This();

    pub fn init(alloc: std.mem.Allocator, id: []const u8, batch_type: []const u8, params: ?[]const []const u8) !Self {
        const id_owned: []const u8 = alloc.dupe(u8, id);
        const type_owned: []const u8 = alloc.dupe(u8, batch_type);
        var params_owned: ?[]const []const u8 = null;

        if (params) |p| {
            params_owned = alloc.dupe(u8, p);
        }

        return .{
            .id = id_owned,
            .type = type_owned,
            .params = params_owned,
            .messages = .empty,
        };
    }

    pub fn append(self: *Self, msg: *parser.IRCMessage) !void {
        const duped: parser.IRCMessage = try self.alloc.dupe(parser.IRCMessage, msg.*);
        self.messages.append(self.alloc, duped);
    }

    pub fn deinit(self: *Self) !void {
        self.alloc.free(self.id);
        self.alloc.free(self.type);

        if (self.params) |p| {
            self.alloc.free(p);
        }

        for (self.messages) |msg|
            self.alloc.free(msg);

        self.messages.deinit(self.alloc);
    }
};

pub const Client = struct {
    const Self = @This();

    alloc: std.mem.Allocator,
    tls: ?std.crypto.tls.Client = null,

    io: std.Io,
    reader: *std.Io.Reader = undefined,
    writer: *std.Io.Writer = undefined,

    read_queue: std.Io.Queue([]const u8),
    write_queue: std.Io.Queue([]const u8),

    batches: std.StringHashMap(Batch),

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
        const r = select_reader: {
            if (self.tls) |*tls| {
                break :select_reader &tls.reader;
            }
            break :select_reader self.reader;
        };

        while (true) {
            const line = (r.takeDelimiter('\n') catch |e| {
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
        const use_tls = self.tls != null;
        var w: *std.Io.Writer = select_writer: {
            if (self.tls) |*tls| {
                break :select_writer &tls.writer;
            }

            break :select_writer self.writer;
        };

        while (true) {
            const msg = self.write_queue.getOne(self.io) catch |err| {
                std.debug.print("writeLoop: {any}\n", .{err});
                return;
            };

            w.print("{s}\r\n", .{msg}) catch |err| {
                std.debug.print("writeLoop: {any}\n", .{err});
                return;
            };

            if (use_tls) {
                w.flush() catch |e| {
                    std.debug.print("tls writer flush failed: {any}\n", .{e});
                };
                self.writer.flush() catch |e| {
                    std.debug.print("socket writer flush failed: {any}\n", .{e});
                };
            }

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

        var socket_read_buf: [std.crypto.tls.Client.min_buffer_len + MAX_LINE_SIZE]u8 = undefined;
        var socket_write_buf: [std.crypto.tls.Client.min_buffer_len]u8 = undefined;
        var socket_writer = stream.writer(self.io, &socket_write_buf);
        var socket_reader = stream.reader(self.io, &socket_read_buf);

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

            var tls_write_buf: [std.crypto.tls.max_ciphertext_record_len]u8 = undefined;
            var tls_read_buf: [std.crypto.tls.max_ciphertext_record_len]u8 = undefined;

            self.tls = try std.crypto.tls.Client.init(
                &socket_reader.interface,
                &socket_writer.interface,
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
                    .read_buffer = &tls_read_buf,
                    .write_buffer = &tls_write_buf,
                    .entropy = &entropy,
                    .realtime_now = now,
                },
            );
        }

        self.writer = &socket_writer.interface;
        self.reader = &socket_reader.interface;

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

    fn handle_batch(self: *Self, msg: *parser.IRCMessage) !void {
        const batch_ref = msg.param(0) orelse {
            std.debug.print("received BATCH with no ID?\n", .{});
            return;
        };
        const add_or_del = batch_ref[0];
        const batch_id = batch_ref[1..];
        if (add_or_del == '+') {
            try self.batches.put(
                batch_id[1..],
                .{
                    .id = batch_id[1..],
                    .params = msg.params,
                    .type = msg.params(1),
                },
            );
        } else if (add_or_del == '-') {
            self.handle_batch_end(batch_id);
        }
    }

    fn handle_batch_begin(self: *Self, batch_id: []const u8, msg: *parser.IRCMessage) !void {
        const key = try self.alloc.dupe(u8, batch_id);
        const batch: Batch = .init(
            self.alloc,
            msg.params[2..],
            msg.params(1),
        );
        try self.batches.put(key, batch);
    }

    fn handle_batch_end(self: *Self, batch_id: []const u8) !void {
        const kv = self.batches.fetchRemove(batch_id) orelse {
            std.debug.print("batch end for {s} not found\n", .{batch_id});
        };
        defer kv.value.deinit();
        defer self.alloc.free(kv.key);
        defer self.alloc.destroy(kv.value);

        for (kv.value.message) |msg|
            self.handle(&msg);
    }

    pub fn handle(self: *Self, msg: *parser.IRCMessage) !void {
        std.debug.print("R: {s}\n", .{msg.raw.?});

        if (self.command_handler) |f|
            f(self.ctx.?, msg) catch {};

        const cmd = std.meta.stringToEnum(irc.Command, msg.command) orelse return;
        switch (cmd) {
            .BATCH => {},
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

        self.batches.deinit(self.alloc);

        if (self.tls) |*tls| {
            tls.end() catch {};
        }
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
