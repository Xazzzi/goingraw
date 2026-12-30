const std = @import("std");

const sdk = ".deps/vulkan/macOS";
const native_build = ".deps/build";
const app = "Goingraw.app/Contents";
const oxrsys = ".deps/oxrsys";
const oxrsys_libs = oxrsys ++ "/build/_deps";

const check_oxrsys =
    \\cd .deps/oxrsys/build 2>/dev/null && [ -f runtime/liboxrsys-runtime.dylib ] && [ -x runtime/oxrsys-encoder-helper ] &&
    \\    grep -q '^CMAKE_BUILD_TYPE:.*=Release$' CMakeCache.txt && exit
    \\echo "No release build of the OXRSys runtime in .deps/oxrsys/build. Run scripts/setup.sh first." >&2
    \\exit 1
;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // safety checks stay on; a debug build takes several times the CPU
    const optimize = b.option(std.builtin.Optimize, "optimize", "debug, safe (default), fast or small") orelse .safe;

    const configure = b.addSystemCommand(&.{ "cmake", "-S", "native", "-B", native_build, "-DCMAKE_BUILD_TYPE=Release" });
    configure.has_side_effects = true;
    const compile = b.addSystemCommand(&.{ "cmake", "--build", native_build, "--parallel" });
    compile.has_side_effects = true;
    compile.step.dependOn(&configure.step);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addLibraryPath(b.path(native_build));
    mod.addRPathSpecial("@executable_path/../Frameworks");
    mod.linkSystemLibrary("goingraw_native", .{ .use_pkg_config = .no });
    const atlas = b.addTranslateC(.{ .root_source_file = b.path("native/font_atlas.h"), .target = target, .optimize = optimize });
    mod.addImport("font_atlas", atlas.createModule());

    inline for (.{
        "scene.vert",      "scene.frag",      "shadow.vert",     "sky.frag",     "board.vert",
        "board.frag",      "fullscreen.vert", "ssao.frag",       "ssao_blur.frag",
        "bloom_down.frag", "bloom_up.frag",   "composite.frag",  "prefilter.comp", "brdf.comp",
        "sky.comp",        "clouds.comp",
        "tree.vert",       "leaf.frag",       "leaf_shadow.frag", "bark.frag",
        "meadow.vert",     "meadow.frag",
    }) |name| {
        const glslc = b.addSystemCommand(&.{ sdk ++ "/bin/glslc", "--target-env=vulkan1.3", "-O", "-o" });
        const spv = glslc.addOutputFileArg(name ++ ".spv");
        glslc.addFileArg(b.path("shaders/" ++ name));
        for ([_][]const u8{ "frame.glsl", "mesh.glsl", "color.glsl", "land.glsl", "quad.glsl", "atmosphere.glsl", "sky.glsl", "light.glsl", "plants.glsl" }) |included| glslc.addFileInput(b.path(b.fmt("shaders/{s}", .{included})));
        glslc.addFileInput(b.path("native/font_atlas.h"));
        mod.addAnonymousImport(name ++ ".spv", .{ .root_source_file = spv });
    }

    for ([_][]const u8{ "drill", "wrench", "crowbar", "can" }) |tool| {
        for ([_][]const u8{ "gltf", "bin" }) |kind| mod.addAnonymousImport(
            b.fmt("{s}.{s}", .{ tool, kind }),
            .{ .root_source_file = b.path(b.fmt(".deps/assets/tools/{s}.{s}", .{ tool, kind })) },
        );
    }
    for ([_][]const u8{ "left", "right" }) |side| {
        mod.addAnonymousImport(
            b.fmt("hand_{s}.glb", .{side}),
            .{ .root_source_file = b.path(b.fmt(".deps/assets/hands/{s}.glb", .{side})) },
        );
    }

    const exe = b.addExecutable(.{ .name = "goingraw", .root_module = mod });
    exe.step.dependOn(&compile.step);
    exe.each_lib_rpath = false;

    const sign = b.addSystemCommand(&.{ "codesign", "--force", "--deep", "--sign", "-" });
    sign.addDirectoryArg(b.graph.path(.install_prefix, "Goingraw.app"));
    sign.has_side_effects = true;

    const install_exe = b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = .{ .custom = app ++ "/MacOS" } } });
    sign.step.dependOn(&install_exe.step);

    const built_oxrsys = b.addSystemCommand(&.{ "sh", "-c", check_oxrsys });
    built_oxrsys.setCwd(b.path("."));
    built_oxrsys.has_side_effects = true;

    const patches = b.addInstallDirectory(.{
        .source_dir = b.path("patches"),
        .install_dir = .{ .custom = app ++ "/Resources/licenses/oxrsys-patches" },
        .install_subdir = "",
        .include_extensions = &.{".patch"},
    });
    sign.step.dependOn(&patches.step);

    const sounds = b.addInstallDirectory(.{
        .source_dir = b.path(".deps/assets/sounds"),
        .install_dir = .{ .custom = app ++ "/Resources/assets/sounds" },
        .install_subdir = "",
        .include_extensions = &.{".wav"},
    });
    sign.step.dependOn(&sounds.step);

    const files = [_][2][]const u8{
        .{ "bundle/Info.plist", "Info.plist" },
        .{ "bundle/libkosmickrisp_icd.json", "Resources/vulkan/icd.d/libkosmickrisp_icd.json" },
        .{ native_build ++ "/libgoingraw_native.dylib", "Frameworks/libgoingraw_native.dylib" },
        .{ native_build ++ "/libopenxr_loader.dylib", "Frameworks/libopenxr_loader.dylib" },
        .{ sdk ++ "/lib/libvulkan.1.dylib", "Frameworks/libvulkan.1.dylib" },
        .{ sdk ++ "/lib/libvulkan_kosmickrisp.dylib", "Frameworks/libvulkan_kosmickrisp.dylib" },
        .{ oxrsys ++ "/build/runtime/liboxrsys-runtime.dylib", "Frameworks/liboxrsys-runtime.dylib" },
        // the runtime looks for its helper beside itself
        .{ oxrsys ++ "/build/runtime/oxrsys-encoder-helper", "Frameworks/oxrsys-encoder-helper" },
        .{ "bundle/oxrsys-runtime.json", "Resources/openxr/oxrsys-runtime.json" },
        .{ "config/oxrsys.toml", "Resources/oxrsys.toml" },
        .{ ".deps/assets/terrain/leafy_grass_diff.jpg", "Resources/assets/terrain/leafy_grass_diff.jpg" },
        .{ ".deps/assets/terrain/leafy_grass_nor_gl.jpg", "Resources/assets/terrain/leafy_grass_nor_gl.jpg" },
        .{ ".deps/assets/terrain/leafy_grass_rough.jpg", "Resources/assets/terrain/leafy_grass_rough.jpg" },
        .{ ".deps/assets/terrain/brown_mud_dry_diff.jpg", "Resources/assets/terrain/brown_mud_dry_diff.jpg" },
        .{ ".deps/assets/terrain/brown_mud_dry_nor_gl.jpg", "Resources/assets/terrain/brown_mud_dry_nor_gl.jpg" },
        .{ ".deps/assets/terrain/brown_mud_dry_rough.jpg", "Resources/assets/terrain/brown_mud_dry_rough.jpg" },
        .{ ".deps/assets/terrain/gravelly_sand_diff.jpg", "Resources/assets/terrain/gravelly_sand_diff.jpg" },
        .{ ".deps/assets/terrain/gravelly_sand_nor_gl.jpg", "Resources/assets/terrain/gravelly_sand_nor_gl.jpg" },
        .{ ".deps/assets/terrain/gravelly_sand_rough.jpg", "Resources/assets/terrain/gravelly_sand_rough.jpg" },
        .{ ".deps/assets/terrain/rock_face_03_diff.jpg", "Resources/assets/terrain/rock_face_03_diff.jpg" },
        .{ ".deps/assets/terrain/rock_face_03_nor_gl.jpg", "Resources/assets/terrain/rock_face_03_nor_gl.jpg" },
        .{ ".deps/assets/terrain/rock_face_03_rough.jpg", "Resources/assets/terrain/rock_face_03_rough.jpg" },
        .{ ".deps/assets/terrain/bark_brown_02_diff.jpg", "Resources/assets/terrain/bark_brown_02_diff.jpg" },
        .{ ".deps/assets/terrain/bark_brown_02_nor_gl.jpg", "Resources/assets/terrain/bark_brown_02_nor_gl.jpg" },
        .{ ".deps/assets/terrain/bark_brown_02_rough.jpg", "Resources/assets/terrain/bark_brown_02_rough.jpg" },
        .{ ".deps/assets/terrain/pine_bark_diff.jpg", "Resources/assets/terrain/pine_bark_diff.jpg" },
        .{ ".deps/assets/terrain/pine_bark_nor_gl.jpg", "Resources/assets/terrain/pine_bark_nor_gl.jpg" },
        .{ ".deps/assets/terrain/pine_bark_rough.jpg", "Resources/assets/terrain/pine_bark_rough.jpg" },
        .{ ".deps/assets/tools/drill_diff.jpg", "Resources/assets/tools/drill_diff.jpg" },
        .{ ".deps/assets/tools/drill_nor.jpg", "Resources/assets/tools/drill_nor.jpg" },
        .{ ".deps/assets/tools/drill_arm.jpg", "Resources/assets/tools/drill_arm.jpg" },
        .{ ".deps/assets/tools/wrench_diff.jpg", "Resources/assets/tools/wrench_diff.jpg" },
        .{ ".deps/assets/tools/wrench_nor.jpg", "Resources/assets/tools/wrench_nor.jpg" },
        .{ ".deps/assets/tools/wrench_arm.jpg", "Resources/assets/tools/wrench_arm.jpg" },
        .{ ".deps/assets/tools/crowbar_diff.jpg", "Resources/assets/tools/crowbar_diff.jpg" },
        .{ ".deps/assets/tools/crowbar_nor.jpg", "Resources/assets/tools/crowbar_nor.jpg" },
        .{ ".deps/assets/tools/crowbar_arm.jpg", "Resources/assets/tools/crowbar_arm.jpg" },
        .{ ".deps/assets/tools/can_diff.jpg", "Resources/assets/tools/can_diff.jpg" },
        .{ ".deps/assets/tools/can_nor.jpg", "Resources/assets/tools/can_nor.jpg" },
        .{ ".deps/assets/tools/can_arm.jpg", "Resources/assets/tools/can_arm.jpg" },
        .{ "bundle/NOTICE.md", "Resources/licenses/NOTICE.md" },
        .{ oxrsys ++ "/LICENSE", "Resources/licenses/OXRSys.txt" },
        .{ oxrsys_libs ++ "/spdlog-src/LICENSE", "Resources/licenses/spdlog.txt" },
        .{ oxrsys_libs ++ "/spdlog-src/include/spdlog/fmt/bundled/fmt.license.rst", "Resources/licenses/fmt.rst" },
        .{ oxrsys_libs ++ "/glm-src/copying.txt", "Resources/licenses/GLM.txt" },
        .{ ".deps/openxr/LICENSE", "Resources/licenses/OpenXR-SDK.txt" },
        .{ ".deps/openxr/src/external/jsoncpp/LICENSE", "Resources/licenses/JsonCpp.txt" },
        .{ ".deps/nvrhi/LICENSE.txt", "Resources/licenses/NVRHI.txt" },
        .{ ".deps/nvrhi/ThirdPartyLicenses.txt", "Resources/licenses/Vulkan-Headers.txt" },
        .{ "bundle/licenses/Vulkan-Loader.txt", "Resources/licenses/Vulkan-Loader.txt" },
        .{ "bundle/licenses/cJSON.txt", "Resources/licenses/cJSON.txt" },
        .{ "bundle/licenses/KosmicKrisp/license.rst", "Resources/licenses/KosmicKrisp/license.rst" },
        .{ "bundle/licenses/KosmicKrisp/MIT.txt", "Resources/licenses/KosmicKrisp/MIT.txt" },
        .{ "bundle/licenses/KosmicKrisp/copyrights.txt", "Resources/licenses/KosmicKrisp/copyrights.txt" },
        .{ "bundle/licenses/KosmicKrisp/BSL-1.0.txt", "Resources/licenses/KosmicKrisp/BSL-1.0.txt" },
        .{ "bundle/licenses/KosmicKrisp/SoftFloat.txt", "Resources/licenses/KosmicKrisp/SoftFloat.txt" },
        .{ "bundle/licenses/KosmicKrisp/xxHash.txt", "Resources/licenses/KosmicKrisp/xxHash.txt" },
        .{ "bundle/licenses/KosmicKrisp/BLAKE3.txt", "Resources/licenses/KosmicKrisp/BLAKE3.txt" },
    };
    for (files) |file| {
        const install = b.addInstallFile(b.path(file[0]), b.fmt("{s}/{s}", .{ app, file[1] }));
        install.step.dependOn(&compile.step);
        install.step.dependOn(&built_oxrsys.step);
        sign.step.dependOn(&install.step);
    }
    const zig_license: std.Build.LazyPath = .{ .relative = .{ .base = .zig_lib, .sub_path = "../LICENSE" } };
    sign.step.dependOn(&b.addInstallFile(zig_license, app ++ "/Resources/licenses/Zig.txt").step);
    b.getInstallStep().dependOn(&sign.step);

    const test_step = b.step("test", "Run the unit tests");
    for ([_][]const u8{ "src/pointer.zig", "src/panel.zig", "src/settings.zig", "src/daylight.zig" }) |file| {
        const tests = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(file),
            .target = target,
            .optimize = optimize,
        }) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    const placement = b.createModule(.{ .target = target, .optimize = optimize, .link_libcpp = true });
    placement.addIncludePath(b.path(".deps/openxr/include"));
    placement.addCSourceFile(.{ .file = b.path("tests/placement.cpp"), .flags = &.{ "-std=c++20", "-Wall" } });
    test_step.dependOn(&b.addRunArtifact(b.addExecutable(.{ .name = "placement", .root_module = placement })).step);

    // physics: native/phys is a CMake project of its own, src/phys.zig wraps it
    const phys_build = ".deps/build-phys";
    const phys_configure = b.addSystemCommand(&.{ "cmake", "-S", "native/phys", "-B", phys_build, "-DCMAKE_BUILD_TYPE=Release" });
    phys_configure.has_side_effects = true;
    const phys_compile = b.addSystemCommand(&.{ "cmake", "--build", phys_build, "--parallel" });
    phys_compile.has_side_effects = true;
    phys_compile.step.dependOn(&phys_configure.step);
    mod.addLibraryPath(b.path(phys_build));
    mod.linkSystemLibrary("goingraw_phys", .{ .use_pkg_config = .no });
    exe.step.dependOn(&phys_compile.step);
    for ([_][2][]const u8{
        .{ phys_build ++ "/libgoingraw_phys.dylib", "Frameworks/libgoingraw_phys.dylib" },
        .{ ".deps/jolt/LICENSE", "Resources/licenses/JoltPhysics.txt" },
    }) |file| {
        const install = b.addInstallFile(b.path(file[0]), b.fmt("{s}/{s}", .{ app, file[1] }));
        install.step.dependOn(&phys_compile.step);
        sign.step.dependOn(&install.step);
    }
    const phys_module = b.createModule(.{ .root_source_file = b.path("src/phys.zig"), .target = target, .optimize = optimize, .link_libc = true });
    phys_module.addLibraryPath(b.path(phys_build));
    phys_module.addRPath(b.path(phys_build));
    phys_module.linkSystemLibrary("goingraw_phys", .{ .use_pkg_config = .no });
    const phys_tests = b.addTest(.{ .root_module = phys_module });
    phys_tests.step.dependOn(&phys_compile.step);
    test_step.dependOn(&b.addRunArtifact(phys_tests).step);

    // the game core, tested with a scripted player
    const game_module = b.createModule(.{ .root_source_file = b.path("src/game_tests.zig"), .target = target, .optimize = optimize, .link_libc = true });
    for ([_][]const u8{ "left", "right" }) |side| {
        game_module.addAnonymousImport(
            b.fmt("hand_{s}.glb", .{side}),
            .{ .root_source_file = b.path(b.fmt(".deps/assets/hands/{s}.glb", .{side})) },
        );
    }
    game_module.addLibraryPath(b.path(phys_build));
    game_module.addRPath(b.path(phys_build));
    game_module.linkSystemLibrary("goingraw_phys", .{ .use_pkg_config = .no });
    const game_tests = b.addTest(.{ .root_module = game_module });
    game_tests.step.dependOn(&phys_compile.step);
    test_step.dependOn(&b.addRunArtifact(game_tests).step);

    const run = std.Build.Step.Run.create(b, "run app bundle");
    run.addFileArg(b.graph.path(.install_prefix, app ++ "/MacOS/goingraw"));
    run.has_side_effects = true;
    run.stdio = .inherit;
    run.setCwd(b.path("."));
    run.addPassthruArgs();
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Run the app bundle: desktop (default), vr or eyes").dependOn(&run.step);
}
