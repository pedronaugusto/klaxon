//! `Broadcast` on one task, and on threads that send and read at once. Every order of the steps of a few tasks
//! is in testing/orders_test.zig.
const std = @import("std");
const builtin = @import("builtin");
const shakedown = @import("shakedown");
const Broadcast = @import("broadcast.zig").Broadcast;
const Io = std.Io;
const testing = std.testing;
const io = testing.io;

const Numbers = Broadcast(u32);

fn expectNext(reader: *Numbers.Reader, value: u32, missed: u64) !void {
    const received = (try reader.take(io)) orelse return error.NothingThere;
    try testing.expectEqual(value, received.value);
    try testing.expectEqual(missed, received.missed);
}

test "every reader gets every value sent since it began to read, in order" {
    var ring: [4]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var early = numbers.reader(io);
    try numbers.send(io, 1);
    var late = numbers.reader(io);
    try numbers.send(io, 2);
    try expectNext(&early, 1, 0);
    try expectNext(&early, 2, 0);
    try expectNext(&late, 2, 0);
    try testing.expect(try early.take(io) == null);
    try testing.expect(try late.take(io) == null);
}

test "a reader that fell behind goes on at the oldest value still there, and is told how many went by" {
    var ring: [3]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    for (0..3) |value| try numbers.send(io, @intCast(value));
    // As many as the ring holds: none is gone yet.
    try expectNext(&reader, 0, 0);
    for (3..8) |value| try numbers.send(io, @intCast(value));
    try expectNext(&reader, 5, 4);
    try expectNext(&reader, 6, 0);
    try expectNext(&reader, 7, 0);
    try testing.expect(try reader.take(io) == null);
}

test "a ring of one holds the newest value alone" {
    var ring: [1]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    try numbers.send(io, 1);
    try numbers.send(io, 2);
    try expectNext(&reader, 2, 1);
    try testing.expect(try reader.take(io) == null);
}

test "a send with no reader succeeds, and a reader that begins later does not get it" {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    try numbers.send(io, 1);
    var reader = numbers.reader(io);
    try testing.expect(try reader.take(io) == null);
}

test "a copy of a reader is a second reader from the same place" {
    var ring: [4]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    try numbers.send(io, 1);
    try numbers.send(io, 2);
    try expectNext(&reader, 1, 0);
    var second = reader;
    try expectNext(&reader, 2, 0);
    try expectNext(&second, 2, 0);
}

test "after the close a reader takes what is left, then gets Closed, as every send does" {
    var ring: [4]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    try numbers.send(io, 1);
    numbers.close(io);
    numbers.close(io);
    try testing.expectError(error.Closed, numbers.send(io, 2));
    try testing.expectEqual(@as(u32, 1), (try reader.receive(io)).value);
    try testing.expectError(error.Closed, reader.receive(io));
    try testing.expectError(error.Closed, reader.take(io));
    try testing.expectError(error.Closed, reader.receiveTimeout(io, .none));
    var late = numbers.reader(io);
    try testing.expectError(error.Closed, late.receive(io));
}

test "a receive with a timeout gives what is there, and takes nothing when it gives up" {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    const passed: Io.Timeout = .{ .duration = .{ .raw = .zero, .clock = .awake } };
    try testing.expectError(error.Timeout, reader.receiveTimeout(io, passed));
    try testing.expectError(error.Timeout, reader.receiveTimeout(io, .{ .duration = .{ .raw = .fromMilliseconds(1), .clock = .awake } }));
    try numbers.send(io, 7);
    // The longest there is, which must not overflow a clock; and one that has passed already.
    var second = reader;
    try testing.expectEqual(@as(u32, 7), (try reader.receiveTimeout(io, .{ .duration = .{ .raw = .max, .clock = .awake } })).value);
    try testing.expectEqual(@as(u32, 7), (try second.receiveTimeout(io, passed)).value);
}

test "the longest timeout is waited on as any other" {
    var ring: [2]u32 = undefined;
    const sim = try shakedown.Sim.init(testing.allocator, .{ .seed = testing.random_seed });
    defer sim.deinit();
    const Scene = struct {
        fn send(on: Io, numbers: *Numbers) !void {
            try on.sleep(.fromSeconds(1), .awake);
            try numbers.send(on, 7);
        }
        fn run(on: Io, slots: []u32) !void {
            var numbers: Numbers = .init(slots);
            var reader = numbers.reader(on);
            var sender = try on.concurrent(send, .{ on, &numbers });
            const received = try reader.receiveTimeout(on, .{ .duration = .{ .raw = .max, .clock = .awake } });
            try sender.await(on);
            try testing.expectEqual(@as(u32, 7), received.value);
        }
    };
    try testing.expect(sim.run(Scene.run, .{ sim.io(), &ring }) == .finished);
}

