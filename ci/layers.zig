//! Source layers, lowest first. Every production source has one place.
const gantry = @import("gantry");

pub const layers: []const gantry.rules.Layer = &.{
    .{ .name = "values", .patterns = &.{"src/plain.zig"} },
    .{ .name = "bell", .patterns = &.{"src/Bell.zig"} },
    .{ .name = "bells", .patterns = &.{"src/Bells.zig"} },
    .{ .name = "core", .patterns = &.{"src/core.zig"} },
    .{ .name = "channels", .patterns = &.{ "src/broadcast.zig", "src/latest.zig" } },
    .{ .name = "public", .patterns = &.{"src/klaxon.zig"} },
};

pub const entries: []const []const u8 = &.{};

pub const modules: []const gantry.NamedModule = &.{
    .{ .name = "klaxon", .path = "src/klaxon.zig", .from = "src/testing/refused.zig" },
};

const package_references = [_]gantry.rules.ReferenceRule{
    .{
        .name = "named dependencies",
        .unresolved_only = true,
        // shakedown is the tests' alone: ci/preflight.json names it a test dependency.
        .except_targets = &.{ "std", "aegis", "builtin", "shakedown", "rejection_options" },
    },
    .{ .name = "source siblings", .suffix = ".zig", .relative = true, .except_targets = &.{"src/**"} },
};

/// Another package is reached through its module name, never by a path into it.
pub const references: []const gantry.rules.ReferenceRule = &package_references;

/// Every production source, so a file added without a layer is refused.
pub const required = [_][]const u8{
    "src/plain.zig",
    "src/Bell.zig",
    "src/Bells.zig",
    "src/core.zig",
    "src/broadcast.zig",
    "src/latest.zig",
    "src/klaxon.zig",
};
