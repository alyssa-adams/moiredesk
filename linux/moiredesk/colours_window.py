"""Native GTK3 Colours window (wallpaper & screensaver colour swatch pickers).

Matches Sources/ColoursWindow.swift:
  - Wallpaper row: 2..8 colour swatches with + / - buttons, Edges (sharp..soft) slider,
    Default Colours / Black & White / Boulder Opal preset buttons
  - Screensaver row: 1..8 colour swatches with + / - buttons, Default Colours, Preview button
"""

from __future__ import annotations

from typing import Callable

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gtk


def hex_to_rgba(hex_val: int) -> Gdk.RGBA:
    rgba = Gdk.RGBA()
    rgba.red = ((hex_val >> 16) & 255) / 255.0
    rgba.green = ((hex_val >> 8) & 255) / 255.0
    rgba.blue = (hex_val & 255) / 255.0
    rgba.alpha = 1.0
    return rgba


def rgba_to_hex(rgba: Gdk.RGBA) -> int:
    r = max(0, min(255, int(round(rgba.red * 255.0))))
    g = max(0, min(255, int(round(rgba.green * 255.0))))
    b = max(0, min(255, int(round(rgba.blue * 255.0))))
    return (r << 16) | (g << 8) | b


def rgb_float_to_rgba(rgb: list[float]) -> Gdk.RGBA:
    rgba = Gdk.RGBA()
    rgba.red = max(0.0, min(1.0, float(rgb[0])))
    rgba.green = max(0.0, min(1.0, float(rgb[1])))
    rgba.blue = max(0.0, min(1.0, float(rgb[2])))
    rgba.alpha = 1.0
    return rgba


def rgba_to_rgb_float(rgba: Gdk.RGBA) -> list[float]:
    return [float(rgba.red), float(rgba.green), float(rgba.blue)]


