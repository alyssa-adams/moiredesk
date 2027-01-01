"""Melt screensaver GPU renderer (OpenGL 3.3 Core).

Matches Sources/MeltRenderer.swift:
  - Uploads each monitor's live screenshot at full resolution into uOrig (bottom-up RGBA8)
  - Initializes ping-pong state (RGBA8) & extra (RG8: hole, pristine) + per-column waterfalls (RGBA32F)
  - Steps simulation at sim_w x sim_h and renders crisp untouched pixels + melting paint +
    live TV static, frost sparkles, and sunlit suncatcher rainbow/picked-colour prisms
"""

from __future__ import annotations

import random

import numpy as np
from OpenGL.GL import (
    GL_FRAMEBUFFER,
    GL_FRAMEBUFFER_BINDING,
    GL_RGBA,
    GL_RGBA8,
    GL_UNPACK_ALIGNMENT,
    GL_UNSIGNED_BYTE,
    glBindFramebuffer,
    glGetIntegerv,
    glPixelStorei,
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
    make_rg8_tex,
    make_rgba32f_tex,
    make_rgba8_tex,
    make_texture,
)
from .settings import MeltSettings
from .shaders_melt import MELT_COLUMNS_FS, MELT_INIT_FS, MELT_SHOW_FS, MELT_STEP_FS


