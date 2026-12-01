const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // External dependencies
    const zg_dep = b.dependency("zg", .{
        .target = target,
        .optimize = optimize,
    });

    // Startup timer module (debug timing utility)
    const startup_timer = b.addModule("startup_timer", .{
        .root_source_file = b.path("src/startup_timer.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Thermite module (low-level pixel rendering)
    const thermite = b.addModule("thermite", .{
        .root_source_file = b.path("src/thermite/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    thermite.addImport("startup_timer", startup_timer);

    // Unicode module (display width calculation using zg)
    const unicode = b.addModule("unicode", .{
        .root_source_file = b.path("src/unicode.zig"),
        .target = target,
        .optimize = optimize,
    });
    unicode.addImport("zg", zg_dep.module("DisplayWidth"));
    unicode.addImport("Graphemes", zg_dep.module("Graphemes"));

    // Phosphor module (high-level TUI framework - single unified entry point)
    const phosphor = b.addModule("phosphor", .{
        .root_source_file = b.path("src/phosphor.zig"),
        .target = target,
        .optimize = optimize,
    });
    phosphor.addImport("thermite", thermite);
    phosphor.addImport("startup_timer", startup_timer);
    phosphor.addImport("unicode", unicode);
    phosphor.addImport("phosphor", phosphor);

    // ============================================
    // Diagnostic Tools (built with default target)
    // ============================================
    const caps_check = b.addExecutable(.{
        .name = "caps-check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/thermite/caps_check.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(caps_check);
    const run_caps_check = b.addRunArtifact(caps_check);
    run_caps_check.step.dependOn(b.getInstallStep());
    b.step("run-caps-check", "Run terminal capabilities checker").dependOn(&run_caps_check.step);

    // Live-reload dev watcher (Stage 1: watch + rebuild + SIGUSR1 ZON state handoff)
    const phosphor_dev = b.addExecutable(.{
        .name = "phosphor-dev",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dev_runner.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    phosphor_dev.root_module.addImport("phosphor", phosphor);
    b.installArtifact(phosphor_dev);

    // Stage 2 & 3: Handmade-Hero .dylib Hot-Reload Host + Time-Travel Debugger
    const phosphor_hot = b.addExecutable(.{
        .name = "phosphor-hot",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/hot_host.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    phosphor_hot.root_module.addImport("phosphor", phosphor);
    phosphor_hot.root_module.addImport("thermite", thermite);
    b.installArtifact(phosphor_hot);

    // Hot-reloadable dynamic library for widgets-demo (zig build widgets-hot)
    const widgets_hot_lib = b.addLibrary(.{
        .linkage = .dynamic,
        .name = "widgets-hot",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/widgets_hot.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    widgets_hot_lib.root_module.addImport("phosphor", phosphor);
    const install_widgets_hot = b.addInstallArtifact(widgets_hot_lib, .{});
    b.step("widgets-hot", "Build hot-reloadable widgets-demo shared library").dependOn(&install_widgets_hot.step);

    // ============================================
    // Examples
    // ============================================
    const examples_step = b.step("examples", "Build all examples");

    const Example = struct {
        name: []const u8,
        path: []const u8,
        deps: []const []const u8,
    };

    const examples = [_]Example{
        .{ .name = "widgets-demo", .path = "examples/widgets_demo.zig", .deps = &.{"phosphor"} },
        .{ .name = "repl-demo", .path = "examples/repl_demo.zig", .deps = &.{"phosphor"} },
        .{ .name = "effect-demo", .path = "examples/effect_demo.zig", .deps = &.{"phosphor"} },
        .{ .name = "runtime-demo", .path = "examples/runtime_demo.zig", .deps = &.{"phosphor"} },
        // App architecture demos (Elm-style)
        .{ .name = "mandelbrot", .path = "examples/mandelbrot.zig", .deps = &.{"phosphor"} },
        .{ .name = "sprites", .path = "examples/sprites.zig", .deps = &.{"phosphor"} },
        .{ .name = "hypercube", .path = "examples/hypercube.zig", .deps = &.{"phosphor"} },
        // Direct thermite API demos (low-level)
        .{ .name = "mandelbrot-thermite", .path = "examples/thermite/mandelbrot-thermite.zig", .deps = &.{"thermite"} },
        .{ .name = "sprites-thermite", .path = "examples/thermite/sprites-thermite.zig", .deps = &.{"thermite"} },
        .{ .name = "hypercube-thermite", .path = "examples/thermite/hypercube-thermite.zig", .deps = &.{"thermite"} },
        // ASCII shape rendering experiments
        .{ .name = "ascii-cube", .path = "examples/ascii-cube.zig", .deps = &.{"thermite"} },
    };

    // Module lookup table
    const modules = .{
        .{ "phosphor", phosphor },
        .{ "thermite", thermite },
    };

    inline for (examples) |example| {
        const exe = b.addExecutable(.{
            .name = example.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(example.path),
                .target = target,
                .optimize = optimize,
            }),
        });

        // Add dependencies
        inline for (example.deps) |dep_name| {
            inline for (modules) |mod| {
                if (std.mem.eql(u8, mod[0], dep_name)) {
                    exe.root_module.addImport(dep_name, mod[1]);
                }
            }
        }

        const install = b.addInstallArtifact(exe, .{});
        examples_step.dependOn(&install.step);

        // Create run step
        const run = b.addRunArtifact(exe);
        run.step.dependOn(b.getInstallStep());
        b.step(b.fmt("run-{s}", .{example.name}), b.fmt("Run {s}", .{example.name})).dependOn(&run.step);
    }

    // ============================================
    // Tests
    // ============================================
    const test_step = b.step("test", "Run all tests");

    // Terminal state tests (PTY-based, signal handling)
    // NOTE: Temporarily disabled - these tests require a real terminal/PTY
    // const terminal_state_test_mod = b.createModule(.{
    //     .root_source_file = b.path("src/terminal_state_test.zig"),
    //     .target = target,
    //     .optimize = optimize,
    // });
    // const terminal_state_tests = b.addTest(.{
    //     .root_module = terminal_state_test_mod,
    // });
    // test_step.dependOn(&b.addRunArtifact(terminal_state_tests).step);

    // Phosphor tests (pulls in app, subs, effect, layout, runtime, and widget tests via refAllDecls)
    const phosphor_tests = b.addTest(.{
        .root_module = phosphor,
    });
    test_step.dependOn(&b.addRunArtifact(phosphor_tests).step);

    // Unicode module tests
    const unicode_tests = b.addTest(.{
        .root_module = unicode,
    });
    test_step.dependOn(&b.addRunArtifact(unicode_tests).step);

    // Thermite module tests (mouse SGR 1006, cell attrs, differential renderer, capabilities, plane)
    const thermite_tests = b.addTest(.{
        .root_module = thermite,
    });
    test_step.dependOn(&b.addRunArtifact(thermite_tests).step);

    // Widgets showcase deterministic TestApp integration test
    const widgets_demo_test_mod = b.createModule(.{
        .root_source_file = b.path("examples/widgets_demo.zig"),
        .target = target,
        .optimize = optimize,
    });
    widgets_demo_test_mod.addImport("phosphor", phosphor);
    const widgets_demo_tests = b.addTest(.{
        .root_module = widgets_demo_test_mod,
    });
    const run_widgets_demo_tests = b.addRunArtifact(widgets_demo_tests);
    test_step.dependOn(&run_widgets_demo_tests.step);

    // Visual headed test mode: watch TestApp play out live in a terminal/tmux pane
    const run_visual = b.addRunArtifact(widgets_demo_tests);
    run_visual.setEnvironmentVariable("PHOSPHOR_VISUAL_TEST", "1");
    run_visual.has_side_effects = true;
    b.step("test-visual", "Run widgets_demo TestApp tests visually in the terminal").dependOn(&run_visual.step);
}
