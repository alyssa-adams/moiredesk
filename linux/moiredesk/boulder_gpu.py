"""Boulder Opal GPU renderer (OpenGL 3.3 Core).

Pre-bakes static ironstone & Bragg crystal maps once per resolution / bake_key,
then renders live hover frames with zero procedural noise.
"""

from __future__ import annotations

from OpenGL.GL import (
    GL_FRAMEBUFFER,
    GL_FRAMEBUFFER_BINDING,
    glBindFramebuffer,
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
    make_rg8_tex,
    make_rgba8_tex,
)
from .settings import BoulderOpalSettings
from .shaders_boulder import BAKE_FIELDS_FS, BAKE_STONE_FS, SHOW_FS


class BoulderOpalRenderer:
    """Owns GL programs and pre-baked stone/crystal textures for one GL context."""

    def __init__(self) -> None:
        self.vao = 0
        self.stone_prog: GLProgram | None = None
        self.fields_prog: GLProgram | None = None
        self.show_prog: GLProgram | None = None

        self.w = 0
        self.h = 0
        self.hw = 0
        self.hh = 0
        self.baked_key: tuple | None = None

        self.base_tex = 0
        self.geo_tex = 0
        self.spark_tex = 0
        self.l1_tex = 0
        self.l2_tex = 0
        self.nopal_tex = 0
        self.fbo_stone = 0
        self.fbo_fields = 0

    def realize(self) -> None:
        if self.stone_prog is not None:
            return
        self.vao = make_empty_vao()
        self.stone_prog = GLProgram(BAKE_STONE_FS, label="boulder_bake_stone")
        self.fields_prog = GLProgram(BAKE_FIELDS_FS, label="boulder_bake_fields")
        self.show_prog = GLProgram(SHOW_FS, label="boulder_show")

    def release_cache(self) -> None:
        delete_textures(
            self.base_tex,
            self.geo_tex,
            self.spark_tex,
            self.l1_tex,
            self.l2_tex,
            self.nopal_tex,
        )
        delete_fbos(self.fbo_stone, self.fbo_fields)
        self.base_tex = self.geo_tex = self.spark_tex = 0
        self.l1_tex = self.l2_tex = self.nopal_tex = 0
        self.fbo_stone = self.fbo_fields = 0
        self.w = self.h = self.hw = self.hh = 0
        self.baked_key = None

    def destroy(self) -> None:
        self.release_cache()
        for p in (self.stone_prog, self.fields_prog, self.show_prog):
            if p is not None:
                p.destroy()
        self.stone_prog = self.fields_prog = self.show_prog = None
        delete_vao(self.vao)
        self.vao = 0

    def _ensure_bake(
        self,
        width: int,
        height: int,
        scale: float,
        settings: BoulderOpalSettings,
    ) -> None:
        w = max(2, int(width))
        h = max(2, int(height))
        pt_scale = 1.5 / max(1.0, float(scale))
        key = (w, h, round(pt_scale, 4), settings.bake_key)
        if key == self.baked_key and self.base_tex:
            return

        hw = max(1, (w + 1) // 2)
        hh = max(1, (h + 1) // 2)
        if w != self.w or h != self.h or not self.base_tex:
            self.release_cache()
            self.base_tex = make_rgba8_tex(w, h, linear=False)
            self.geo_tex = make_rgba8_tex(w, h, linear=False)
            self.spark_tex = make_rgba8_tex(w, h, linear=False)
            self.l1_tex = make_rgba8_tex(hw, hh, linear=True)
            self.l2_tex = make_rgba8_tex(hw, hh, linear=True)
            self.nopal_tex = make_rg8_tex(hw, hh, linear=True)
            self.fbo_stone = make_fbo(self.base_tex, self.geo_tex, self.spark_tex)
            self.fbo_fields = make_fbo(self.l1_tex, self.l2_tex, self.nopal_tex)
            self.w, self.h, self.hw, self.hh = w, h, hw, hh

        p = settings.params
        assert self.stone_prog is not None and self.fields_prog is not None

        # Pass 1A: Full-res static stone & fractures
        glBindFramebuffer(GL_FRAMEBUFFER, self.fbo_stone)
        glViewport(0, 0, w, h)
        self.stone_prog.use()
        self.stone_prog.set_uniforms({
            "uSeed": (settings.seedX, settings.seedY),
            "uPtScale": pt_scale,
            "uGeoMode": float(settings.style),
            "uMacroScale": p["macroScale"],
            "uSubScale": p["subScale"],
            "uRockGrainAmp": p["rockGrainAmp"],
            "uMilkyAmt": p["milkyAmt"],
            "uMilkyRim": p["milkyRim"],
            "uPoolBias": settings.poolBias,
            "uVeinBoost": settings.veinBoost,
            "uRockPinfire": p["rockPinfire"],
            "uRockDark": p["rockDark"],
            "uRockMid": p["rockMid"],
            "uRockLight": p["rockLight"],
            "uRockWarm": p["rockWarm"],
        })
        draw_fullscreen_triangle(self.vao)

        # Pass 1B: Half-res smooth opal Bragg crystal fields
        glBindFramebuffer(GL_FRAMEBUFFER, self.fbo_fields)
        glViewport(0, 0, hw, hh)
        self.fields_prog.use()
        self.fields_prog.set_uniforms({
            "uSeed": (settings.seedX, settings.seedY),
            "uPtScale": pt_scale,
        })
        draw_fullscreen_triangle(self.vao)

        self.baked_key = key

    def draw(
        self,
        width: int,
        height: int,
        scale: float,
        light_x_gl: float,
        light_y_gl: float,
        settings: BoulderOpalSettings,
    ) -> None:
        """Render Boulder Opal into the currently bound framebuffer (e.g. Gtk.GLArea)."""
        if self.show_prog is None:
            self.realize()
        prev_fbo = int(glGetIntegerv(GL_FRAMEBUFFER_BINDING))
        self._ensure_bake(width, height, scale, settings)

        pt_scale = 1.5 / max(1.0, float(scale))
        p = settings.params
        assert self.show_prog is not None

        glBindFramebuffer(GL_FRAMEBUFFER, prev_fbo)
        glViewport(0, 0, max(1, int(width)), max(1, int(height)))
        self.show_prog.use()
        self.show_prog.bind_textures([
            ("uBase", self.base_tex),
            ("uGeo", self.geo_tex),
            ("uSpark", self.spark_tex),
            ("uL1", self.l1_tex),
            ("uL2", self.l2_tex),
            ("uNopal", self.nopal_tex),
        ])
        self.show_prog.set_uniforms({
            "uRes": (float(width), float(height)),
            "uLight": (float(light_x_gl), float(light_y_gl)),
            "uPtScale": pt_scale,
            "uHoverSize": settings.hoverSize,
            "uHoverBright": settings.hoverBright,
            "uHoverShift": settings.hoverShift,
            "uLightZ": settings.lightZ,
            "uFireGain": settings.fireGain,
            "uPolish": settings.polish,
            "uParallax": settings.parallax,
            "uAmbient": settings.ambient,
            "uHueShift": settings.hueShift,
            "uStoneLight": settings.stoneLight,
            "uPinScale": settings.pinScale,
            "uMilkyScale": settings.milkyScale,
            "uSpecMode": p["specMode"],
            "uHueOffset": p["hueOffset"],
            "uHueSpan": p["hueSpan"],
            "uRollAmp": p["rollAmp"],
            "uFeatherAmp": p["featherAmp"],
            "uGlintAmp": p["glintAmp"],
            "uRockPinfire": p["rockPinfire"],
            "uPolishOpal": p["polishOpal"],
            "uPotchDark": p["potchDark"],
            "uPotchMilky": p["potchMilky"],
        })
        draw_fullscreen_triangle(self.vao)
        glUseProgram(0)
