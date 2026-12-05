const std = @import("std");
const B = std.Build;
const Path = B.LazyPath;
const Args = []const []const u8;
const version = std.SemanticVersion{ .major = 1, .minor = 0, .patch = 1 };
const shared = "external/m-bootloader/";
const wl = "tools/wl82_mflr/";
const br = "tools/br25_mflr/";
const ro = [_][]const u8{ "-DLOADER_READ_ONLY=1", "-DLOADER_RUN_APP=1", "-DLOADER_WRITE_GATE=0", "-I" ++ shared ++ "include" };
const libs = [_][]const u8{ "-lwinmm", "-luser32", "-lgdi32", "-lcfgmgr32", "-lsetupapi", "-lcomdlg32", "-ladvapi32" };
const modules = [_][]const u8{ "--dep", "feribot", "-Mroot=tools/looper/midi_ping.zig", "-Mferibot=external/feribot/src/windows_connectors.zig" };

fn command(b: *B, exe: []const u8, args: Args) *B.Step.Run {
    const r = b.addSystemCommand(&.{exe});
    r.setCwd(b.path("."));
    r.addArgs(args);
    // External compilers read headers and resources outside the Run input list.
    r.has_side_effects = true;
    return r;
}
fn extract(b: *B, tc: []const u8, obj: Path) Path {
    const r = command(b, b.pathJoin(&.{ tc, "llvm-objcopy.exe" }), &.{ "-O", "binary", "-j", ".text" });
    r.addFileArg(obj);
    return r.addOutputFileArg("image.bin");
}
fn loader(b: *B, tc: []const u8, comptime wide: bool) Path {
    const addr = if (wide) "0x1c20000" else "0x12000";
    const clang = b.pathJoin(&.{ tc, "clang.exe" });
    const ld = command(b, clang, &.{ "-E", "-P", "-x", "c", "-DENTRY_SYMBOL=loader_entry", "-DRAM_ORIGIN=" ++ addr, if (wide) "-DRAM_LENGTH=0x8000" else "-DRAM_LENGTH=0x10000", "-DLOADER_BUILD", shared ++ "tools/target.ld.S", "-o" });
    const link = command(b, b.pathJoin(&.{ tc, if (wide) "pi32v2-lto-wrapper.exe" else "pi32v2-ld.exe" }), &.{});
    if (wide) link.addArg("--relax");
    link.addArgs(&.{ "--gc-sections", "-T" });
    link.addFileArg(ld.addOutputFileArg("target.ld"));
    link.addArg("-o");
    const elf = link.addOutputFileArg("loader.elf");
    const sources: Args = if (wide) &.{ shared ++ "src/core.c", wl ++ "src/platform.c", shared ++ "src/display.c", shared ++ "src/runtime.c", wl ++ "src/loader.c", wl ++ "src/loader_target.c" } else &.{ shared ++ "src/core.c", shared ++ "src/runtime.c", shared ++ "src/loader.c", br ++ "loader_br25_target.c", br ++ "platform_br25.c" };
    for (sources) |src| {
        const cc = command(b, clang, &.{ "-target", "pi32v2", "-mcpu=r3", "-std=c99", "-Oz", "-ffreestanding", "-fno-builtin", "-fno-common", "-ffunction-sections", "-fdata-sections", "-Wall", "-Wextra", "-Werror", "-DLOADER_ADDRESS=" ++ addr });
        if (wide) cc.addArgs(&.{ "-integrated-as", "-I" ++ wl ++ "include" });
        cc.addArgs(&ro);
        cc.addArgs(&.{ "-c", src, "-o" });
        link.addFileArg(cc.addOutputFileArg(b.fmt("{s}.o", .{std.fs.path.basename(src)})));
    }
    return extract(b, tc, elf);
}
pub fn build(b: *B) void {
    const tc = b.option([]const u8, "jl-toolchain", "JieLi bin directory") orelse b.graph.environ_map.get("JL_TOOLCHAIN") orelse "C:/JL/pi32/bin";
    const zig = b.graph.zig_exe;
    const pack = b.addExecutable(.{ .name = "pack", .root_module = b.createModule(.{ .root_source_file = b.path("tools/pack_br25.zig"), .target = b.graph.host, .optimize = .ReleaseSmall }) });
    const cc = command(b, b.pathJoin(&.{ tc, "clang.exe" }), &.{ "-target", "pi32v2", "-mcpu=r3", "-Os", "-ffreestanding", "-fno-builtin", "-c", "tools/looper/lost_tempo_nand_id.c", "-o" });
    const obj = cc.addOutputFileArg("nand.o");
    const dump = command(b, b.pathJoin(&.{ tc, "llvm-objdump.exe" }), &.{"-r"});
    dump.addFileArg(obj);
    const nand = b.addRunArtifact(pack);
    nand.addArg("nand");
    nand.addFileArg(extract(b, tc, obj));
    const raw = loader(b, tc, false);
    const wrap = b.addRunArtifact(pack);
    wrap.addArg("loader");
    wrap.addFileArg(raw);
    const images = [_]Path{ nand.addOutputFileArg("nand.transfer"), nand.addOutputFileArg("nand.readmask"), wrap.addOutputFileArg("br25.transfer"), loader(b, tc, true) };
    const gen = b.addRunArtifact(pack);
    gen.addArg("assembly");
    gen.addFileArg(dump.captureStdOut(.{}));
    for (images) |p| gen.addFileArg(p);
    const payload = gen.addOutputFileArg("payload.S");
    const target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu, .cpu_model = .baseline });
    const app = b.createModule(.{ .root_source_file = b.path("tools/looper/midi_ping.zig"), .target = target, .optimize = .ReleaseSmall, .link_libc = true });
    app.addImport("feribot", b.createModule(.{ .root_source_file = b.path("external/feribot/src/windows_connectors.zig"), .target = target, .optimize = .ReleaseSmall }));
    app.addCSourceFile(.{ .file = b.path("tools/looper/midi_ping_window.c") });
    app.addAssemblyFile(payload);
    for (libs) |lib| app.linkSystemLibrary(lib[2..], .{});
    app.addWin32ResourceFile(.{ .file = b.path("tools/looper/midi_ping.rc"), .flags = &.{ b.fmt("/DMIDI_VERSION={f}", .{version}), b.fmt("/DMIDI_MAJOR={d}", .{version.major}), b.fmt("/DMIDI_MINOR={d}", .{version.minor}), b.fmt("/DMIDI_PATCH={d}", .{version.patch}) } });
    const exe = b.addExecutable(.{ .name = "MidiPing", .root_module = app });
    exe.subsystem = .Windows;
    const verify = b.addRunArtifact(pack);
    verify.addArg("verify");
    verify.addArtifactArg(exe);
    for (images) |p| verify.addFileArg(p);
    const install = b.addInstallArtifact(exe, .{});
    install.step.dependOn(&verify.step);
    b.getInstallStep().dependOn(&install.step);

    const tests = b.step("test", "Verify the executable and run offline tests");
    tests.dependOn(&verify.step);
    const unit = command(b, zig, &.{"test"});
    unit.addArgs(&modules);
    tests.dependOn(&unit.step);
    inline for (.{ "usb", "backup", "wl82", "connectors", "br25" }, 0..) |name, i| {
        const t = command(b, zig, &.{if (i == 3) "build-exe" else "cc"});
        if (i == 4) {
            t.addArgs(&ro);
            t.addArgs(&.{ "-DLOADER_ADDRESS=0x12000", br ++ "test_br25_mflr.c", shared ++ "src/loader.c", shared ++ "src/core.c" });
        } else {
            t.addArg("tools/looper/test_midi_ping_" ++ name ++ ".c");
            t.addFileArg(payload);
            t.addArgs(&libs);
        }
        if (i == 3) {
            t.addArg("-lc");
            t.addArgs(&modules);
        } else t.addArg("-o");
        const run = B.Step.Run.create(b, "test " ++ name);
        run.addFileArg(t.addPrefixedOutputFileArg(if (i == 3) "-femit-bin=" else "", "test-" ++ name ++ ".exe"));
        if (i == 1) run.addFileArg(raw);
        run.has_side_effects = true;
        tests.dependOn(&run.step);
    }
}
