//! What a channel takes; what it refuses is in testing/refused.zig, whose cases do not compile.
const std = @import("std");
const require = @import("plain.zig").require;

test "a value of plain data is taken, whatever it points at" {
    const Owner = struct {
        pub fn deinit(_: *@This()) void {}
    };
    const Plain = struct {
        id: u64,
        name: []const u8,
        // Members of these names are no declarations.
        kind: enum { release, debug },
        // Somebody else's to free: the compiler cannot see whose.
        owner: *Owner,
        owners: []const Owner,
        what: union(enum) { nothing, text: [8]u8, count: ?u32 },
        refused: error{Refused}!void,
    };
    comptime require(Plain);
    comptime require(void);
    comptime require(std.Io.Timestamp);
}
