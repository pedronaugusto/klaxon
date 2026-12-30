# klaxon

klaxon tells many tasks what one task has to say, in Zig, over any `std.Io`. It has two channels. On a `Broadcast`
every reader gets every value sent since it began to read: events, log lines, what a file watcher saw. A `Latest` holds
one value, and a reader gets the newest it has not seen: settings, a connection's status, the progress of a download.
std's `Io.Queue` stays the queue where each item has one taker.

The sender never waits for a reader. One that is too slow for a `Broadcast` loses the oldest values and is told how many
went by, so a channel is not for news of which nothing may be lost.

## Install

Requires Zig 0.17.1. Fetch with `zig fetch --save "git+https://github.com/pedronaugusto/klaxon#v0.1.0"`, then
obtain the `klaxon` module through `b.dependency` and add it to your module's imports. It depends on
[aegis](https://github.com/pedronaugusto/aegis) alone, a std-only library of checked types. See
[the design](docs/design.md) for how the two channels stand on one core and why the rules are as they are.

## Limits

- **Values are plain data.** A value is copied to every reader, so a type that owns something does not compile: one that
  declares `deinit`, `moveInto` or `release`, itself or in a field, an optional, an array or a union's payload. The
  message names the field. A bare pointer, slice or handle passes, since nothing in its type says who frees it.
- **Nothing may be lost?** Give each reader a `std.Io.Queue` of its own. klaxon has no channel that waits for its
  slowest reader.
- **A channel stays in place** and outlives every call on it: join its senders and readers, then let it go.
- **A `T` is copied under the channel's lock.** Send an id of what is large.
- **The word a reader waits on has 32 bits.** One that is held up between its look and its wait for exactly 2^32 sends
  sleeps on until the next. The count of what was sent has 64.

## Stability

klaxon is 0.x and tracks Zig 0.17.x. A breaking change comes only in a minor release (0.1 to 0.2), with a CHANGELOG
entry saying what changed and what to write instead; a patch release never breaks.

## Usage

The ring of a `Broadcast` is the caller's memory, and its length is how far a reader may fall behind:

<!-- BEGIN GENERATED zig build docs -- usage -->
```zig
const klaxon = @import("klaxon");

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
```
<!-- END GENERATED -->

A `Latest` has its value from the start, and holds it itself. Many tasks told that a setting changed:

<!-- BEGIN GENERATED zig build docs -- latest -->
```zig
const klaxon = @import("klaxon");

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
```
<!-- END GENERATED -->

A reader is a place in what was sent, and a plain value. The channel does not know its readers, so none has to be
ended, one that is dropped costs nothing, and a copy is a second reader from the same place. One task uses one reader.

To tell many tasks what a file watcher saw, send an id or a copied path (a `[256]u8` and a length, say), never an event
whose path lives only until the watcher is asked again.

## Rules

| Question | Answer |
|---|---|
| A slow reader | The sender never waits. The reader's next value is the oldest still there, or the newest on a `Latest`, and `missed` says how many went by |
| No reader | `send` succeeds. A `Broadcast` keeps nothing for a reader that begins later; a `Latest` gives it the value at once |
| The end | `close`, from any side, and a second one does nothing. A reader takes what is left, then gets `error.Closed`, and so does every `send` after it |
| Canceled, or timed out | The receive took nothing, and the next one gets the value |
| Where a cancel lands | In a receive that waits. Never in `send`, in `take`, or in a receive that finds a value: a loop that always finds one asks `io.checkCancel()` itself |
| Memory | None is allocated |

## Waiting on several things

**A deadline.** `receiveTimeout(io, timeout)` takes any `std.Io.Timeout`.

**Several channels.** A `Bell` is rung at each send of the channel it hangs on, and at its close. It belongs to
whoever waits and stays in place until `detach`; one for each channel, all bumping one `aegis.Pulse`. The task sleeps
only when no channel had anything, and past the generation it read before it looked, so a send in between does not
leave it asleep:

<!-- BEGIN GENERATED zig build docs -- several -->
```zig
const aegis = @import("aegis");
const klaxon = @import("klaxon");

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
```
<!-- END GENERATED -->

Every channel is looked at each time round, so a busy one does not starve the others, and a value is taken only to be
handled: nothing is lost with a wait that was given up. Where one channel may end before the other, stop looking at the
one that said `error.Closed` and go on with the rest.

**A socket, a process, a signal.** A bell can make a call instead: `.call(context, function)`. With
[reactor](https://github.com/pedronaugusto/reactor), which klaxon does not depend on and this example needs, the call
rings a `Wake`, and `waitAny` waits on it beside a descriptor:

```zig
var wake: reactor.Wake = try .init(io);
defer wake.deinit(io);
var bell: klaxon.Bell = .call(&wake, reactor.Wake.signal);
events.attach(io, &bell);
defer events.detach(io, &bell);
while (true) {
    while (try reader.take(io)) |received| try handle(received.value);
    if (try reactor.waitAny(io, &.{ .{ .wake = &wake }, .{ .readable = socket } }, .none) == 1) try answer(socket);
}
```

The call is made under the channel's lock, by the task that sends or closes. It sets something and comes back: it waits
for nothing and uses no channel, neither this one nor another, or it waits for a lock that is never let go. Once
`detach` has returned no ring is under way and none will come, so the bell and what it points to may go.

**`std.Io.Select`** is enough where each branch may be a task of its own and the first answer ends the wait: a value or
a shutdown, whichever comes first. A receive that is canceled there took nothing. One that got its value first has put
it in the select's queue, so end the select with `cancel()`, called until it gives null, and not `cancelDiscard()`.

## API

| Call | Does |
|---|---|
| `Broadcast(T).init(ring)` | A channel over the caller's slice, which holds at least one value |
| `Latest(T).init(value)`, `latest.current(io)` | A channel with its first value; the value now, without a reader |
| `channel.reader(io)` | A reader: of what is sent from here on, or of the value there now and what follows |
| `channel.send(io, value)` | Tells every reader. `error.Closed` is its only error |
| `channel.close(io)` | Ends the channel |
| `channel.attach(io, &bell)`, `channel.detach(io, &bell)` | Hangs a bell on the channel; takes it off |
| `reader.receive(io)` | Waits for the next value: `error.Closed`, `error.Canceled` |
| `reader.receiveTimeout(io, timeout)` | As `receive`, or `error.Timeout`. A value that is there is given whatever the timeout |
| `reader.take(io)` | The next value if there is one now, or null, or `error.Closed` |
| `Received(T)` | `value`, and `missed`: how many went by between the reader's last value and this one |
| `Bell.bump(&pulse)`, `Bell.call(context, function)` | A bell that bumps an `aegis.Pulse`; one that calls `function(context)`, `context` a pointer |

## Scope

- No count of the readers: it would make each something to end.
- No reader of a `Broadcast` that begins at what was sent before it.
- No change of a `Latest` by a function of its old value. With one sender that is `current`, then `send`.
- No sending from a thread without an `Io`, nor from a signal handler.
- No channel between processes.

## Platforms

Whatever Zig's `std.Io` runs on. CI builds the tests for Linux (x86_64, aarch64, x86 and riscv64), macOS and Windows
(x86_64 and aarch64), FreeBSD (x86_64 and aarch64), OpenBSD (aarch64) and NetBSD (x86_64).

## Testing

`bay test` runs the suite, the usage example and each benchmark once. Sends, receives, closes, bells hung and taken off,
and cancels run on a simulated `Io` in every order of their steps, up to two preemptions a run. Properties hold any
calls to a model, a list of all that was sent and each reader's place in it: the values and `missed` add up to it, and
so they do for any number of senders and readers at once. `bay test --fuzz` searches the properties further. Types that
own something are refused in programs that must not compile.
[shakedown](https://github.com/pedronaugusto/shakedown) is a dev dependency only, for the simulation, the properties
and the benchmarks.

`bay bench` times one sender with 1, 8 and 64 readers on each channel, in ReleaseFast; CI times nothing.

## Licence

MIT. See [LICENSE](LICENSE).