class MeltRenderer:
    """One Melt GPU simulation & renderer per monitor."""

    def __init__(
        self,
        rgba_bottom_up: np.ndarray,
        settings: MeltSettings,
        sim_scale: float = 1.0,
        seed: int | None = None,
    ) -> None:
        self.rgba = np.ascontiguousarray(rgba_bottom_up, dtype=np.uint8)
        self.orig_h, self.orig_w = int(self.rgba.shape[0]), int(self.rgba.shape[1])
        div = max(1.0, float(sim_scale))
        self.sim_w = max(16, int(round(self.orig_w / div)))
        self.sim_h = max(16, int(round(self.orig_h / div)))
        self.settings = settings
        self.seed = float(seed if seed is not None else random.randint(0, 99999))

        self.time = 0.0
        self.frame = 0.0
        self.cur = 0

        self.vao = 0
        self.init_prog: GLProgram | None = None
        self.cols_prog: GLProgram | None = None
        self.step_prog: GLProgram | None = None
        self.show_prog: GLProgram | None = None

        self.orig_tex = 0
        self.cols_tex = 0
        self.cols_fbo = 0
        self.state_tex = [0, 0]
        self.extra_tex = [0, 0]
        self.step_fbo = [0, 0]

        self.pal = np.zeros((8, 4), dtype=np.float32)
        self.pal[:, 3] = 1.0
        self.pal_n = 0.0
        if settings.behind:
            picked = settings.behind[:8]
            self.pal_n = float(len(picked))
            for i, col in enumerate(picked):
                self.pal[i, 0] = float(col[0])
                self.pal[i, 1] = float(col[1])
                self.pal[i, 2] = float(col[2])

    @property
    def ramp(self) -> float:
        x = (self.time - self.settings.delay) / max(self.settings.buildUp, 1e-4)
        if x <= 0.0:
            return 0.0
        if x >= 1.0:
            return 1.0
        return x * x * (3.0 - 2.0 * x)

    def realize(self) -> None:
        if self.init_prog is not None:
            return
        prev_fbo = int(glGetIntegerv(GL_FRAMEBUFFER_BINDING))

        self.vao = make_empty_vao()
        self.init_prog = GLProgram(MELT_INIT_FS, label="melt_init")
        self.cols_prog = GLProgram(MELT_COLUMNS_FS, label="melt_columns")
        self.step_prog = GLProgram(MELT_STEP_FS, label="melt_step")
        self.show_prog = GLProgram(MELT_SHOW_FS, label="melt_show")

        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        self.orig_tex = make_texture(
            self.orig_w, self.orig_h, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE,
            linear=True, data=self.rgba,
        )
        # Drop CPU copy once uploaded to VRAM
        self.rgba = np.empty((0, 0, 4), dtype=np.uint8)

        self.state_tex = [make_rgba8_tex(self.sim_w, self.sim_h, linear=True),
                          make_rgba8_tex(self.sim_w, self.sim_h, linear=True)]
        self.extra_tex = [make_rg8_tex(self.sim_w, self.sim_h, linear=True),
                          make_rg8_tex(self.sim_w, self.sim_h, linear=True)]
        self.step_fbo = [make_fbo(self.state_tex[0], self.extra_tex[0]),
                         make_fbo(self.state_tex[1], self.extra_tex[1])]
        self.cols_tex = make_rgba32f_tex(self.sim_w, 1, linear=False)
        self.cols_fbo = make_fbo(self.cols_tex)

        # Pass 0A: copy screenshot into simulation state[0] + extra[0] (all pristine)
        glBindFramebuffer(GL_FRAMEBUFFER, self.step_fbo[0])
        glViewport(0, 0, self.sim_w, self.sim_h)
        self.init_prog.use()
        self.init_prog.bind_textures([("uOrig", self.orig_tex)])
        self.init_prog.set_uniforms({"uSimRes": (float(self.sim_w), float(self.sim_h))})
        draw_fullscreen_triangle(self.vao)

        # Pass 0B: compute per-column waterfalls once for this run
        s = self.settings
        k = float(self.sim_h) / s.referenceHeight
        glBindFramebuffer(GL_FRAMEBUFFER, self.cols_fbo)
        glViewport(0, 0, self.sim_w, 1)
        self.cols_prog.use()
        self.cols_prog.set_uniforms({
            "uSeed": self.seed,
            "uWfSpacing": s.wfSpacing * k,
            "uWfCover": s.wfCover,
            "uWfEdge": s.wfEdge,
            "uWfStagger": s.wfStagger,
            "uDelay": s.delay,
            "uDripVar": s.dripVar,
        })
        draw_fullscreen_triangle(self.vao)

        glBindFramebuffer(GL_FRAMEBUFFER, prev_fbo)
        glUseProgram(0)

    def step(self, dt: float) -> None:
        if self.step_prog is None:
            return
        prev_fbo = int(glGetIntegerv(GL_FRAMEBUFFER_BINDING))
        self.time += dt
        self.frame += 1.0
        dst = 1 - self.cur
        s = self.settings
        k = float(self.sim_h) / s.referenceHeight

        glBindFramebuffer(GL_FRAMEBUFFER, self.step_fbo[dst])
        glViewport(0, 0, self.sim_w, self.sim_h)
        self.step_prog.use()
        self.step_prog.bind_textures([
            ("uState", self.state_tex[self.cur]),
            ("uExtra", self.extra_tex[self.cur]),
            ("uCols", self.cols_tex),
        ])
        self.step_prog.set_uniforms({
            "uRes": (float(self.sim_w), float(self.sim_h)),
            "uFrame": self.frame,
            "uDt": float(dt),
            "uTime": self.time,
            "uDelay": s.delay,
            "uBuildUp": s.buildUp,
            "uSeed": self.seed,
            "uBrightPow": s.brightPow,
            "uGravity": s.gravity * k,
            "uMaxSpeed": s.maxSpeed * k,
            "uDrag": s.drag,
            "uWobble": s.wobble,
            "uSmooth": s.smooth,
        })
        draw_fullscreen_triangle(self.vao)
        self.cur = dst
        glBindFramebuffer(GL_FRAMEBUFFER, prev_fbo)
        glUseProgram(0)

    def draw(self, out_w: int, out_h: int) -> None:
        if self.show_prog is None:
            return
        s = self.settings
        glViewport(0, 0, max(1, int(out_w)), max(1, int(out_h)))
        self.show_prog.use()
        self.show_prog.bind_textures([
            ("uState", self.state_tex[self.cur]),
            ("uExtra", self.extra_tex[self.cur]),
            ("uOrig", self.orig_tex),
        ])
        self.show_prog.set_uniforms({
            "uOutRes": (float(out_w), float(out_h)),
            "uT": self.time,
            "uRamp": self.ramp,
            "uHue": s.hue,
            "uHueSpeed": s.hueSpeed,
            "uHueScale": s.hueScale,
            "uChroma": s.chroma * float(out_h) / s.referenceHeight,
            "uBhSpeed": s.bhSpeed,
            "uBhSpread": s.bhSpread,
            "uBhSat": s.bhSat,
            "uBhBright": s.bhBright,
            "uTvStatic": s.tvStatic,
            "uTvPixel": s.tvPixel,
            "uTvSpeed": s.tvSpeed,
            "uStTone": s.stTone,
            "uStContrast": s.stContrast,
            "uStGrain": s.stGrain,
            "uStCrackle": s.stCrackle,
            "uStCrackleSharp": s.stCrackleSharp,
            "uStSparkle": s.stSparkle,
            "uStSparkleSpeed": s.stSparkleSpeed,
            "uSunDensity": s.sunDensity,
            "uSunStrength": s.sunStrength,
            "uSunSize": s.sunSize,
            "uSunSoft": s.sunSoft,
            "uSunElong": s.sunElong,
            "uSunStar": s.sunStar,
            "uSunStarSize": s.sunStarSize,
            "uSunDrift": s.sunDrift,
            "uSunWhite": s.sunWhite,
            "uPalN": self.pal_n,
            "uPal": self.pal,
        })
        draw_fullscreen_triangle(self.vao)
        glUseProgram(0)

    def destroy(self) -> None:
        delete_textures(
            self.orig_tex, self.cols_tex,
            self.state_tex[0], self.state_tex[1],
            self.extra_tex[0], self.extra_tex[1],
        )
        delete_fbos(self.cols_fbo, self.step_fbo[0], self.step_fbo[1])
        for p in (self.init_prog, self.cols_prog, self.step_prog, self.show_prog):
            if p is not None:
                p.destroy()
        self.init_prog = self.cols_prog = self.step_prog = self.show_prog = None
        delete_vao(self.vao)
        self.vao = 0
