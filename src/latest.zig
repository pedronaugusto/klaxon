//! `Latest`: one value, and a reader gets the newest it has not seen.
const std = @import("std");
const Bell = @import("Bell.zig");
const Core = @import("core.zig").Core;
const Io = std.Io;

/// A channel that holds one value, there from the start, for what has a state and not a history: settings, a
/// connection's status, the progress of a download. A reader gets the newest value it has not seen, and
/// `Received.missed` says how many between it skipped. Its first is the value that is there when it begins.
///
/// A `T` is copied to every reader, so it is plain data: one that owns something (it declares `deinit`,
/// `moveInto` or `release`, itself or in a field) does not compile. A pointer, a slice or a handle passes, and
/// who frees what it names is the caller's to settle.
///
/// The channel stays in place, and outlives every call on it: join its senders and readers, then let it go.
pub fn Latest(comptime T: type) type {
    return struct {
        const Self = @This();
        // A ring of one, whose readers begin at the value that is there instead of after it.
        const Channel = Core(T, [1]T);

        /// Private: the channel.
        core: Channel,

        /// A place in what is sent, a plain value: nothing ends it, and a copy is a second reader from the
        /// same place. One task uses one reader.
        pub const Reader = Channel.Reader;

        /// A channel whose value is `value`.
        pub fn init(value: T) Self {
            return .{ .core = .init(.{value}, 1) };
        }

        /// The value now, without a reader. After the close, the last one.
        pub fn current(l: *Self, io: Io) T {
            return l.core.newest(io);
        }

        /// A reader whose first value is the one there now, or a newer.
        pub fn reader(l: *Self, io: Io) Reader {
            return l.core.reader(io, .newest);
        }

        /// Puts `value` in place of the one there, for every reader, and rings the bells. With no reader it
        /// succeeds. It waits for no reader and is no cancelation point: a canceled task that sends is canceled
        /// at its next wait.
        pub fn send(l: *Self, io: Io, value: T) error{Closed}!void {
            return l.core.send(io, value);
        }

        /// Ends the channel, from any side: a reader takes the value if it has not seen it, then gets
        /// `error.Closed`, as a `send` does. It rings the bells. A second close does nothing.
        pub fn close(l: *Self, io: Io) void {
            l.core.close(io);
        }

        /// Hangs `bell` on the channel: it is rung at each send and at the close from here on. It stays in
        /// place until `detach`.
        pub fn attach(l: *Self, io: Io, bell: *Bell) void {
            l.core.attach(io, bell);
        }

        /// Takes `bell` off the channel it hangs on. Once this returns no ring is under way and none will
        /// come: the bell and what it points to may go.
        pub fn detach(l: *Self, io: Io, bell: *Bell) void {
            l.core.detach(io, bell);
        }
    };
}