test "a canceled receive took nothing, and the next one gets the value" {
    const faulted = try shakedown.FaultIo.init(testing.allocator, io, .{ .plan = &.{
        .{ .at = .{ .nth = .{ .call = .futexWait, .n = 1 } }, .fault = .cancel },
    } });
    defer faulted.deinit();
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    try testing.expectError(error.Canceled, reader.receive(faulted.io()));
    try numbers.send(io, 1);
    try numbers.send(io, 2);
    try expectNext(&reader, 1, 0);
    try expectNext(&reader, 2, 0);
}

test "a send, a take and a receive that finds a value make no call a cancel can land on" {
    const counted = try shakedown.FaultIo.init(testing.allocator, io, .{});
    defer counted.deinit();
    const on = counted.io();
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(on);
    try numbers.send(on, 1);
    try testing.expectEqual(@as(u32, 1), (try reader.receive(on)).value);
    try testing.expect(try reader.take(on) == null);
    try numbers.send(on, 2);
    try testing.expectEqual(@as(u32, 2), (try reader.receiveTimeout(on, .none)).value);
    numbers.close(on);
    try testing.expectError(error.Closed, reader.receive(on));
    try testing.expectEqual(@as(u64, 0), counted.count(.futexWait));
    try testing.expectEqual(@as(u64, 0), counted.count(.checkCancel));
    // The two sends and the close wake whoever waits.
    try testing.expectEqual(@as(u64, 3), counted.count(.futexWake));
}

test "a place past 32 bits is a slot of the ring as any other" {
    var ring: [3]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    // As if that many had been sent: 4,294,967,294 is a multiple of 3 and 2 more.
    numbers.core = .init(&ring, std.math.maxInt(u32) - 1);
    var reader = numbers.reader(io);
    for (0..5) |value| try numbers.send(io, @intCast(value));
    try testing.expectEqualSlices(u32, &.{ 4, 2, 3 }, &ring);
    try expectNext(&reader, 2, 2);
    try expectNext(&reader, 3, 0);
    try expectNext(&reader, 4, 0);
    try testing.expect(try reader.take(io) == null);
}

const Threads = struct {
    const senders = 2;
    const readers = 3;
    const each = 2_000;
    ring: [16]Sent = undefined,
    channel: Broadcast(Sent) = undefined,

    const Sent = struct {
        sender: u8,
        number: u32,
        /// Worked out from the two, so a value read as it is written over shows.
        check: u64,

        fn of(sender: u8, number: u32) Sent {
            return .{ .sender = sender, .number = number, .check = ((@as(u64, sender) << 32) | number) *% 0x9e37_79b9_7f4a_7c15 };
        }
    };

    /// What a reader was told by the close.
    const Told = struct { values: u64 = 0, missed: u64 = 0, torn: u64 = 0, disordered: u64 = 0 };

    fn send(t: *Threads, sender: u8) error{Closed}!void {
        for (0..each) |number| try t.channel.send(io, .of(sender, @intCast(number)));
    }

    fn read(from: Broadcast(Sent).Reader) Io.Cancelable!Told {
        var reader = from;
        var told: Told = .{};
        var next: [senders]u32 = @splat(0);
        while (true) {
            const received = reader.receive(io) catch |err| switch (err) {
                error.Closed => return told,
                error.Canceled => |canceled| return canceled,
            };
            const sent = received.value;
            told.values += 1;
            told.missed += received.missed;
            if (sent.sender >= senders or !std.meta.eql(Sent.of(sent.sender, sent.number), sent)) {
                told.torn += 1;
                continue;
            }
            if (sent.number < next[sent.sender]) told.disordered += 1;
            next[sent.sender] = sent.number + 1;
        }
    }
};

test "threads that send and read at once: no value is torn, and what each reader got and missed is all that was sent" {
    if (builtin.single_threaded) return error.SkipZigTest;
    var t: Threads = .{};
    t.channel = .init(&t.ring);
    var readers: [Threads.readers]Io.Future(Io.Cancelable!Threads.Told) = undefined;
    var reading: usize = 0;
    // Each is awaited below; where the test failed before that, what it was told matters no more.
    defer for (readers[0..reading]) |*reader| {
        _ = reader.cancel(io) catch |err| switch (err) {
            error.Canceled => Threads.Told{},
        };
    };
    for (&readers) |*reader| {
        reader.* = try io.concurrent(Threads.read, .{t.channel.reader(io)});
        reading += 1;
    }
    var senders: [Threads.senders]Io.Future(error{Closed}!void) = undefined;
    var sending: usize = 0;
    errdefer for (senders[0..sending]) |*sender| {
        t.channel.close(io);
        sender.await(io) catch |err| std.log.info("a sender ended with {t}", .{err});
    };
    for (&senders, 0..) |*sender, number| {
        sender.* = try io.concurrent(Threads.send, .{ &t, @as(u8, @intCast(number)) });
        sending += 1;
    }
    for (&senders) |*sender| try sender.await(io);
    t.channel.close(io);
    for (&readers) |*reader| {
        const told = try reader.await(io);
        try testing.expectEqual(@as(u64, Threads.senders * Threads.each), told.values + told.missed);
        try testing.expectEqual(@as(u64, 0), told.torn);
        try testing.expectEqual(@as(u64, 0), told.disordered);
    }
}
