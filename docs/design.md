# Architecture

klaxon answers one question: how does one task tell many what happened, or what is so now. Its runtime closure is
klaxon → aegis → std. It allocates nothing, starts no task and calls the system only through the caller's `Io`.

This describes the implementation in this repository. Change it with the code when a rule changes.

## Module

One module, `klaxon`, root `src/klaxon.zig`. Its files, each importing only those before it:

- `src/plain.zig`: which types may be sent.
- `src/Bell.zig`: what a ring does, a bump or a call.
- `src/Bells.zig`: the bells that hang on one channel, a list through the bells themselves.
- `src/core.zig`: the channel, and its reader.
- `src/broadcast.zig`, `src/latest.zig`: what a user makes. They add no rule but where a reader begins.

## One core

A channel is slots, a 64-bit count of the values sent, whether it is closed, and a list of bells, all under one
`aegis.BlockingGuarded`; and an `aegis.Pulse` beside it, which readers wait on. The lock's waiters sleep, since a value
may be long to copy and a bell may be a system call.

The value sent as number n goes into slot n modulo the number of slots. A reader is the number of the next value it
wants. Where that number is the count, nothing is there yet. Where it is further behind the count than there are
slots, the value is gone: the reader goes on at the oldest still there, and `missed` is the distance.

A `Latest` is a ring of one slot whose readers begin at the value that is there, where a `Broadcast`'s begin after it.
They are two types because their users ask different things: a `Latest` holds its slot itself, has a value from the
start, and says what it is without a reader.

The channel does not know its readers. So none has to be ended, a copy of one is a second reader, and a `send` costs the
same with any number of them, but for the wakes.

## The wait

`receive` reads the pulse's generation, then looks, then waits past the generation it read:

1. A value sent before the look is found by it.
2. A value sent after the look bumps the pulse past what was read, so the wait returns at once, or is woken.

The sender bumps after it has let go of the lock, so a reader that wakes does not wait for it. The order is value,
count, bells, unlock, bump: a reader that sees the new generation finds the value.

A reader takes only in the look, never in the wait. So a receive that is canceled or timed out took nothing. A
receive with a timeout looks once before it reads the clock, and gives a value that is there whatever the timeout.

The generation has 32 bits. A reader between its look and its wait while exactly 2^32 sends are made would sleep on
until the next one. The count has 64 bits, and at a send every nanosecond is run through in 584 years; the code stops
there rather than wrap.

## Cancelation

Only the wait is a cancelation point. The lock is taken without one, so `send`, `close`, `take`, `attach` and `detach`
do what they say whether or not the task is being canceled, and the cancel lands at the task's next wait. A sender
that is being canceled has therefore told every reader and rung every bell, or was refused by a closed channel and
told none.

The price is a loop that always finds a value: it is never canceled in `receive`, and asks `io.checkCancel()` itself.

## Bells

Bells are rung under the channel's lock, at each send and once at the close. `detach` takes the same lock, so when it
returns no ring is under way and none will come, and the bell and what it points to may go. Rung outside the lock,
`detach` would have to wait for the ring under way.

What a bell costs falls on its own channel's senders and readers: a futex wake, or what its call does. A channel with
none walks an empty list.

A call gets no `Io` and returns nothing: it sets something and comes back. A call that used a channel would wait for
the lock its own sender holds, or, with two channels that ring into each other, each for the other's. Nothing checks
this. It shows as a deadlock.

A bell says that there may be something, not what. Whoever hung it looks with `take`, once after `attach` too, since a
value sent before was not rung for. The end of a channel is found the same way: `take` answers `error.Closed`.

## What may be sent

A value is copied into its slot, and out of it for each reader. A ring that writes over its oldest value cannot ask
who still uses it. So a value is plain data, and a type that declares `deinit`, `moveInto` or `release` is refused,
wherever in the value it stands: a field, an optional, an array, an error union or a union's payload. A counted handle
is refused for the same reason: a copy of one took no reference.

What a pointer points at is not looked at: nothing in a pointer's type says who frees it. A type that owns something
under other names passes too. The check is a help and not a proof.

## What it does not do

- **Count its readers.** Each would become something to end, and one forgotten would keep the count wrong. A program
  that stops making news nobody reads counts its own.
- **Wait for its slowest reader.** One slow reader would stop the rest. Where nothing may be lost, each reader has a
  queue of its own, and the sender waits where that queue is full.
- **Fail a `send` that nobody hears.** That is the normal state of a program that starts or ends.
