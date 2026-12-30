# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-30

### Added

- `klaxon.Broadcast`: a channel on which every reader gets every value sent since it began to read, over a ring the
  caller gives it. The sender never waits, and a reader that fell behind goes on at the oldest value still there.
- `klaxon.Latest`: a channel that holds one value from its start; a reader gets the newest it has not seen, and
  `current` gives it without a reader.
- On both: `send`, `close`, and readers that are plain values, with `receive`, `receiveTimeout` and `take`. What they
  give is a `klaxon.Received`: the value, and in `missed` how many went by before it.
- `klaxon.Bell`: rung at each send and at the close of the channel it is attached to, to wait on several channels at
  once or on a channel beside something else. It bumps an `aegis.Pulse` or makes a call.
- A value whose type owns something (it declares `deinit`, `moveInto` or `release`, itself or in a field) does not
  compile, and the message names the field.
