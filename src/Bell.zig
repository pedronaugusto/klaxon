//! A bell, rung at each send of a channel and at its close: how a task waits on several channels at once, or on
//! a channel beside something else.
//!
//! ```zig
//! var pulse: aegis.Pulse = .init();
//! var bell: klaxon.Bell = .bump(&pulse);
//! events.attach(io, &bell);
//! defer events.detach(io, &bell);
//! while (true) {
//!     const seen = pulse.current();
//!     // Look at every reader with `take`, and go on where one had something.
//!     _ = try pulse.waitPast(io, seen);
//! }
//! ```
//!
//! A bell belongs to whoever waits, and hangs on one channel at a time: one for each channel, and any number of
//! them may bump one pulse. It stays in place, and what it points to alive, until `detach` has returned: no ring
//! is under way then, and none will come. A ring says that there may be something, never what: look with `take`
//! once the bell is attached, since a value sent before was not rung for.
const std = @import("std");
const aegis = @import("aegis");
const Io = std.Io;

const Bell = @This();

/// Private: what a ring does.
rings: Rings,
/// Private: the next bell of the channel this one hangs on, under that channel's lock.
next: ?*Bell = null,
/// Private: whether it hangs on a channel, under that channel's lock.
attached: bool = false,

/// Private: what `Bell.rings` holds.
pub const Rings = union(enum) {
    pulse: *aegis.Pulse,
    call: Call,
};

/// Private: a function and what it is called with, both of `Bell.call`'s making.
pub const Call = struct {
    context: *anyopaque,
    run: *const fn (context: *anyopaque) void,
};

/// A bell that bumps `pulse`.
pub fn bump(pulse: *aegis.Pulse) Bell {
    return .{ .rings = .{ .pulse = pulse } };
}

/// A bell that calls `function(context)`, `context` a pointer.
///
/// The call is made under the channel's lock, on the sender's task or the closer's. It sets something and comes
/// back: it waits for nothing, and uses no channel, neither this one nor another. On its own it would wait for
/// the lock its sender holds, and two channels that ring into each other would wait for each other.
pub fn call(context: anytype, comptime function: fn (context: @TypeOf(context)) void) Bell {
    const Context = @TypeOf(context);
    comptime {
        const info = @typeInfo(Context);
        if (info != .pointer or info.pointer.size != .one or info.pointer.attrs.@"const") @compileError("klaxon: a bell's context is a pointer to what its call sets, not " ++ @typeName(Context));
    }
    const typed = struct {
        fn run(erased: *anyopaque) void {
            const own: Context = @ptrCast(@alignCast(erased)); // safe: `call` stores this function beside a Context alone
            function(own);
        }
    };
    return .{ .rings = .{ .call = .{ .context = context, .run = typed.run } } };
}

/// Private: the channel's, which holds its lock.
pub fn ring(bell: *const Bell, io: Io) void {
    switch (bell.rings) {
        .pulse => |pulse| pulse.bump(io),
        .call => |to| to.run(to.context),
    }
}
