//! A few tasks that send, receive, take, close, attach, detach and are canceled, in every order of their steps
//! that shakedown's search makes: two preemptions a run, and where a scene says so one wake of a futex that
//! nobody sent. A task that sleeps on for good ends its run as a deadlock, which fails it.
const std = @import("std");
const aegis = @import("aegis");
const shakedown = @import("shakedown");
const klaxon = @import("../klaxon.zig");
const Bell = klaxon.Bell;
const Broadcast = klaxon.Broadcast;
const Latest = klaxon.Latest;
const Io = std.Io;
const testing = std.testing;

const Numbers = Broadcast(u32);
const Level = Latest(u32);

/// `scene` as the root task of a simulation whose schedule the search chooses.
fn searched(comptime scene: fn (Io) anyerror!void) fn (void, *shakedown.Case) anyerror!void {
    return struct {
        fn body(_: void, c: *shakedown.Case) anyerror!void {
            const sim = try c.sim(.{ .fs = null, .net = null });
            switch (sim.run(scene, .{sim.io()})) {
                .finished => {},
                .failed => |err| return err,
                .deadlock => return error.Deadlock,
                else => return error.Unfinished,
            }
        }
    }.body;
}

fn everyOrder(comptime scene: fn (Io) anyerror!void, options: shakedown.ExploreOptions) !void {
    const result = try shakedown.explore(testing.allocator, {}, searched(scene), options);
    try testing.expect(result.complete);
}

/// Sends the numbers from `first` up to `end` on either channel.
fn send(io: Io, channel: anytype, first: u32, end: u32) error{Closed}!void {
    for (first..end) |number| try channel.send(io, @intCast(number));
}

fn sendNumbers(io: Io, numbers: *Numbers, first: u32, end: u32) error{Closed}!void {
    return send(io, numbers, first, end);
}

fn sendNumbersAndClose(io: Io, numbers: *Numbers, first: u32, end: u32) error{Closed}!void {
    try send(io, numbers, first, end);
    numbers.close(io);
}

fn sendLevelsAndClose(io: Io, level: *Level, first: u32, end: u32) error{Closed}!void {
    try send(io, level, first, end);
    level.close(io);
}

fn receiveNumber(io: Io, reader: *Numbers.Reader) Numbers.Reader.ReceiveError!klaxon.Received(u32) {
    return reader.receive(io);
}

/// Reads to the close, and holds a sender that counts up from 0 to it: each value is the one before it, one more
/// and those missed. Returns how many it was told of.
fn readToClose(io: Io, reader: anytype) !u64 {
    var next: u64 = 0;
    while (true) {
        const received = reader.receive(io) catch |err| switch (err) {
            error.Closed => return next,
            error.Canceled => |canceled| return canceled,
        };
        next += received.missed;
        try testing.expectEqual(next, @as(u64, received.value));
        next += 1;
    }
}

fn readNumbersToClose(io: Io, reader: *Numbers.Reader) !u64 {
    return readToClose(io, reader);
}

fn sendsBesideAReader(io: Io) anyerror!void {
    var ring: [1]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var sender = try io.concurrent(sendNumbersAndClose, .{ io, &numbers, 0, 3 });
    try testing.expectEqual(@as(u64, 3), try readToClose(io, &reader));
    try sender.await(io);
}

fn levelsBesideAReader(io: Io) anyerror!void {
    var level: Level = .init(0);
    var reader = level.reader(io);
    var sender = try io.concurrent(sendLevelsAndClose, .{ io, &level, 1, 3 });
    try testing.expectEqual(@as(u64, 3), try readToClose(io, &reader));
    try sender.await(io);
    try testing.expectEqual(@as(u32, 2), level.current(io));
}

test "what a reader gets and what it missed is all that was sent, however sends, receives and the close fall" {
    try everyOrder(sendsBesideAReader, .{ .spurious_wakes = 1 });
    try everyOrder(levelsBesideAReader, .{ .spurious_wakes = 1 });
}

