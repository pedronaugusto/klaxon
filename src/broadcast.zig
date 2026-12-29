//! `Broadcast`: every reader gets every value sent since it began to read.
const std = @import("std");
const aegis = @import("aegis");
const Bell = @import("Bell.zig");
const Core = @import("core.zig").Core;
const Io = std.Io;

/// A channel on which every reader gets every value sent since it began to read, in the order they were sent.
/// Any number of tasks send, and any number read.
///
/// The ring is the caller's, and its length is how far a reader may fall behind: the sender never waits, and
/// writes over the oldest value. A reader that fell further behind goes on at the oldest still there, and
/// `Received.missed` says how many went by.
///
/// A `T` is copied to every reader, so it is plain data: one that owns something (it declares `deinit`,
/// `moveInto` or `release`, itself or in a field) does not compile. A pointer, a slice or a handle passes, and
/// who frees what it names is the caller's to settle.
///
/// The channel stays in place, and outlives every call on it: join its senders and readers, then let it go.
pub fn Broadcast(comptime T: type) type {
    return struct {
        const Self = @This();
        const Channel = Core(T, []T);

        /// Private: the channel.
        core: Channel,

        /// A place in what is sent, a plain value: nothing ends it, and a copy is a second reader from the
        /// same place. One task uses one reader.
        pub const Reader = Channel.Reader;

        /// A channel over `ring`, which holds at least one value and is the channel's until it is let go. What
        /// is in it is not read.
        pub fn init(ring: []T) Self {
            aegis.assert.invariant(ring.len > 0, "a broadcast's ring holds at least one value");
            return .{ .core = .init(ring, 0) };
        }

        /// A reader of what is sent from here on.
        pub fn reader(b: *Self, io: Io) Reader {
            return b.core.reader(io, .next);
        }

        /// Sends `value` to every reader, and rings the bells. With no reader it succeeds. It waits for no
        /// reader and is no cancelation point: a canceled task that sends is canceled at its next wait.
        pub fn send(b: *Self, io: Io, value: T) error{Closed}!void {
            return b.core.send(io, value);
        }

        /// Ends the channel, from any side: a reader takes what is left, then gets `error.Closed`, as a `send`
        /// does. It rings the bells. A second close does nothing.
        pub fn close(b: *Self, io: Io) void {
            b.core.close(io);
        }

        /// Hangs `bell` on the channel: it is rung at each send and at the close from here on. It stays in
        /// place until `detach`.
        pub fn attach(b: *Self, io: Io, bell: *Bell) void {
            b.core.attach(io, bell);
        }

        /// Takes `bell` off the channel it hangs on. Once this returns no ring is under way and none will
        /// come: the bell and what it points to may go.
        pub fn detach(b: *Self, io: Io, bell: *Bell) void {
            b.core.detach(io, bell);
        }
    };
}
