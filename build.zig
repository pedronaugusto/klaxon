const std = @import("std");

/// What a project that depends on klaxon builds: the `klaxon` module, which imports aegis alone.
/// The tests, checks and gate are `dev`'s.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.addModule("klaxon", .{ .root_source_file = b.path("src/klaxon.zig"), .target = target, .optimize = optimize });
    module.addImport("aegis", aegisModule(b, target, optimize));
}

fn aegisModule(p: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Module {
    return p.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis");
}

/// The tests' root, with shakedown from the development graph alone.
fn testModule(b: *std.Build, p: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = p.path("src/klaxon.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "aegis", .module = aegisModule(p, target, optimize) },
            .{ .name = "shakedown", .module = b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown") },
        },
    });
}

/// klaxon's development: its tests and checks under preflight's gate. Run through bay.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Select tests by name");
    const package = b.dependency("klaxon", .{ .target = target, .optimize = optimize });
    const p = package.builder;
    const filters = if (test_filter) |filter| &.{filter} else &.{};
    const tests = b.addTest(.{ .name = "klaxon-tests", .filters = filters, .root_module = testModule(b, p, target, optimize) });
    const check = b.step("check", "Compile the tests without running them");
    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    check.dependOn(&tests.step);
    // A value that owns something, and a bell with nothing to set, do not compile, and say why.
    if (test_filter == null or std.mem.find(u8, "refused", test_filter.?) != null) {
        for (refusals, 0..) |message, case| {
            const rejection_options = b.addOptions();
            rejection_options.addOption(usize, "case", case);
            const refused = b.addObject(.{
                .name = b.fmt("refused-{d}", .{case}),
                .root_module = b.createModule(.{
                    .root_source_file = p.path("src/testing/refused.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{
                        .{ .name = "aegis", .module = aegisModule(p, target, optimize) },
                        .{ .name = "klaxon", .module = package.module("klaxon") },
                    },
                }),
            });
            refused.root_module.addOptions("rejection_options", rejection_options);
            refused.expect_errors = .{ .contains = message };
            test_step.dependOn(&refused.step);
            check.dependOn(&refused.step);
        }
    }
    // The README's examples, run as part of the tests.
    const example = b.addExecutable(.{
        .name = "usage",
        .root_module = b.createModule(.{
            .root_source_file = p.path("examples/usage.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "aegis", .module = aegisModule(p, target, optimize) },
                .{ .name = "klaxon", .module = package.module("klaxon") },
            },
        }),
    });
    const examples = b.step("examples", "Build and run the usage example");
    examples.dependOn(&b.addRunArtifact(example).step);
    test_step.dependOn(examples);
    check.dependOn(&example.step);
    b.getInstallStep().dependOn(&tests.step);
    // A project that depends on klaxon by path, with aegis to fetch: the build a consumer gets.
    tools.preflight.addConsumerCheck(b, p, .{ .package = "klaxon", .program = p.path("ci/consumer.zig") });
    // CI's nightly run fuzzes the properties and runs the tests under ThreadSanitizer. The benchmarks are
    // compiled, and run once each with `--smoke`; `bay bench` times them.
    tools.preflight.addCi(b, p, .{
        .tests = test_step,
        .hardened = .{ .fuzz_step = "test", .tsan_step = "test" },
        .bench = .{
            .programs = &.{.{ .name = "klaxon-bench", .source = "bench/main.zig" }},
            .imports = tools.preflight.Bench.importsFrom(benchImports),
            .target = target,
            .optimize = optimize,
        },
    });
}

/// What the benchmarks import, built for the mode they run in.
fn benchImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const package = b.dependency("klaxon", .{ .target = target, .optimize = optimize });
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "klaxon", .module = package.module("klaxon") },
        .{ .name = "aegis", .module = aegisModule(package.builder, target, optimize) },
    }) catch @panic("OOM");
}

/// How each case of src/testing/refused.zig is refused: the end of the compiler's line.
const refusals = [_][]const u8{
    "the field settings declares release" ++ owns,
    "it declares release" ++ owns,
    "the field key declares deinit" ++ owns,
    "the field key declares deinit" ++ owns,
    "the field keys declares deinit" ++ owns,
    "the field body.owned declares deinit" ++ owns,
    "it declares deinit" ++ owns,
    "it declares moveInto" ++ owns,
    "the field key declares deinit" ++ owns,
    "a bell's context is a pointer to what its call sets, not *const u32",
    "a bell's context is a pointer to what its call sets, not u32",
};

const owns = ", so it owns something, and every reader gets a copy. Send what names it, such as an id";
