//! Programs that must not compile: values that own something, on either channel, and bells whose call could set
//! nothing. What each case is refused with is in build.zig.
const aegis = @import("aegis");
const klaxon = @import("klaxon");
const options = @import("rejection_options");

fn forget(_: *u32) void {}
fn look(_: *const u32) void {}
fn ignore(_: u32) void {}

const Shared = aegis.Shared(u32, forget);
const Owned = aegis.own.Owned(u32, forget);
const Key = aegis.Secret([32]u8);

const Ends = struct {
    pub fn deinit(_: *@This()) void {}
};
const Moves = struct {
    pub fn moveInto(_: *@This(), _: *@This()) void {}
};

export fn refused() usize {
    return switch (options.case) {
        0 => @sizeOf(klaxon.Broadcast(struct { id: u32, settings: Shared })),
        1 => @sizeOf(klaxon.Latest(Shared)),
        2 => @sizeOf(klaxon.Broadcast(struct { key: Key })),
        3 => @sizeOf(klaxon.Broadcast(struct { key: ?aegis.SecretBytes })),
        4 => @sizeOf(klaxon.Broadcast(struct { keys: [2]Key })),
        5 => @sizeOf(klaxon.Broadcast(struct { id: u32, body: union(enum) { none, owned: Owned } })),
        6 => @sizeOf(klaxon.Broadcast(Ends)),
        7 => @sizeOf(klaxon.Broadcast(Moves)),
        8 => @sizeOf(klaxon.Latest(struct { key: error{Missing}!Key })),
        9 => made: {
            const set: u32 = 0;
            const bell: klaxon.Bell = .call(&set, look);
            break :made @intFromBool(bell.attached);
        },
        10 => made: {
            const bell: klaxon.Bell = .call(@as(u32, 0), ignore);
            break :made @intFromBool(bell.attached);
        },
        else => unreachable,
    };
}
