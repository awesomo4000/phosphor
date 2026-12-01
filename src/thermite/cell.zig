const std = @import("std");
const testing = std.testing;

/// Sentinel value meaning "use terminal's default color"
pub const DEFAULT_COLOR: u32 = 0xFFFFFFFF;

/// Text styling attributes for a terminal cell
pub const Attrs = packed struct(u8) {
    bold: bool = false,
    dim: bool = false,
    italic: bool = false,
    underline: bool = false,
    reverse: bool = false,
    _pad: u3 = 0,

    pub fn eql(self: Attrs, other: Attrs) bool {
        return @as(u8, @bitCast(self)) == @as(u8, @bitCast(other));
    }

    pub fn isDefault(self: Attrs) bool {
        return @as(u8, @bitCast(self)) == 0;
    }
};

const CellAttrs = Attrs;

/// A single terminal cell containing a character, colors, and attributes
pub const Cell = struct {
    pub const Attrs = CellAttrs;

    /// Unicode codepoint (typically a block character)
    ch: u32,
    /// Foreground color in RGB format (0xRRGGBB), or DEFAULT_COLOR for terminal default
    fg: u32,
    /// Background color in RGB format (0xRRGGBB), or DEFAULT_COLOR for terminal default
    bg: u32,
    /// Text styling attributes (bold, dim, italic, underline, reverse)
    attrs: CellAttrs = .{},

    /// Create a cell with terminal default colors (transparent background)
    pub fn init() Cell {
        return .{
            .ch = ' ',
            .fg = DEFAULT_COLOR, // Terminal default
            .bg = DEFAULT_COLOR, // Terminal default (transparent)
            .attrs = .{},
        };
    }

    pub fn eql(self: Cell, other: Cell) bool {
        return self.ch == other.ch and
            self.fg == other.fg and
            self.bg == other.bg and
            self.attrs.eql(other.attrs);
    }

    /// Check if this cell is the default (space with default colors and no attributes)
    pub fn isDefault(self: Cell) bool {
        return self.ch == ' ' and
            self.fg == DEFAULT_COLOR and
            self.bg == DEFAULT_COLOR and
            self.attrs.isDefault();
    }
};

test "Cell initialization" {
    const cell = Cell.init();
    try testing.expect(cell.ch == ' ');
    try testing.expect(cell.fg == DEFAULT_COLOR);
    try testing.expect(cell.bg == DEFAULT_COLOR);
    try testing.expect(cell.attrs.isDefault());
    try testing.expect(cell.isDefault());
}

test "Cell equality" {
    const cell1 = Cell{ .ch = 'A', .fg = 0xFF0000, .bg = 0x00FF00 };
    const cell2 = Cell{ .ch = 'A', .fg = 0xFF0000, .bg = 0x00FF00 };
    const cell3 = Cell{ .ch = 'B', .fg = 0xFF0000, .bg = 0x00FF00 };
    const cell4 = Cell{ .ch = 'A', .fg = 0xFF0000, .bg = 0x00FF00, .attrs = .{ .bold = true } };

    try testing.expect(cell1.eql(cell2));
    try testing.expect(!cell1.eql(cell3));
    try testing.expect(!cell1.eql(cell4));
}

test "Cell attrs and isDefault" {
    const bold_space = Cell{ .ch = ' ', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR, .attrs = .{ .bold = true } };
    try testing.expect(!bold_space.isDefault());

    const ul_cell = Cell{ .ch = 'x', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR, .attrs = .{ .underline = true, .italic = true } };
    const ul_cell2 = Cell{ .ch = 'x', .fg = DEFAULT_COLOR, .bg = DEFAULT_COLOR, .attrs = .{ .underline = true, .italic = true } };
    try testing.expect(ul_cell.eql(ul_cell2));
    try testing.expectEqual(@as(usize, 1), @sizeOf(Attrs));
    try testing.expectEqual(Attrs, Cell.Attrs);
}