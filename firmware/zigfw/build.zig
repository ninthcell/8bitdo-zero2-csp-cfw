const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.resolveTargetQuery(.{
        .cpu_arch = .thumb,
        .os_tag = .freestanding,
        .abi = .eabi,
        .cpu_model = .{ .explicit = &std.Target.arm.cpu.cortex_m0 },
    });
    // Firmware is always size/power oriented: default to ReleaseSmall unless -Doptimize is given.
    const optimize = b.option(std.builtin.Optimize, "optimize", "Optimization mode (default small)") orelse .small;

    const exe = b.addExecutable(.{
        .name = "zero2",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .single_threaded = true,
        }),
    });
    exe.setLinkerScript(b.path("link.ld"));
    exe.entry = .{ .symbol_name = "_entry" };
    exe.link_gc_sections = true; // drop unused compiler_rt / std code
    exe.bundle_ubsan_rt = false;
    b.installArtifact(exe);

    const bin = b.addObjCopy(exe.getEmittedBin(), .{ .format = .binary });
    const install_bin = b.addInstallBinFile(bin.getOutput(), "zero2.bin");
    b.getInstallStep().dependOn(&install_bin.step);

    // IPC logger spliced into the stock firmware by tools/instrument.py (analysis aid).
    const iplog = b.addExecutable(.{
        .name = "iplog",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/iplog.zig"),
            .target = target,
            .optimize = optimize,
            .single_threaded = true,
        }),
    });
    iplog.setLinkerScript(b.path("link_iplog.ld"));
    iplog.entry = .{ .symbol_name = "_iplog_table" };
    iplog.link_gc_sections = true;
    iplog.bundle_ubsan_rt = false;
    const iplog_bin = b.addObjCopy(iplog.getEmittedBin(), .{ .format = .binary });
    const iplog_step = b.step("iplog", "Build the stock-firmware IPC logger (zig-out/bin/iplog.bin)");
    iplog_step.dependOn(&b.addInstallBinFile(iplog_bin.getOutput(), "iplog.bin").step);
}
