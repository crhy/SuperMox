#!/usr/bin/env python3
"""Offline guards for the never-tested chart geometry and CSS-rule helpers of
supermox_manager.pages.graphs (f560): _rule, _series_color, Chart._x, Chart._y,
Chart._paint_area and Chart._paint_line.

A word-boundary grep over tests/ finds ZERO references to these six names. The
rendering half of the module (_rgb, _number, _clock, _theme, graphs_box and
Chart._draw) is already pinned by tests/py/graphs_render.py under xvfb-run, so
those names are NOT re-guarded here and that file is not touched. Everything
below runs OFFLINE: the module imports with plain /usr/bin/python3 under
PYTHONPATH=src (gi + cairo are present, no display needed), Chart("t")
constructs headless, and every cairo path is built on a throwaway
cairo.ImageSurface and read back with ctx.copy_path() - no GTK draw signal, no
show(), no main(), no main loop. The pins were re-probed at this tip first;
they pin what the helpers measure, they do not reshape it.

Nothing here needs root, a network, or a display.
"""
import os
import sys
import unittest

import gi

gi.require_version("Gtk", "3.0")
import cairo

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                "..", "..", "src"))

from supermox_manager.pages import graphs

# Read the cairo path back in a stable, readable form: the operator kind and
# its coordinate tuple, so an assertion names the geometry rather than a raw
# cairo.PathDataType repr.
OPERATORS = {
    cairo.PathDataType.MOVE_TO: "move",
    cairo.PathDataType.LINE_TO: "line",
    cairo.PathDataType.CURVE_TO: "curve",
    cairo.PathDataType.CLOSE_PATH: "close",
}


class Geometry(unittest.TestCase):
    def setUp(self):
        # A throwaway surface: a Context on it is enough for path building and
        # copy_path(); nothing is ever rendered to a display.
        self.surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 10, 10)
        self.ctx = cairo.Context(self.surface)
        # Chart is a Gtk.DrawingArea; __init__ builds a GtkStyleContext, which
        # aborts without a display. The geometry helpers under test are pure math
        # + cairo path building, so an uninitialised instance exercises the real
        # methods with no display and no core dump.
        self.chart = graphs.Chart.__new__(graphs.Chart)

    def read_path(self):
        return [(OPERATORS.get(kind, kind), tuple(points))
                for kind, points in self.ctx.copy_path()]

    def fresh(self):
        self.ctx.new_path()
        return self.ctx


class Rule(unittest.TestCase):
    CSS = "#chart a { stroke: rgb(1,2,3); fill: none; }\n#ab { color: #fff; }"

    def test_exact_selector_returns_the_rule_body_verbatim(self):
        # The body comes back with its surrounding spaces, verbatim.
        self.assertEqual(
            graphs._rule(self.CSS, "#chart a"),
            " stroke: rgb(1,2,3); fill: none; ")

    def test_shorter_selector_never_matches_a_longer_one(self):
        # No prefix match, no partial match: "a" is not "#chart a".
        self.assertEqual(graphs._rule(self.CSS, "a"), "")
        self.assertEqual(graphs._rule(self.CSS, "#chart"), "")

    def test_css_without_braces_yields_the_empty_body(self):
        self.assertEqual(graphs._rule("no braces here", "a"), "")


class SeriesColor(unittest.TestCase):
    COLORS = {"accent": "A", "amber": "B", "muted": "C", "extra": "D"}

    def test_order_is_accent_amber_muted_extra_then_wraps(self):
        # Indices 0..4 walk the order and the index-4 entry wraps back to accent.
        self.assertEqual([graphs._series_color(self.COLORS, i)
                          for i in range(5)],
                         ["A", "B", "C", "D", "A"])

    def test_wrap_repeats_every_four(self):
        self.assertEqual(graphs._series_color(self.COLORS, 8), "A")
        self.assertEqual(graphs._series_color(self.COLORS, 9), "B")


