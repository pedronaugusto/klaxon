//! Bells on one task: when they are rung, and what hangs where. What a ring races with is in
//! testing/orders_test.zig.
const std = @import("std");
const aegis = @import("aegis");
const Bell = @import("Bell.zig");
const Broadcast = @import("broadcast.zig").Broadcast;
const Latest = @import("latest.zig").Latest;
const testing = std.testing;
const io = testing.io;

const Rings = struct {
    count: u32 = 0,

    fn add(rings: *Rings) void {
        rings.count += 1;
    }
};

test "a bell is rung at each send and at the close, and not by a second close or a send after it" {
    var ring: [2]u32 = undefined;
    var numbers: Broadcast(u32) = .init(&ring);
    var rings: Rings = .{};
    var bell: Bell = .call(&rings, Rings.add);
    // Before the bell hangs nothing rings it.
    try numbers.send(io, 1);
    numbers.attach(io, &bell);
    try testing.expectEqual(@as(u32, 0), rings.count);
    try numbers.send(io, 2);
    try numbers.send(io, 3);
    try testing.expectEqual(@as(u32, 2), rings.count);
    numbers.close(io);
    try testing.expectEqual(@as(u32, 3), rings.count);
    numbers.close(io);
    try testing.expectError(error.Closed, numbers.send(io, 4));
    try testing.expectEqual(@as(u32, 3), rings.count);
    numbers.detach(io, &bell);
}

test "each bell of a channel is taken off alone, from any place among them, and may be hung again" {
    var level: Latest(u32) = .init(0);
    var rings: [3]Rings = @splat(.{});
    var bells: [3]Bell = undefined;
    for (&bells, &rings) |*bell, *counted| {
        bell.* = .call(counted, Rings.add);
        level.attach(io, bell);
    }
    try level.send(io, 1);
    level.detach(io, &bells[1]);
    try level.send(io, 2);
    level.detach(io, &bells[2]);
    try level.send(io, 3);
    level.attach(io, &bells[1]);
    level.detach(io, &bells[0]);
    try level.send(io, 4);
    level.detach(io, &bells[1]);
    try level.send(io, 5);
    try testing.expectEqual(@as(u32, 3), rings[0].count);
    try testing.expectEqual(@as(u32, 2), rings[1].count);
    try testing.expectEqual(@as(u32, 2), rings[2].count);
}

test "the bells of two channels move one pulse, and a bell taken off one hangs on the other" {
    var ring: [2]u32 = undefined;
    var numbers: Broadcast(u32) = .init(&ring);
    var level: Latest(u32) = .init(0);
    var pulse: aegis.Pulse = .init();
    var numbers_bell: Bell = .bump(&pulse);
    var level_bell: Bell = .bump(&pulse);
    numbers.attach(io, &numbers_bell);
    level.attach(io, &level_bell);
    var seen = pulse.current();
    try numbers.send(io, 1);
    try testing.expect(!pulse.current().eql(seen));
    seen = pulse.current();
    try level.send(io, 1);
    try testing.expect(!pulse.current().eql(seen));

    numbers.detach(io, &numbers_bell);
    level.detach(io, &level_bell);
    seen = pulse.current();
    try numbers.send(io, 2);
    try level.send(io, 2);
    try testing.expect(pulse.current().eql(seen));

    level.attach(io, &numbers_bell);
    defer level.detach(io, &numbers_bell);
    try level.send(io, 3);
    try testing.expect(!pulse.current().eql(seen));
}
