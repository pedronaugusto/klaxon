//! klaxon: one task tells many readers, over any `std.Io`.
//!
//! - `Broadcast`: every reader gets every value sent since it began to read.
//! - `Latest`: one value, and a reader gets the newest it has not seen.
//! - `Bell`: rung at each send and at the close, to wait on several channels
//!   at once, or on a channel beside something else.
//!
//! A sender never waits for a reader. One that fell behind is told how many
//! values went by, in `Received.missed`.
const std = @import("std");

pub const Broadcast = @import("broadcast.zig").Broadcast;
pub const Latest = @import("latest.zig").Latest;
pub const Bell = @import("Bell.zig");
pub const Received = @import("core.zig").Received;

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
}
