"""Swirling colour moiré GPU renderer (OpenGL 3.3 Core).

Matches Sources/MoireGPU.swift:
  - Computes the band field once per monitor geometry into an R32F texture
  - Maintains ping-pong R32F extra-turn textures updated near the pointer
  - Recolours the full screen every frame with sRGB/OKLab/OKLCh blending, palEdge, edgeAA, and grading
"""

from __future__ import annotations

import math

import numpy as np
from OpenGL.GL import (
    GL_COLOR_BUFFER_BIT,
    GL_FRAMEBUFFER,
    GL_FRAMEBUFFER_BINDING,
    glBindFramebuffer,
    glClear,
    glClearColor,
    glGetIntegerv,
    glUseProgram,
    glViewport,
)

from .gl_utils import (
    GLProgram,
    delete_fbos,
    delete_textures,
    delete_vao,
    draw_fullscreen_triangle,
    make_empty_vao,
    make_fbo,
    make_r32f_tex,
)
from .settings import MoireSettings
from .shaders_moire import MOIRE_FIELD_FS, MOIRE_SPIN_SHOW_FS, MOIRE_SPIN_STEP_FS


def _palette_arrays(s: MoireSettings) -> tuple[np.ndarray, np.ndarray]:
    pal = np.zeros((8, 4), dtype=np.float32)
    pal[:, 3] = 1.0
    for i, c in enumerate(s.palette[:8]):
        pal[i, 0] = ((c >> 16) & 255) / 255.0
        pal[i, 1] = ((c >> 8) & 255) / 255.0
        pal[i, 2] = (c & 255) / 255.0

    lab = np.zeros((8, 4), dtype=np.float32)
    lab[:, 3] = 1.0
    for i in range(8):
        def lin(x: float) -> float:
            return x / 12.92 if x <= 0.04045 else pow((x + 0.055) / 1.055, 2.4)

        r = lin(float(pal[i, 0]))
        g = lin(float(pal[i, 1]))
        b = lin(float(pal[i, 2]))
        l = math.copysign(abs(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1.0 / 3.0),
                          0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        m = math.copysign(abs(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1.0 / 3.0),
                          0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        sc = math.copysign(abs(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1.0 / 3.0),
                           0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        lab[i, 0] = 0.2104542553 * l + 0.7936177850 * m - 0.0040720059 * sc
        lab[i, 1] = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * sc
        lab[i, 2] = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * sc
    return pal, lab


class MoireRenderer:
    """Owns GL programs and band/extra-turn textures for one GL context."""

    def __init__(self) -> None:
        self.vao = 0
        self.field_prog: GLProgram | None = None
        self.step_prog: GLProgram | None = None
        self.show_prog: GLProgram | None = None

        self.w = 0
        self.h = 0
        self.field_key: tuple | None = None
        self.band_tex = 0
        self.band_fbo = 0
        self.extra_tex = [0, 0]
        self.extra_fbo = [0, 0]
        self.cur = 0

    def realize(self) -> None:
        if self.field_prog is not None:
            return
        self.vao = make_empty_vao()
        self.field_prog = GLProgram(MOIRE_FIELD_FS, label="moire_field")
        self.step_prog = GLProgram(MOIRE_SPIN_STEP_FS, label="moire_spin_step")
        self.show_prog = GLProgram(MOIRE_SPIN_SHOW_FS, label="moire_spin_show")

    def release_cache(self) -> None:
        delete_textures(self.band_tex, self.extra_tex[0], self.extra_tex[1])
        delete_fbos(self.band_fbo, self.extra_fbo[0], self.extra_fbo[1])
        self.band_tex = self.band_fbo = 0
        self.extra_tex = [0, 0]
        self.extra_fbo = [0, 0]
        self.cur = 0
        self.w = self.h = 0
        self.field_key = None

    def destroy(self) -> None:
        self.release_cache()
        for p in (self.field_prog, self.step_prog, self.show_prog):
            if p is not None:
                p.destroy()
        self.field_prog = self.step_prog = self.show_prog = None
        delete_vao(self.vao)
        self.vao = 0

    def _ensure_field(
        self,
        width: int,
        height: int,
        scale: float,
        origin_x: float,
        origin_y_bottom: float,
        settings: MoireSettings,
    ) -> None:
        w = max(2, int(width))
        h = max(2, int(height))
        sc = max(1.0, float(scale))
        unit = settings.scale * (settings.textureScale / sc) if settings.textureScale is not None else settings.scale
        key = (w, h, round(sc, 3), round(origin_x, 1), round(origin_y_bottom, 1),
               round(unit, 3), round(settings.bands, 3), round(settings.warp, 3))
        if key == self.field_key and self.band_tex:
            return

        if w != self.w or h != self.h or not self.band_tex:
            self.release_cache()
            self.band_tex = make_r32f_tex(w, h, linear=False)
            self.band_fbo = make_fbo(self.band_tex)
            self.extra_tex = [make_r32f_tex(w, h, linear=False), make_r32f_tex(w, h, linear=False)]
            self.extra_fbo = [make_fbo(self.extra_tex[0]), make_fbo(self.extra_tex[1])]
            self.cur = 0
            for fbo in self.extra_fbo:
                glBindFramebuffer(GL_FRAMEBUFFER, fbo)
                glViewport(0, 0, w, h)
                glClearColor(0.0, 0.0, 0.0, 0.0)
                glClear(GL_COLOR_BUFFER_BIT)
            self.w, self.h = w, h

        assert self.field_prog is not None
        glBindFramebuffer(GL_FRAMEBUFFER, self.band_fbo)
        glViewport(0, 0, w, h)
        self.field_prog.use()
        self.field_prog.set_uniforms({
            "uOrigin": (origin_x, origin_y_bottom),
            "uScale": sc,
            "uUnit": unit,
            "uBands": settings.bands,
            "uWarp": settings.warp,
        })
        draw_fullscreen_triangle(self.vao)
        self.field_key = key

    def draw_spin(
        self,
        width: int,
        height: int,
        scale: float,
        origin_x: float,
        origin_y_bottom: float,
        turn: float,
        cursor_x_gl: float,
        cursor_y_gl: float,
        amount: float,
        settings: MoireSettings,
    ) -> None:
        if self.show_prog is None:
            self.realize()
        prev_fbo = int(glGetIntegerv(GL_FRAMEBUFFER_BINDING))
        self._ensure_field(width, height, scale, origin_x, origin_y_bottom, settings)

        sc = max(1.0, float(scale))
        if amount > 0.0:
            reach_px = settings.extent * sc
            if (-reach_px <= cursor_x_gl <= width + reach_px) and (-reach_px <= cursor_y_gl <= height + reach_px):
                assert self.step_prog is not None
                dst = 1 - self.cur
                glBindFramebuffer(GL_FRAMEBUFFER, self.extra_fbo[dst])
                glViewport(0, 0, self.w, self.h)
                self.step_prog.use()
                self.step_prog.bind_textures([("uExtra", self.extra_tex[self.cur])])
                self.step_prog.set_uniforms({
                    "uCursor": (float(cursor_x_gl), float(cursor_y_gl)),
                    "uInvSize": 1.0 / max(1.0, settings.spinSize * sc),
                    "uAmount": float(amount),
                })
                draw_fullscreen_triangle(self.vao)
                self.cur = dst

        pal, lab = _palette_arrays(settings)
        assert self.show_prog is not None
        glBindFramebuffer(GL_FRAMEBUFFER, prev_fbo)
        glViewport(0, 0, max(1, int(width)), max(1, int(height)))
        self.show_prog.use()
        self.show_prog.bind_textures([
            ("uBand", self.band_tex),
            ("uExtra", self.extra_tex[self.cur]),
        ])
        self.show_prog.set_uniforms({
            "uRes": (float(self.w), float(self.h)),
            "uSpinG": float(turn),
            "uPalN": float(min(8, max(1, len(settings.palette)))),
            "uPalSmooth": settings.palSmooth,
            "uPalShift": settings.palShift,
            "uPalEdge": settings.palEdge,
            "uEdgeAA": settings.edgeAA,
            "uBlend": settings.blend,
            "uGap": settings.gap,
            "uContrast": settings.contrast,
            "uBright": settings.bright,
            "uGamma": max(0.05, settings.gamma),
            "uSat": settings.sat,
            "uPal": pal,
            "uLab": lab,
        })
        draw_fullscreen_triangle(self.vao)
        glUseProgram(0)
