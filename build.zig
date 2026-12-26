const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const xml_mod = b.addModule("xml", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
    });

    const root_tests = b.addTest(.{
        .name = "xml-root-tests",
        .root_module = xml_mod,
    });

    const suite_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
        .imports = &.{
            .{ .name = "xml", .module = xml_mod },
        },
    });
    const suite_tests = b.addTest(.{
        .name = "xml-tests",
        .root_module = suite_mod,
    });

    const test_step = b.step("test", "Run pure-Zig XML 1.0 + Namespaces pull parser tests");
    test_step.dependOn(&b.addRunArtifact(root_tests).step);
    test_step.dependOn(&b.addRunArtifact(suite_tests).step);

    const check_step = b.step("check", "Compile the xml module and test suites without running");
    check_step.dependOn(&root_tests.step);
    check_step.dependOn(&suite_tests.step);
    b.default_step = check_step;
}
