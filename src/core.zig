//! What `Broadcast` and `Latest` are both made of: the slots, how many values were sent, the pulse a reader
//! waits on and the bells, and a reader as a place in the count.
const std = @import("std");
const aegis = @import("aegis");
const Bell = @import("Bell.zig");
const Bells = @import("Bells.zig");
const plain = @import("plain.zig");
const assert = aegis.assert;
const Io = std.Io;

/// What a reader is given: a value, and how many it will never get.
pub fn Received(comptime T: type) type {
    return struct {
        /// The next value for the reader.
        value: T,
        /// The values between the reader's last and this one, which were gone before it came for them.
        missed: u64,
    };
}

/// A channel of `T` over `Slots`: a slice, the caller's memory, or an array, which the channel holds itself.
pub fn Core(comptime T: type, comptime Slots: type) type {
    plain.require(T);
    return struct {
        const Self = @This();

        /// Private: all but the pulse, under one lock. Its waiters sleep, since a copy of a `T` may be long and
        /// a bell may be a system call.
        state: aegis.BlockingGuarded(State),
        /// Private: bumped after each send and after the close.
        changed: aegis.Pulse = .init(),

        /// A place in the count of values sent: the first is at 0. 64 bits are not run through: a value every
        /// nanosecond takes 584 years.
        pub const Place = aegis.units.Count(Self, u64);
        const one: Place = .fromRaw(1);

        /// Private: what `Core.state` guards.
        pub const State = struct {
            slots: Slots,
            /// How many were sent, which is the next one's place.
            sent: Place,
            closed: bool = false,
            bells: Bells = .{},

            fn slot(s: *State, place: Place) *T {
                const turn = place.rem(s.slots.len) catch assert.never("a channel has a slot");
                return &s.slots[aegis.int.narrow(usize, turn.raw()) orelse assert.never("a remainder by a length fits its type")];
            }

            /// The place of the oldest value still there, or of the next where there is none.
            fn oldest(s: *const State) Place {
                const kept: Place = .fromRaw(s.slots.len);
                if (s.sent.compare(kept) != .gt) return .fromRaw(0);
                return s.sent.sub(kept) catch assert.never("more were sent than are kept");
            }
        };

        /// Which value a new reader's first is.
        pub const Start = enum { next, newest };

        /// `sent` of the values are in `slots` already.
        pub fn init(slots: Slots, sent: u64) Self {
            return .{ .state = .init(.{ .slots = slots, .sent = .fromRaw(sent) }) };
        }

        pub fn reader(core: *Self, io: Io, start: Start) Reader {
            var held = core.state.acquireUncancelable(io);
            defer held.deinit(io);
            const sent = held.value().sent;
            return .{ .core = core, .next = switch (start) {
                .next => sent,
                .newest => sent.sub(one) catch assert.never("a channel read from its newest value has one"),
            } };
        }

        pub fn send(core: *Self, io: Io, value: T) error{Closed}!void {
            {
                var held = core.state.acquireUncancelable(io);
                defer held.deinit(io);
                const state = held.value();
                if (state.closed) return error.Closed;
                state.slot(state.sent).* = value;
                state.sent = state.sent.add(one) catch assert.never("2^64 values are never sent");
                state.bells.ring(io);
            }
            core.changed.bump(io);
        }

        pub fn close(core: *Self, io: Io) void {
            {
                var held = core.state.acquireUncancelable(io);
                defer held.deinit(io);
                const state = held.value();
                if (state.closed) return;
                state.closed = true;
                state.bells.ring(io);
            }
            core.changed.bump(io);
        }

        pub fn attach(core: *Self, io: Io, bell: *Bell) void {
            var held = core.state.acquireUncancelable(io);
            defer held.deinit(io);
            held.value().bells.attach(bell);
        }

        pub fn detach(core: *Self, io: Io, bell: *Bell) void {
            // The lock every ring is made under: held here, no ring is under way.
            var held = core.state.acquireUncancelable(io);
            defer held.deinit(io);
            held.value().bells.detach(bell);
        }

        /// The value sent last, of a channel that has had one from its start.
        pub fn newest(core: *Self, io: Io) T {
            var held = core.state.acquireUncancelable(io);
            defer held.deinit(io);
            const state = held.value();
            return state.slot(state.sent.sub(one) catch assert.never("a channel asked for its newest value has one")).*;
        }

        /// A place in what the channel sends. It is a plain value: the channel does not know it, so there is
        /// nothing to end, and a copy is a second reader from the same place. One task uses one reader. The
        /// channel stays in place, and outlives every call on its readers.
        pub const Reader = struct {
            /// Private: the channel.
            core: *Self,
            /// Private: the place of the next value to get.
            next: Place,

            /// The channel is closed, and nothing is left for this reader.
            pub const TakeError = error{Closed};
            /// As `TakeError`, or canceled while it waited.
            pub const ReceiveError = TakeError || Io.Cancelable;
            /// As `ReceiveError`, or nothing came in time.
            pub const ReceiveTimeoutError = error{Timeout} || ReceiveError;

            /// The next value if there is one now, or null. `error.Closed` once the channel is closed and what
            /// was left has been taken. It is no cancelation point.
            pub fn take(r: *Reader, io: Io) TakeError!?Received(T) {
                var held = r.core.state.acquireUncancelable(io);
                defer held.deinit(io);
                const state = held.value();
                if (r.next.eql(state.sent)) {
                    if (state.closed) return error.Closed;
                    return null;
                }
                const oldest = state.oldest();
                const place = if (r.next.compare(oldest) == .lt) oldest else r.next;
                const missed = place.sub(r.next) catch assert.never("a reader goes forward");
                r.next = place.add(one) catch assert.never("a place before the next one sent has one after it");
                return .{ .value = state.slot(place).*, .missed = missed.raw() };
            }

            /// Waits for the next value. `error.Closed` once the channel is closed and what was left has been
            /// taken.
            ///
            /// It is a cancelation point only where it waits. Canceled, it took nothing, and the next call gets
            /// the value. A loop that always finds a value is never canceled here: it asks `io.checkCancel()`.
            pub fn receive(r: *Reader, io: Io) ReceiveError!Received(T) {
                // Read before each look: what is sent after the look moves the pulse past it, and the wait
                // returns at once.
                var seen = r.core.changed.current();
                while (true) {
                    if (try r.take(io)) |received| return received;
                    seen = try r.core.changed.waitPast(io, seen);
                }
            }

            /// As `receive`, giving up with `error.Timeout` once `timeout` has passed with nothing there. It
            /// took nothing then, and the next call gets the value. A value that is there is given whatever the
            /// timeout.
            pub fn receiveTimeout(r: *Reader, io: Io, timeout: Io.Timeout) ReceiveTimeoutError!Received(T) {
                var seen = r.core.changed.current();
                if (try r.take(io)) |received| return received;
                const deadline = aegis.units.clampTimeout(timeout).toDeadline(io);
                while (true) {
                    seen = try r.core.changed.waitPastTimeout(io, seen, deadline);
                    if (try r.take(io)) |received| return received;
                }
            }
        };
    };
}