fn oneSenderTwoReaders(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var here = numbers.reader(io);
    var there = here;
    var other = try io.concurrent(readNumbersToClose, .{ io, &there });
    var sender = try io.concurrent(sendNumbersAndClose, .{ io, &numbers, 0, 2 });
    try testing.expectEqual(@as(u64, 2), try readToClose(io, &here));
    try testing.expectEqual(@as(u64, 2), try other.await(io));
    try sender.await(io);
}

test "one send wakes every reader that sleeps" {
    try everyOrder(oneSenderTwoReaders, .{});
}

fn twoSenders(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var first = try io.concurrent(sendNumbers, .{ io, &numbers, 10, 11 });
    var second = try io.concurrent(sendNumbers, .{ io, &numbers, 20, 21 });
    const one = try reader.receive(io);
    const two = try reader.receive(io);
    try testing.expectEqual(@as(u32, 30), one.value + two.value);
    try testing.expectEqual(@as(u64, 0), one.missed + two.missed);
    try first.await(io);
    try second.await(io);
    try testing.expect(try reader.take(io) == null);
}

test "two senders at once each have their value read" {
    try everyOrder(twoSenders, .{});
}

fn closeFromAnotherSide(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var sender = try io.concurrent(sendNumbers, .{ io, &numbers, 0, 2 });
    numbers.close(io);
    const got = try readToClose(io, &reader);
    // Each send came before the close and was read, or after it and was refused.
    if (sender.await(io)) |_| {
        try testing.expectEqual(@as(u64, 2), got);
    } else |err| {
        try testing.expectEqual(error.Closed, err);
        try testing.expect(got < 2);
    }
    try testing.expectError(error.Closed, numbers.send(io, 2));
}

test "a close beside a sender: what was sent before it is read, and what comes after it is refused" {
    try everyOrder(closeFromAnotherSide, .{ .spurious_wakes = 1 });
}

/// The reader looks while this task has the lock, so letting go of it wakes somebody and is a point where the
/// sender may run: after the look, and before the wait.
fn sendAfterTheLook(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var held = numbers.core.state.acquireUncancelable(io);
    var receiver = try io.concurrent(receiveNumber, .{ io, &reader });
    var sender = try io.concurrent(sendNumbers, .{ io, &numbers, 7, 8 });
    held.deinit(io);
    const received = try receiver.await(io);
    try testing.expectEqual(@as(u32, 7), received.value);
    try sender.await(io);
}

test "a value sent between a reader's look and its wait does not leave it asleep" {
    try everyOrder(sendAfterTheLook, .{});
}

fn cancelBesideASend(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var receiver = try io.concurrent(receiveNumber, .{ io, &reader });
    var sender = try io.concurrent(sendNumbers, .{ io, &numbers, 7, 8 });
    const received = receiver.cancel(io) catch |err| canceled: {
        try testing.expectEqual(error.Canceled, err);
        // It took nothing: the value is there for the next receive.
        break :canceled try reader.receive(io);
    };
    try testing.expectEqual(@as(u32, 7), received.value);
    try testing.expectEqual(@as(u64, 0), received.missed);
    try sender.await(io);
    try testing.expect(try reader.take(io) == null);
}

test "a receive that is canceled beside a send has the value, or leaves it to the next one" {
    try everyOrder(cancelBesideASend, .{ .spurious_wakes = 1 });
}

const instant: Io.Duration = .fromMilliseconds(10);

fn sendAtTheInstant(io: Io, numbers: *Numbers) !void {
    try io.sleep(instant, .awake);
    try numbers.send(io, 7);
}

