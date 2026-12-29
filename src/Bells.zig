//! The bells that hang on one channel: a list through the bells themselves, so attaching one allocates
//! nothing. Whoever calls holds the channel's lock.
const std = @import("std");
const aegis = @import("aegis");
const Bell = @import("Bell.zig");
const Io = std.Io;

const Bells = @This();

/// The bell hung last.
first: ?*Bell = null,

/// Hangs `bell`, which hangs nowhere.
pub fn attach(bells: *Bells, bell: *Bell) void {
    aegis.assert.invariant(!bell.attached, "a bell hangs on one channel at a time, once");
    bell.next = bells.first;
    bell.attached = true;
    bells.first = bell;
}

/// Takes `bell` off this list, where it hangs.
pub fn detach(bells: *Bells, bell: *Bell) void {
    var link: *?*Bell = &bells.first;
    while (link.*) |hung| : (link = &hung.next) {
        if (hung != bell) continue;
        link.* = bell.next;
        bell.next = null;
        bell.attached = false;
        return;
    }
    aegis.assert.never("a bell is detached from the channel it hangs on");
}

/// Rings each, the one hung last first.
pub fn ring(bells: *const Bells, io: Io) void {
    var next = bells.first;
    while (next) |bell| : (next = bell.next) bell.ring(io);
}
