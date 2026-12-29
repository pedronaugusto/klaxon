//! Properties of whole runs. Any calls, one after another, answer as a model does: a list of all that was sent
//! and each reader's place in it. And any number of senders and readers at once, on a simulated schedule, end
//! with every reader told of all that was sent. Run seeded in every test run, and by the fuzzer under
//! `bay test --fuzz`.
const std = @import("std");
const shakedown = @import("shakedown");
const klaxon = @import("../klaxon.zig");
const Broadcast = klaxon.Broadcast;
const Latest = klaxon.Latest;
const gen = shakedown.gen;
const Io = std.Io;
const testing = std.testing;

const Model = struct {
    /// All that was sent, first to last.
    sent: std.ArrayList(u32) = .empty,
    /// How many of them, the newest, a reader can still get.
    kept: usize,
    closed: bool = false,
    attached: bool = false,
    /// The rings of a bell that is hung and taken off as the run goes.
    rings: u64 = 0,

    fn take(model: *const Model, place: *usize) error{Closed}!?klaxon.Received(u32) {
        const all = model.sent.items;
        if (place.* == all.len) return if (model.closed) error.Closed else null;
        const oldest = all.len -| model.kept;
        const at = @max(place.*, oldest);
        const missed = at - place.*;
        place.* = at + 1;
        return .{ .value = all[at], .missed = missed };
    }
};

const Call = enum { send, take, begin, copy, bell, close };
const weights = [_]u32{ 8, 8, 2, 1, 1, 1 };

const Rings = struct {
    count: u64 = 0,

    fn add(rings: *Rings) void {
        rings.count += 1;
    }
};

/// Makes any calls on `channel` and on up to four readers of it. A new reader begins `behind` the end of what
/// was sent.
fn follow(c: *shakedown.Case, channel: anytype, model: *Model, behind: usize) !void {
    const io = testing.io;
    const Reader = @TypeOf(channel.*).Reader;
    var readers: [4]Reader = undefined;
    var places: [4]usize = undefined;
    var count: usize = 0;
    var rings: Rings = .{};
    var bell: klaxon.Bell = .call(&rings, Rings.add);
    while (c.source.more(60)) {
        const call: Call = @fromBackingInt(@as(u3, @intCast(gen.weighted(c.source, &weights))));
        c.note("{t}", .{call});
        switch (call) {
            .send => {
                // Every value is told from every other by its place.
                const value: u32 = @intCast(model.sent.items.len);
                if (model.closed) {
                    try testing.expectError(error.Closed, channel.send(io, value));
                    continue;
                }
                try channel.send(io, value);
                try model.sent.append(c.gpa, value);
                if (model.attached) model.rings += 1;
            },
            .take => {
                if (count == 0) continue;
                const which = gen.intRange(c.source, usize, 0, count - 1);
                try testing.expectEqual(model.take(&places[which]), readers[which].take(io));
            },
            .begin => {
                const which = seat(c, &count);
                readers[which] = channel.reader(io);
                places[which] = model.sent.items.len - behind;
            },
            .copy => {
                if (count == 0) continue;
                const from = gen.intRange(c.source, usize, 0, count - 1);
                const which = seat(c, &count);
                readers[which] = readers[from];
                places[which] = places[from];
            },
            .bell => {
                if (model.attached) channel.detach(io, &bell) else channel.attach(io, &bell);
                model.attached = !model.attached;
            },
            .close => {
                channel.close(io);
                if (model.attached and !model.closed) model.rings += 1;
                model.closed = true;
            },
        }
        try testing.expectEqual(model.rings, rings.count);
    }
    if (model.attached) channel.detach(io, &bell);
}

/// Where a new reader goes: a free place, or over any reader once there is none.
fn seat(c: *shakedown.Case, count: *usize) usize {
    if (count.* == 4) return gen.intRange(c.source, usize, 0, 3);
    count.* += 1;
    return count.* - 1;
}