fn timeoutBesideASend(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var sender = try io.concurrent(sendAtTheInstant, .{ io, &numbers });
    const received = reader.receiveTimeout(io, .{ .duration = .{ .raw = instant, .clock = .awake } }) catch |err| late: {
        try testing.expectEqual(error.Timeout, err);
        break :late try reader.receive(io);
    };
    try testing.expectEqual(@as(u32, 7), received.value);
    try testing.expectEqual(@as(u64, 0), received.missed);
    try sender.await(io);
    try testing.expect(try reader.take(io) == null);
}

test "a receive that times out as a value is sent has it, or leaves it to the next one" {
    try everyOrder(timeoutBesideASend, .{ .spurious_wakes = 1 });
}

const Rings = struct {
    count: u32 = 0,

    fn add(rings: *Rings) void {
        rings.count += 1;
    }
};

const Opened = aegis.Signal(void);

/// Sends once `opened` is set, which no cancel hurries, then looks for the cancel.
fn sendWhileCanceled(io: Io, numbers: *Numbers, opened: *const Opened, value: u32) (Io.Cancelable || error{Closed})!void {
    _ = opened.waitUncancelable(io);
    try numbers.send(io, value);
    try io.checkCancel();
}

/// Opens at a time when every other task sleeps, so the cancel has been asked for.
fn openLater(io: Io, opened: *Opened) Io.Cancelable!void {
    try io.sleep(.fromSeconds(1), .awake);
    aegis.assert.invariant(opened.set(io, {}), "one task opens");
}

fn canceledSender(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    // The bumps are the points where another task runs while a sender rings.
    var pulse: aegis.Pulse = .init();
    var rings: [2]Rings = @splat(.{});
    var bells = [_]Bell{ .call(&rings[0], Rings.add), .bump(&pulse), .call(&rings[1], Rings.add) };
    for (&bells) |*bell| numbers.attach(io, bell);
    const seen = pulse.current();

    var opened: Opened = .init();
    var opener = try io.concurrent(openLater, .{ io, &opened });
    var canceled = try io.concurrent(sendWhileCanceled, .{ io, &numbers, &opened, 1 });
    var other = try io.concurrent(sendWhileCanceled, .{ io, &numbers, &opened, 2 });
    // The send went through, and the cancel came after it.
    try testing.expectError(error.Canceled, canceled.cancel(io));
    try other.await(io);
    try opener.await(io);

    for (&bells) |*bell| numbers.detach(io, bell);
    try testing.expect(!pulse.current().eql(seen));
    for (rings) |rung| try testing.expectEqual(@as(u32, 2), rung.count);
    const one = (try reader.take(io)) orelse return error.NothingThere;
    const two = (try reader.take(io)) orelse return error.NothingThere;
    try testing.expectEqual(@as(u32, 3), one.value + two.value);
}

test "a sender that is being canceled sends, rings every bell, and is canceled at its next wait" {
    try everyOrder(canceledSender, .{ .preemptions = 1 });
}

/// A ring that takes a while: another task runs while it is under way.
const Slow = struct {
    io: Io,
    pulse: aegis.Pulse = .init(),
    under_way: bool = false,
    /// Set once `detach` has returned: what the bell points to may be gone.
    gone: bool = false,
    late: bool = false,

    fn ring(slow: *Slow) void {
        if (slow.gone) slow.late = true;
        slow.under_way = true;
        slow.pulse.bump(slow.io);
        slow.under_way = false;
    }

    fn leave(slow: *Slow) void {
        if (slow.under_way) slow.late = true;
        slow.gone = true;
    }
};

fn detachBesideASend(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var slow: [2]Slow = @splat(.{ .io = io });
    var first: Bell = .call(&slow[0], Slow.ring);
    var last: Bell = .call(&slow[1], Slow.ring);
    numbers.attach(io, &first);
    numbers.attach(io, &last);
    var sender = try io.concurrent(sendNumbers, .{ io, &numbers, 0, 2 });
    // One bell goes while the other is rung, and then the other, whichever way the bells are gone through.
    numbers.detach(io, &first);
    slow[0].leave();
    numbers.detach(io, &last);
    slow[1].leave();
    try sender.await(io);
    for (slow) |rung| try testing.expect(!rung.late);
}