class SwatchRow(Gtk.Box):
    """Horizontal row of 1..8 Gtk.ColorButton swatches with + and - controls."""

    def __init__(self, least: int, most: int, on_change: Callable[[list[Gdk.RGBA]], None]) -> None:
        super().__init__(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        self.least = least
        self.most = most
        self.on_change = on_change
        self._syncing = False
        self.buttons: list[Gtk.ColorButton] = []
        self.last_selected: int | None = None

        self.swatch_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        self.plus_btn = Gtk.Button(label="+")
        self.plus_btn.set_tooltip_text("Add a colour")
        self.plus_btn.set_size_request(34, -1)
        self.plus_btn.connect("clicked", self._on_add)

        self.minus_btn = Gtk.Button(label="−")
        self.minus_btn.set_tooltip_text("Remove the last selected colour (or the last one)")
        self.minus_btn.set_size_request(34, -1)
        self.minus_btn.connect("clicked", self._on_remove)

        self.pack_start(self.swatch_box, False, False, 0)
        self.pack_start(self.plus_btn, False, False, 8)
        self.pack_start(self.minus_btn, False, False, 0)

    @property
    def colours(self) -> list[Gdk.RGBA]:
        return [b.get_rgba() for b in self.buttons]

    def set_colours(self, rgbas: list[Gdk.RGBA]) -> None:
        self._syncing = True
        try:
            for child in self.swatch_box.get_children():
                self.swatch_box.remove(child)
            self.buttons = []
            for idx, col in enumerate(rgbas[: self.most]):
                btn = Gtk.ColorButton.new_with_rgba(col)
                btn.set_use_alpha(False)
                btn.set_size_request(44, 28)
                btn.connect("color-set", self._on_color_set, idx)
                self.swatch_box.pack_start(btn, False, False, 0)
                self.buttons.append(btn)
            self.swatch_box.show_all()
            self.plus_btn.set_sensitive(len(self.buttons) < self.most)
            self.minus_btn.set_sensitive(len(self.buttons) > self.least)
            if self.last_selected is not None and self.last_selected >= len(self.buttons):
                self.last_selected = len(self.buttons) - 1
        finally:
            self._syncing = False

    def _on_color_set(self, _btn: Gtk.ColorButton, idx: int) -> None:
        if self._syncing:
            return
        self.last_selected = idx
        self.on_change(self.colours)

    def _on_add(self, _btn: Gtk.Button) -> None:
        if len(self.buttons) >= self.most or not self.buttons:
            return
        at = self.last_selected if self.last_selected is not None else len(self.buttons) - 1
        cols = self.colours
        cols.insert(at + 1, cols[at])
        self.last_selected = at + 1
        self.set_colours(cols)
        self.on_change(self.colours)

    def _on_remove(self, _btn: Gtk.Button) -> None:
        if len(self.buttons) <= self.least:
            return
        at = self.last_selected if self.last_selected is not None else len(self.buttons) - 1
        cols = self.colours
        cols.pop(at)
        self.last_selected = min(at, len(cols) - 1) if self.last_selected is not None else None
        self.set_colours(cols)
        self.on_change(self.colours)


class ColoursWindow:
    """Native GTK3 Colours picker window for Moiré wallpaper and Melt screensaver."""

    def __init__(
        self,
        on_wallpaper: Callable[[list[int], float], None],
        on_preset: Callable[[str], None],
        on_saver: Callable[[list[list[float]] | None], None],
        on_preview: Callable[[], None],
    ) -> None:
        self.on_wallpaper = on_wallpaper
        self.on_preset = on_preset
        self.on_saver = on_saver
        self.on_preview = on_preview

        self.window: Gtk.Window | None = None
        self.wall_row: SwatchRow | None = None
        self.saver_row: SwatchRow | None = None
        self.edges_scale: Gtk.Scale | None = None
        self._syncing = False

    def show(self) -> None:
        if self.window is None:
            self._build()
        assert self.window is not None
        self.window.show_all()
        self.window.present()

    def set_wallpaper(self, hex_colours: list[int], edges: float) -> None:
        if self.window is None:
            self._build()
        self._syncing = True
        try:
            assert self.wall_row is not None and self.edges_scale is not None
            self.wall_row.set_colours([hex_to_rgba(c) for c in hex_colours])
            self.edges_scale.set_value(edges)
        finally:
            self._syncing = False

    def set_saver(self, rgb_colours: list[list[float]]) -> None:
        if self.window is None:
            self._build()
        assert self.saver_row is not None
        self.saver_row.set_colours([rgb_float_to_rgba(c) for c in rgb_colours])

    def _build(self) -> None:
        win = Gtk.Window(title="Colours")
        win.set_default_size(540, 320)
        win.set_resizable(False)
        win.set_position(Gtk.WindowPosition.CENTER)
        win.connect("delete-event", self._on_delete)

        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        outer.set_margin_top(16)
        outer.set_margin_bottom(16)
        outer.set_margin_start(18)
        outer.set_margin_end(18)
        win.add(outer)

        # Wallpaper section
        w_head = Gtk.Label(xalign=0.0)
        w_head.set_markup("<b>Wallpaper</b>")
        outer.pack_start(w_head, False, False, 0)

        self.wall_row = SwatchRow(2, 8, self._on_wall_swatches)
        outer.pack_start(self.wall_row, False, False, 2)

        edge_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        edge_lbl = Gtk.Label(label="Edges", xalign=0.0)
        sharp_lbl = Gtk.Label(label="sharp")
        sharp_lbl.get_style_context().add_class("dim-label")
        soft_lbl = Gtk.Label(label="soft")
        soft_lbl.get_style_context().add_class("dim-label")
        adj = Gtk.Adjustment(value=0.3, lower=0.0, upper=1.0, step_increment=0.02, page_increment=0.1)
        scale = Gtk.Scale(orientation=Gtk.Orientation.HORIZONTAL, adjustment=adj)
        scale.set_draw_value(False)
        scale.set_size_request(240, -1)
        scale.connect("value-changed", self._on_edges_changed)
        self.edges_scale = scale
        edge_box.pack_start(edge_lbl, False, False, 0)
        edge_box.pack_start(sharp_lbl, False, False, 4)
        edge_box.pack_start(scale, False, False, 0)
        edge_box.pack_start(soft_lbl, False, False, 4)
        outer.pack_start(edge_box, False, False, 2)

        w_btns = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        for title, scheme in (
            ("Default Colours", "colour"),
            ("Black & White", "blackAndWhite"),
            ("Boulder Opal", "boulderOpal"),
        ):
            b = Gtk.Button(label=title)
            b.connect("clicked", lambda _w, sc=scheme: self.on_preset(sc))
            w_btns.pack_start(b, False, False, 0)
        outer.pack_start(w_btns, False, False, 4)

        outer.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 6)

        # Screensaver section
        s_head = Gtk.Label(xalign=0.0)
        s_head.set_markup("<b>Screensaver</b>")
        outer.pack_start(s_head, False, False, 0)

        s_about = Gtk.Label(
            label="The colours behind the melting picture. They follow one another slowly.",
            xalign=0.0,
        )
        s_about.get_style_context().add_class("dim-label")
        outer.pack_start(s_about, False, False, 0)

        self.saver_row = SwatchRow(1, 8, self._on_saver_swatches)
        outer.pack_start(self.saver_row, False, False, 2)

        s_btns = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        b_def = Gtk.Button(label="Default Colours")
        b_def.connect("clicked", lambda _w: self.on_saver(None))
        b_prev = Gtk.Button(label="Preview")
        b_prev.set_tooltip_text("Shows the Melt screensaver now. Any key or mouse movement ends it.")
        b_prev.connect("clicked", lambda _w: self.on_preview())
        s_btns.pack_start(b_def, False, False, 0)
        s_btns.pack_start(b_prev, False, False, 0)
        outer.pack_start(s_btns, False, False, 4)

        self.window = win

    def _on_delete(self, win: Gtk.Window, _event) -> bool:
        win.hide()
        return True

    def _on_wall_swatches(self, rgbas: list[Gdk.RGBA]) -> None:
        if self._syncing or self.edges_scale is None:
            return
        self.on_wallpaper([rgba_to_hex(c) for c in rgbas], float(self.edges_scale.get_value()))

    def _on_edges_changed(self, scale: Gtk.Scale) -> None:
        if self._syncing or self.wall_row is None:
            return
        self.on_wallpaper([rgba_to_hex(c) for c in self.wall_row.colours], float(scale.get_value()))

    def _on_saver_swatches(self, rgbas: list[Gdk.RGBA]) -> None:
        if self._syncing:
            return
        self.on_saver([rgba_to_rgb_float(c) for c in rgbas])