fn broadcastFollows(_: void, c: *shakedown.Case) anyerror!void {
    const ring = try c.gpa.alloc(u32, gen.intRange(c.source, usize, 1, 6));
    var channel: Broadcast(u32) = .init(ring);
    var model: Model = .{ .kept = ring.len };
    try follow(c, &channel, &model, 0);
}

fn latestFollows(_: void, c: *shakedown.Case) anyerror!void {
    var channel: Latest(u32) = .init(0);
    var model: Model = .{ .kept = 1 };
    try model.sent.append(c.gpa, 0);
    try follow(c, &channel, &model, 1);
    try testing.expectEqual(model.sent.items[model.sent.items.len - 1], channel.current(testing.io));
}

test "whatever is called on a broadcast, each reader gets what a list of all that was sent gives at its place" {
    try shakedown.check(testing.allocator, {}, broadcastFollows, .{ .cases = 1_000 });
}

test "whatever is called on a latest value, each reader gets what a list of all that was sent gives at its place" {
    try shakedown.check(testing.allocator, {}, latestFollows, .{ .cases = 1_000 });
}

/// Senders and readers at once, and how much each does.
const Crowd = struct {
    ring: []Sent,
    /// How many values each sender sends.
    counts: []const u32,
    readers: usize,

    const most = 3;
    const Sent = struct { sender: usize, number: u32 };
    const Events = Broadcast(Sent);

    fn draw(c: *shakedown.Case) !Crowd {
        const counts = try c.gpa.alloc(u32, gen.intRange(c.source, usize, 1, most));
        for (counts) |*count| count.* = gen.intRange(c.source, u32, 0, 6);
        return .{
            .ring = try c.gpa.alloc(Sent, gen.intRange(c.source, usize, 1, 4)),
            .counts = counts,
            .readers = gen.intRange(c.source, usize, 1, most),
        };
    }

    fn send(io: Io, events: *Events, sender: usize, count: u32) error{Closed}!void {
        for (0..count) |number| try events.send(io, .{ .sender = sender, .number = @intCast(number) });
    }

    /// Reads to the close, and returns how many values the reader was told of.
    fn read(io: Io, from: Events.Reader) !u64 {
        var reader = from;
        var told: u64 = 0;
        var next: [most]u32 = @splat(0);
        while (true) {
            const received = reader.receive(io) catch |err| switch (err) {
                error.Closed => return told,
                error.Canceled => |canceled| return canceled,
            };
            told += received.missed + 1;
            const sent = received.value;
            if (sent.number < next[sent.sender]) return error.OutOfOrder;
            next[sent.sender] = sent.number + 1;
        }
    }

    fn run(io: Io, crowd: *const Crowd) !void {
        var events: Events = .init(crowd.ring);
        var readers: [most]Io.Future(@typeInfo(@TypeOf(read)).@"fn".return_type.?) = undefined;
        for (readers[0..crowd.readers]) |*reader| reader.* = try io.concurrent(read, .{ io, events.reader(io) });
        var senders: [most]Io.Future(error{Closed}!void) = undefined;
        var all: u64 = 0;
        for (senders[0..crowd.counts.len], crowd.counts, 0..) |*sender, count, i| {
            sender.* = try io.concurrent(send, .{ io, &events, i, count });
            all += count;
        }
        for (senders[0..crowd.counts.len]) |*sender| try sender.await(io);
        events.close(io);
        for (readers[0..crowd.readers]) |*reader| try testing.expectEqual(all, try reader.await(io));
    }
};

fn crowdAddsUp(_: void, c: *shakedown.Case) anyerror!void {
    const crowd: Crowd = try .draw(c);
    const sim = try c.sim(.{ .fs = null, .net = null, .yield_per_million = 200_000 });
    switch (sim.run(Crowd.run, .{ sim.io(), &crowd })) {
        .finished => {},
        .failed => |err| return err,
        .deadlock => return error.Deadlock,
        else => return error.Unfinished,
    }
}

test "however senders and readers run at once, what each reader got and missed is all that was sent, each sender's in order" {
    try shakedown.check(testing.allocator, {}, crowdAddsUp, .{ .cases = 500 });
}
