//! `Latest` on one task. Every order of the steps of a few tasks is in testing/orders_test.zig.
const std = @import("std");
const Latest = @import("latest.zig").Latest;
const testing = std.testing;
const io = testing.io;

const Setting = struct { volume: u8, muted: bool = false };
const Settings = Latest(Setting);

fn expectNext(reader: *Settings.Reader, volume: u8, missed: u64) !void {
    const received = (try reader.take(io)) orelse return error.NothingThere;
    try testing.expectEqual(Setting{ .volume = volume }, received.value);
    try testing.expectEqual(missed, received.missed);
}

test "a reader's first value is the one that is there when it begins" {
    var settings: Settings = .init(.{ .volume = 1 });
    var first = settings.reader(io);
    try expectNext(&first, 1, 0);
    try testing.expect(try first.take(io) == null);
    try settings.send(io, .{ .volume = 2 });
    try settings.send(io, .{ .volume = 3 });
    var second = settings.reader(io);
    try expectNext(&second, 3, 0);
    try testing.expect(try second.take(io) == null);
}

test "a reader gets the newest value it has not seen, and is told how many between it skipped" {
    var settings: Settings = .init(.{ .volume = 1 });
    var reader = settings.reader(io);
    try settings.send(io, .{ .volume = 2 });
    // The value it began at is one of those it skipped.
    try expectNext(&reader, 2, 1);
    for (3..8) |volume| try settings.send(io, .{ .volume = @intCast(volume) });
    try expectNext(&reader, 7, 4);
    try testing.expect(try reader.take(io) == null);
}

test "the value now is there without a reader, and a look takes nothing from one" {
    var settings: Settings = .init(.{ .volume = 1 });
    var reader = settings.reader(io);
    try testing.expectEqual(@as(u8, 1), settings.current(io).volume);
    try settings.send(io, .{ .volume = 2 });
    try testing.expectEqual(@as(u8, 2), settings.current(io).volume);
    try expectNext(&reader, 2, 1);
}

test "after the close the last value stays: a reader takes it if it has not seen it, then gets Closed" {
    var settings: Settings = .init(.{ .volume = 1 });
    var reader = settings.reader(io);
    try expectNext(&reader, 1, 0);
    try settings.send(io, .{ .volume = 2 });
    settings.close(io);
    settings.close(io);
    try testing.expectError(error.Closed, settings.send(io, .{ .volume = 3 }));
    try testing.expectEqual(@as(u8, 2), (try reader.receive(io)).value.volume);
    try testing.expectError(error.Closed, reader.receive(io));
    try testing.expectEqual(@as(u8, 2), settings.current(io).volume);
    var late = settings.reader(io);
    try expectNext(&late, 2, 0);
    try testing.expectError(error.Closed, late.take(io));
}

test "a value of no bytes says that something happened" {
    var changed: Latest(void) = .init({});
    var reader = changed.reader(io);
    try testing.expectEqual(@as(u64, 0), (try reader.receive(io)).missed);
    try changed.send(io, {});
    try changed.send(io, {});
    try testing.expectEqual(@as(u64, 1), (try reader.receive(io)).missed);
    try testing.expect(try reader.take(io) == null);
}