class X(unittest.TestCase):
    def test_zero_width_window_puts_the_sample_in_the_middle(self):
        # span <= 0: the midpoint of the window, for any `when`, and the helper
        # never touches the instance so it can be called as an unbound method.
        self.assertEqual(graphs.Chart._x(None, 5, 0.0, 100.0, 0, 7), 50.0)
        self.assertEqual(graphs.Chart._x(None, 999, 0.0, 100.0, 0, 7), 50.0)
        self.assertEqual(graphs.Chart._x(None, -100, 0.0, 100.0, -1, 0), 50.0)

    def test_positive_span_is_linear(self):
        # left 0.0, right 100.0, span 100, start 0 -> 1:1 with the sample time.
        self.assertEqual([graphs.Chart._x(None, when, 0.0, 100.0, 100, 0)
                          for when in (0, 25, 100)],
                         [0.0, 25.0, 100.0])

    def test_same_on_a_real_instance(self):
        self.assertEqual(graphs.Chart.__new__(graphs.Chart)._x(25, 0.0, 100.0, 100, 0), 25.0)


class Y(unittest.TestCase):
    def setUp(self):
        self.chart = graphs.Chart.__new__(graphs.Chart)

    def test_peak_sits_at_the_top(self):
        self.assertEqual(self.chart._y(10, 0.0, 100.0, 10), 0.0)

    def test_zero_sits_at_the_baseline(self):
        self.assertEqual(self.chart._y(0, 0.0, 100.0, 10), 100.0)

    def test_negative_goes_below_the_baseline_without_clamping(self):
        self.assertEqual(self.chart._y(-10, 0.0, 100.0, 10), 200.0)


class PaintLine(Geometry):
    WINDOW = (0.0, 100.0, 0.0, 100.0, 120, 0, 8.0)

    def test_median_gap_threshold_splits_a_hole_into_two_strokes(self):
        # Times 0,10,110,120 -> deltas [10,100,10], median 10; 100 > 10*2.5, so
        # the run between 10 and 110 breaks and starts a new subpath.
        points = [(0, 4.0), (10, 8.0), (110, 2.0), (120, 6.0)]
        self.fresh()
        self.chart._paint_line(self.ctx, points, *self.WINDOW)
        path = self.read_path()
        # Two separate strokes: two MOVE_TOs, each followed by one LINE_TO.
        self.assertEqual([op for op, _ in path],
                         ["move", "line", "move", "line"])
        self.assertEqual(path,
                         [("move", (0.0, 50.0)),
                          ("line", (8.33203125, 0.0)),
                          ("move", (91.66796875, 75.0)),
                          ("line", (100.0, 25.0))])

    def test_a_hole_free_series_stays_one_stroke(self):
        # Two points, span 10, delta 10: no jump over the median threshold.
        points = [(0, 4.0), (10, 8.0)]
        self.fresh()
        self.chart._paint_line(self.ctx, points, 0.0, 100.0, 0.0, 100.0, 10, 0, 8.0)
        path = self.read_path()
        self.assertEqual([op for op, _ in path], ["move", "line"])
        self.assertEqual(path,
                         [("move", (0.0, 50.0)), ("line", (100.0, 0.0))])


class PaintArea(Geometry):
    WINDOW = (0.0, 100.0, 0.0, 100.0, 120, 0, 8.0)

    def test_closed_region_from_baseline_to_baseline(self):
        points = [(0, 4.0), (10, 8.0), (110, 2.0), (120, 6.0)]
        self.fresh()
        self.chart._paint_area(self.ctx, points, *self.WINDOW)
        path = self.read_path()
        # Up to and including the close is the whole region; pycairo then
        # appends one trailing MOVE_TO at the close point.
        self.assertEqual(path[:7],
                         [("move", (0.0, 100.0)),          # x(first), bottom
                          ("line", (0.0, 50.0)),
                          ("line", (8.33203125, 0.0)),
                          ("line", (91.66796875, 75.0)),
                          ("line", (100.0, 25.0)),
                          ("line", (100.0, 100.0)),        # x(last), bottom
                          ("close", ())])
        self.assertEqual(path[6], ("close", ()))

    def test_single_point_zero_span_is_midpoint_baseline_to_midpoint_value(self):
        # span 0 puts the one sample at the window midpoint; with value == peak
        # the value lands on the top, so it closes back to the baseline start.
        self.fresh()
        self.chart._paint_area(self.ctx, [(0, 8.0)], 0.0, 100.0, 0.0, 100.0, 0, 0, 8.0)
        path = self.read_path()
        self.assertEqual(path[:3],
                         [("move", (50.0, 100.0)),
                          ("line", (50.0, 0.0)),
                          ("close", ())])


if __name__ == "__main__":
    unittest.main()
