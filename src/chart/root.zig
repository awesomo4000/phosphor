//! Phosphor Charting Library (`phosphor.chart`).
//!
//! Two-tier Elm-style charting built on top of `phosphor.gfx` and `phosphor.gradient`:
//! - **Core (`data`, `scale`)**: Borrowed zero-copy `Series`, POD `Ring(T, N)`, M4 decimation,
//!   pure `Scale` (`linear`, `log`, `symlog`, `band`), Heckbert nice ticks, and `Format`.
//! - **Tier 1 (Cell charts)**: `Sparkline`, `BarChart`, `Histogram`, `Heatmap`, `Candlestick`.
//! - **Tier 2 (Sub-cell pixel plots)**: Composable `Plot` with crisp cell gutters and
//!   swappable `gfx.Encoder` marks (`braille`, `half_block`, `quadrant`, `shade`, `ascii`).

pub const data = @import("data.zig");
pub const scale = @import("scale.zig");
pub const sparkline = @import("sparkline.zig");
pub const bar_chart = @import("bar_chart.zig");
pub const histogram = @import("histogram.zig");
pub const heatmap = @import("heatmap.zig");
pub const candlestick = @import("candlestick.zig");
pub const box_plot = @import("box_plot.zig");
pub const timeline = @import("timeline.zig");
pub const plot = @import("plot.zig");

// Core data & scale types
pub const Series = data.Series;
pub const Ring = data.Ring;
pub const Bar = data.Bar;
pub const Group = data.Group;
pub const Point = data.Point;
pub const decimateM4 = data.decimateM4;

pub const Scale = scale.Scale;
pub const Format = scale.Format;
pub const Tick = scale.Tick;
pub const TickList = scale.TickList;

// Tier-1 cell chart widgets
pub const Sparkline = sparkline.Sparkline;
pub const SparklineStyle = sparkline.SparklineStyle;
pub const BarChart = bar_chart.BarChart;
pub const BarItem = bar_chart.BarItem;
pub const BarOrientation = bar_chart.Orientation;
pub const Histogram = histogram.Histogram;
pub const HistogramBins = histogram.Bins;
pub const Heatmap = heatmap.Heatmap;
pub const HeatmapCellMode = heatmap.Heatmap.CellMode;
pub const Candlestick = candlestick.Candlestick;
pub const Candle = candlestick.Candle;
pub const BoxPlot = box_plot.BoxPlot;
pub const BoxGroup = box_plot.BoxGroup;
pub const BoxStats = box_plot.BoxStats;
pub const BoxOrientation = box_plot.Orientation;
pub const Timeline = timeline.Timeline;
pub const TimelineSpan = timeline.TimelineSpan;

// Tier-2 sub-cell pixel plot widget
pub const Plot = plot.Plot;
pub const PlotSeries = plot.PlotSeries;
pub const PlotLayer = plot.Layer;
pub const PlotHover = plot.Hover;
pub const PlotLayout = plot.PlotLayout;

test {
    _ = data;
    _ = scale;
    _ = sparkline;
    _ = bar_chart;
    _ = histogram;
    _ = heatmap;
    _ = candlestick;
    _ = box_plot;
    _ = timeline;
    _ = plot;
}
