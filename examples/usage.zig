const std = @import("std");
const aegis = @import("aegis");
const klaxon = @import("klaxon");

pub fn main(init: std.process.Init) !void {
    try usage(init.io);
    try latest(init.io);
    try several(init.io);
}

// --- README:usage ---
const Event = struct { id: u32 };
const Events = klaxon.Broadcast(Event);

/// One of any number of tasks that are told of every event.
fn follow(io: std.Io, from: Events.Reader, told: *u64) std.Io.Cancelable!void {
    var reader = from;
    while (true) {
        const received = reader.receive(io) catch |err| switch (err) {
            error.Closed => return, // and nothing was left
            error.Canceled => |canceled| return canceled,
        };
        // received.value is the event; received.missed is how many went by before it, 0 for a reader that keeps up.
        told.* += received.missed + 1;
    }
}

fn usage(io: std.Io) !void {
    var ring: [64]Event = undefined; // how far a reader may fall behind
    var events: Events = .init(&ring);
    var told: [3]u64 = @splat(0);
    var tasks: std.Io.Group = .init;
    defer tasks.cancel(io);
    for (&told) |*count| try tasks.concurrent(io, follow, .{ io, events.reader(io), count });

    for (0..100) |id| try events.send(io, .{ .id = @intCast(id) }); // waits for nobody
    events.close(io); // the readers take what is left, then end
    try tasks.await(io);
    for (told) |count| std.debug.assert(count == 100);
}
// --- README:usage ---

// --- README:latest ---
const Settings = struct { font_size: u8, dark: bool };
const Current = klaxon.Latest(Settings);

/// One pane of many: drawn as the settings are when it starts, and again when they change.
fn pane(io: std.Io, from: Current.Reader, drawn: *Settings) std.Io.Cancelable!void {
    var reader = from;
    while (true) {
        const received = reader.receive(io) catch |err| switch (err) {
            error.Closed => return,
            error.Canceled => |canceled| return canceled,
        };
        drawn.* = received.value; // of several changes in a row, maybe the newest alone
    }
}

fn latest(io: std.Io) !void {
    var settings: Current = .init(.{ .font_size = 12, .dark = false });
    var drawn: [8]Settings = undefined;
    var panes: std.Io.Group = .init;
    defer panes.cancel(io);
    for (&drawn) |*settings_drawn| try panes.concurrent(io, pane, .{ io, settings.reader(io), settings_drawn });

    var changed = settings.current(io); // no reader needed
    changed.dark = true;
    try settings.send(io, changed);
    settings.close(io);
    try panes.await(io);
    for (drawn) |settings_drawn| std.debug.assert(settings_drawn.dark);
}
// --- README:latest ---

// --- README:several ---
/// Waits on two channels at once, until either is closed.
fn both(io: std.Io, events: *klaxon.Broadcast(u32), level: *klaxon.Latest(u8)) std.Io.Cancelable!void {
    var pulse: aegis.Pulse = .init();
    var event_bell: klaxon.Bell = .bump(&pulse);
    var level_bell: klaxon.Bell = .bump(&pulse);
    events.attach(io, &event_bell);
    defer events.detach(io, &event_bell);
    level.attach(io, &level_bell);
    defer level.detach(io, &level_bell);
    var event_reader = events.reader(io);
    var level_reader = level.reader(io);
    while (true) {
        const seen = pulse.current(); // before the looks: a send after one of them moves the pulse on
        const event = event_reader.take(io) catch |err| switch (err) {
            error.Closed => return std.log.debug("no more events", .{}),
        };
        if (event) |received| std.log.debug("event {d}", .{received.value});
        const change = level_reader.take(io) catch |err| switch (err) {
            error.Closed => return std.log.debug("no more levels", .{}),
        };
        if (change) |received| std.log.debug("level {d}", .{received.value});
        if (event == null and change == null) _ = try pulse.waitPast(io, seen);
    }
}
// --- README:several ---

fn several(io: std.Io) !void {
    var ring: [16]u32 = undefined;
    var events: klaxon.Broadcast(u32) = .init(&ring);
    var level: klaxon.Latest(u8) = .init(0);
    var tasks: std.Io.Group = .init;
    defer tasks.cancel(io);
    try tasks.concurrent(io, both, .{ io, &events, &level });
    try events.send(io, 1);
    try level.send(io, 5);
    events.close(io);
    try tasks.await(io);
}
