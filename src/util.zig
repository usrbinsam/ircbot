const std = @import("std");
const findScalar = std.mem.findScalar;
const print = std.debug.print;

pub fn findSpace(slice: []const u8) ?usize {
    return findScalar(u8, slice, ' ');
}

pub fn printSliceOfStrings(ss: []const []const u8) void {
    print("[ ", .{});

    for (ss, 0..) |s, i| {
        var q: u8 = '"';
        if (std.mem.containsAtLeastScalar(u8, s, '"', 1)) {
            q = '\'';
        }
        print("{c}{s}{c}", .{ q, s, q });

        if (i < ss.len - 1)
            print(", ", .{});
    }

    print(" ]\n", .{});
}

const UnequalStringsError = error{ Missing, Extra };

pub fn expectEqualSlicesOfStrings(expected: []const []const u8, actual: []const []const u8) !void {
    var to = expected.len;

    if (expected.len > actual.len) {
        to = actual.len;
    }

    for (0..to) |i| {
        try std.testing.expectEqualStrings(expected[i], actual[i]);
    }

    if (expected.len > actual.len) {
        std.testing.failPrint("found in expected (len {d}), missing in actual (len {d}):\n", .{ expected.len, actual.len });
        printSliceOfStrings(expected);
        printSliceOfStrings(actual);
        for (expected[to..], 0..) |missing, i| {
            std.testing.failPrint("{s} (index={d})\n", .{ missing, i + to });
        }

        return UnequalStringsError.Missing;
    }

    if (expected.len < actual.len) {
        printSliceOfStrings(expected);
        printSliceOfStrings(actual);
        std.testing.failPrint("found extra in actual (expected len {d}, actual len {d}):\n", .{ expected.len, actual.len });
        for (actual[expected.len..]) |extra| {
            std.testing.failPrint("{s}\n", .{extra});
        }
        return UnequalStringsError.Extra;
    }
}

pub fn expectEqualOptionalStrings(expected: ?[]const u8, actual: ?[]const u8) !void {
    if (expected) |e| {
        const a = actual orelse {
            std.debug.print("expected \"{s}\", found null\n", .{e});
            return error.TestExpectedEqual;
        };
        try std.testing.expectEqualStrings(e, a);
    } else if (actual) |a| {
        std.debug.print("expected null, found \"{s}\"\n", .{a});
        return error.TestExpectedEqual;
    }
}
