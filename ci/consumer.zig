//! What a project that depends on klaxon and nothing else writes. Built by `zig build check-consumer` with no
//! packages to fetch beyond aegis, so klaxon's build.zig works without any of its development's packages.
const std = @import("std");
const klaxon = @import("klaxon");

const Rings = struct {
    count: u32 = 0,

    fn add(rings: *Rings) void {
        rings.count += 1;
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var ring: [4]u32 = undefined;
    var numbers: klaxon.Broadcast(u32) = .init(&ring);
    var level: klaxon.Latest(u32) = .init(1);
    var rings: Rings = .{};
    var bell: klaxon.Bell = .call(&rings, Rings.add);
    numbers.attach(io, &bell);
    defer numbers.detach(io, &bell);
    var number = numbers.reader(io);
    var latest = level.reader(io);
    try numbers.send(io, 7);
    const received: klaxon.Received(u32) = try number.receive(io);
    std.debug.assert(received.value == 7);
    std.debug.assert((try latest.receive(io)).value == level.current(io));
    std.debug.assert(rings.count == 1);
}