test "once detach has returned no ring is under way and none comes, though a sender was ringing" {
    try everyOrder(detachBesideASend, .{ .spurious_wakes = 1 });
}

fn attachBesideASend(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var sender = try io.concurrent(sendNumbers, .{ io, &numbers, 7, 8 });
    var pulse: aegis.Pulse = .init();
    var bell: Bell = .bump(&pulse);
    numbers.attach(io, &bell);
    defer numbers.detach(io, &bell);
    var seen = pulse.current();
    const received = while (true) {
        if (try reader.take(io)) |received| break received;
        seen = try pulse.waitPast(io, seen);
    };
    try testing.expectEqual(@as(u32, 7), received.value);
    try sender.await(io);
}

test "a value sent as a bell is attached is there at the look after it, or rings it" {
    try everyOrder(attachBesideASend, .{ .spurious_wakes = 1 });
}

fn closeBoth(io: Io, numbers: *Numbers, level: *Level) error{Closed}!void {
    try numbers.send(io, 0);
    try level.send(io, 1);
    numbers.close(io);
    level.close(io);
}

/// The loop a program writes to wait on two channels, to the close of both.
fn waitOnBoth(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var level: Level = .init(0);
    var number = numbers.reader(io);
    var latest = level.reader(io);
    var pulse: aegis.Pulse = .init();
    var numbers_bell: Bell = .bump(&pulse);
    var level_bell: Bell = .bump(&pulse);
    numbers.attach(io, &numbers_bell);
    defer numbers.detach(io, &numbers_bell);
    level.attach(io, &level_bell);
    defer level.detach(io, &level_bell);
    var sender = try io.concurrent(closeBoth, .{ io, &numbers, &level });

    var numbers_told: u64 = 0;
    var levels_told: u64 = 0;
    var numbers_open = true;
    var level_open = true;
    while (numbers_open or level_open) {
        const seen = pulse.current();
        var found = false;
        if (numbers_open) {
            if (number.take(io)) |taken| {
                if (taken) |received| {
                    numbers_told += received.missed + 1;
                    found = true;
                }
            } else |err| {
                try testing.expectEqual(error.Closed, err);
                numbers_open = false;
                found = true;
            }
        }
        if (level_open) {
            if (latest.take(io)) |taken| {
                if (taken) |received| {
                    levels_told += received.missed + 1;
                    found = true;
                }
            } else |err| {
                try testing.expectEqual(error.Closed, err);
                level_open = false;
                found = true;
            }
        }
        if (!found) _ = try pulse.waitPast(io, seen);
    }
    try testing.expectEqual(@as(u64, 1), numbers_told);
    try testing.expectEqual(@as(u64, 2), levels_told);
    try sender.await(io);
}

test "a task that waits on two channels by their bells gets every value and both closes" {
    try everyOrder(waitOnBoth, .{});
}

fn closeNumbers(io: Io, numbers: *Numbers) void {
    numbers.close(io);
}

fn closeAlone(io: Io) anyerror!void {
    var ring: [2]u32 = undefined;
    var numbers: Numbers = .init(&ring);
    var reader = numbers.reader(io);
    var pulse: aegis.Pulse = .init();
    var bell: Bell = .bump(&pulse);
    numbers.attach(io, &bell);
    defer numbers.detach(io, &bell);
    const seen = pulse.current();
    try testing.expect(try reader.take(io) == null);
    var closer = try io.concurrent(closeNumbers, .{ io, &numbers });
    _ = try pulse.waitPast(io, seen);
    try testing.expectError(error.Closed, reader.take(io));
    closer.await(io);
}

test "the close rings a bell that no send did" {
    try everyOrder(closeAlone, .{ .spurious_wakes = 1 });
}
