//! klaxon's benchmarks: what it costs one task to tell 1, 8 and 64 readers, on each channel. A unit is one value
//! sent, and a batch ends when every reader has had its last value, so a batch counts the sends and the time the
//! slowest reader takes to come after them; a reader that falls behind misses values, as in any program. `bay bench`
//! runs them in ReleaseFast and writes one JSON line per row to stdout; `bay test` runs each row once with
//! `--smoke`. Timings are taken by hand, never in CI. `zig-out/bench/klaxon-bench <row prefix>` runs the rows whose
//! name starts with the prefix.
const std = @import("std");
const aegis = @import("aegis");
const klaxon = @import("klaxon");
const shakedown = @import("shakedown");
const provenance = @import("preflight_bench_options");
const Io = std.Io;

const WorkloadError = error{Closed} || Io.Cancelable || Io.ConcurrentError;
const Row = shakedown.bench.Row(Bench, WorkloadError);

const Value = struct {
    number: u64,
    /// The batch's last, which every reader answers. It is never written over before they have: the next batch
    /// waits for them.
    last: bool,
};

const Bench = struct {
    io: Io,
    ring: [1024]Value = undefined,
    broadcast: klaxon.Broadcast(Value) = undefined,
    latest: klaxon.Latest(Value) = undefined,
    readers: Io.Group = .init,
    /// How many readers have had the batch's last value.
    answered: aegis.Atomic(Answers) = .init(.fromRaw(0)),
    /// Bumped by the last of them.
    done: aegis.Pulse = .init(),

    const Answers = aegis.units.Count(Bench, u32);
};

const Kind = enum { broadcast, latest };

/// One sender and `readers` readers, each a task that lives as long as the row.
fn Telling(comptime kind: Kind, comptime readers: u32) type {
    return struct {
        const Reader = switch (kind) {
            .broadcast => klaxon.Broadcast(Value).Reader,
            .latest => klaxon.Latest(Value).Reader,
        };

        fn setup(b: *Bench) WorkloadError!void {
            switch (kind) {
                .broadcast => b.broadcast = .init(&b.ring),
                .latest => b.latest = .init(.{ .number = 0, .last = false }),
            }
            b.readers = .init;
            errdefer b.readers.cancel(b.io);
            const channel = &@field(b, @tagName(kind));
            for (0..readers) |_| try b.readers.concurrent(b.io, read, .{ b, channel.reader(b.io) });
        }

        fn teardown(b: *Bench) WorkloadError!void {
            @field(b, @tagName(kind)).close(b.io);
            try b.readers.await(b.io);
        }

        fn read(b: *Bench, from: Reader) Io.Cancelable!void {
            var reader = from;
            while (true) {
                const received = reader.receive(b.io) catch |err| switch (err) {
                    error.Closed => return,
                    error.Canceled => |canceled| return canceled,
                };
                std.mem.doNotOptimizeAway(received.value.number);
                if (!received.value.last) continue;
                const before = b.answered.fetchAddWrapping(.fromRaw(1), .acq_rel);
                if (before.eql(.fromRaw(readers - 1))) b.done.bump(b.io);
            }
        }

        fn tell(b: *Bench, units: u64) WorkloadError!void {
            b.answered.store(.fromRaw(0), .monotonic);
            const seen = b.done.current();
            const channel = &@field(b, @tagName(kind));
            var number: u64 = 1;
            while (number <= units) : (number += 1) try channel.send(b.io, .{ .number = number, .last = number == units });
            _ = try b.done.waitPast(b.io, seen);
        }
    };
}

fn row(comptime kind: Kind, comptime readers: u32) Row {
    const telling = Telling(kind, readers);
    return .{
        .name = std.fmt.comptimePrint("{t}/{d}-readers", .{ kind, readers }),
        .unit = "value sent",
        .run = telling.tell,
        .fixture = .{ .lifetime = .row, .setup = telling.setup, .teardown = telling.teardown },
    };
}

const rows = [_]Row{
    row(.broadcast, 1),
    row(.broadcast, 8),
    row(.broadcast, 64),
    row(.latest, 1),
    row(.latest, 8),
    row(.latest, 64),
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = try shakedown.bench.Options.fromArguments(args[1..]);
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buffer);
    var b: Bench = .{ .io = init.io };
    try shakedown.bench.run(WorkloadError, init.gpa, init.io, &stdout.interface, &b, &rows, .{ .commit = provenance.commit, .cpu = provenance.cpu, .os = provenance.os }, options);
    try stdout.interface.flush();
}
