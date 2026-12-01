//! Hot-reloadable dynamic library entry point for `widgets_demo`.
//! Build with `zig build widgets-hot`, run with `phosphor-hot`.
const phosphor = @import("phosphor");
const widgets_demo = @import("widgets_demo.zig");

comptime {
    phosphor.HotApp(widgets_demo).exportSymbols();
}
