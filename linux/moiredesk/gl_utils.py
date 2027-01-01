"""Shared OpenGL 3.3 Core helpers for MoireDesk Linux."""

from __future__ import annotations

import ctypes
from typing import Any, Mapping, Sequence

import numpy as np
from OpenGL.GL import (
    GL_ACTIVE_UNIFORMS,
    GL_CLAMP_TO_EDGE,
    GL_COLOR_ATTACHMENT0,
    GL_COMPILE_STATUS,
    GL_FLOAT,
    GL_FRAGMENT_SHADER,
    GL_FRAMEBUFFER,
    GL_FRAMEBUFFER_COMPLETE,
    GL_LINEAR,
    GL_LINK_STATUS,
    GL_NEAREST,
    GL_R32F,
    GL_RED,
    GL_RG,
    GL_RG8,
    GL_RGBA,
    GL_RGBA32F,
    GL_RGBA8,
    GL_TEXTURE0,
    GL_TEXTURE_2D,
    GL_TEXTURE_MAG_FILTER,
    GL_TEXTURE_MIN_FILTER,
    GL_TEXTURE_WRAP_S,
    GL_TEXTURE_WRAP_T,
    GL_TRIANGLES,
    GL_UNSIGNED_BYTE,
    GL_VERTEX_SHADER,
    glActiveTexture,
    glAttachShader,
    glBindFramebuffer,
    glBindTexture,
    glBindVertexArray,
    glCheckFramebufferStatus,
    glCompileShader,
    glCreateProgram,
    glCreateShader,
    glDeleteFramebuffers,
    glDeleteProgram,
    glDeleteShader,
    glDeleteTextures,
    glDeleteVertexArrays,
    glDrawArrays,
    glDrawBuffers,
    glFramebufferTexture2D,
    glGenFramebuffers,
    glGenTextures,
    glGenVertexArrays,
    glGetActiveUniform,
    glGetProgramInfoLog,
    glGetProgramiv,
    glGetShaderInfoLog,
    glGetShaderiv,
    glGetUniformLocation,
    glLinkProgram,
    glShaderSource,
    glTexImage2D,
    glTexParameteri,
    glUniform1f,
    glUniform1i,
    glUniform2f,
    glUniform3f,
    glUniform4f,
    glUniform4fv,
    glUseProgram,
)

FULLSCREEN_VS = """#version 330 core
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
"""


class GLProgram:
    """Compiled GLSL 330 program with cached uniform locations."""

    def __init__(self, frag_src: str, vert_src: str = FULLSCREEN_VS, label: str = "shader"):
        vs = self._compile(GL_VERTEX_SHADER, vert_src, f"{label}:vert")
        fs = self._compile(GL_FRAGMENT_SHADER, frag_src, f"{label}:frag")
        prog = glCreateProgram()
        glAttachShader(prog, vs)
        glAttachShader(prog, fs)
        glLinkProgram(prog)
        glDeleteShader(vs)
        glDeleteShader(fs)
        if not glGetProgramiv(prog, GL_LINK_STATUS):
            log = glGetProgramInfoLog(prog)
            if isinstance(log, bytes):
                log = log.decode("utf-8", "replace")
            glDeleteProgram(prog)
            raise RuntimeError(f"Link failed ({label}): {log}")
        self.program = int(prog)
        self.uniforms: dict[str, int] = {}
        count = int(glGetProgramiv(self.program, GL_ACTIVE_UNIFORMS))
        for i in range(count):
            name, _size, _utype = glGetActiveUniform(self.program, i)
            if isinstance(name, bytes):
                name = name.decode("utf-8", "replace")
            base = name.split("[")[0]
            loc = int(glGetUniformLocation(self.program, base))
            if loc >= 0:
                self.uniforms[base] = loc

    @staticmethod
    def _compile(kind: int, src: str, label: str) -> int:
        s = glCreateShader(kind)
        glShaderSource(s, src)
        glCompileShader(s)
        if not glGetShaderiv(s, GL_COMPILE_STATUS):
            log = glGetShaderInfoLog(s)
            if isinstance(log, bytes):
                log = log.decode("utf-8", "replace")
            glDeleteShader(s)
            raise RuntimeError(f"Compile failed ({label}): {log}")
        return int(s)

    def use(self) -> None:
        glUseProgram(self.program)

    def set_uniforms(self, values: Mapping[str, Any]) -> None:
        for name, val in values.items():
            loc = self.uniforms.get(name)
            if loc is None or loc < 0:
                continue
            if isinstance(val, int) and not isinstance(val, bool):
                glUniform1i(loc, val)
            elif isinstance(val, (float, bool)):
                glUniform1f(loc, float(val))
            elif isinstance(val, np.ndarray):
                arr = np.ascontiguousarray(val, dtype=np.float32)
                if arr.ndim == 2 and arr.shape[1] == 4:
                    glUniform4fv(loc, arr.shape[0], arr)
                elif arr.size == 2:
                    glUniform2f(loc, float(arr.flat[0]), float(arr.flat[1]))
                elif arr.size == 3:
                    glUniform3f(loc, float(arr.flat[0]), float(arr.flat[1]), float(arr.flat[2]))
                elif arr.size == 4:
                    glUniform4f(loc, float(arr.flat[0]), float(arr.flat[1]), float(arr.flat[2]), float(arr.flat[3]))
            elif isinstance(val, (tuple, list)):
                n = len(val)
                if n == 2:
                    glUniform2f(loc, float(val[0]), float(val[1]))
                elif n == 3:
                    glUniform3f(loc, float(val[0]), float(val[1]), float(val[2]))
                elif n == 4:
                    glUniform4f(loc, float(val[0]), float(val[1]), float(val[2]), float(val[3]))
                elif n > 0 and isinstance(val[0], (tuple, list)):
                    arr = np.ascontiguousarray(val, dtype=np.float32)
                    glUniform4fv(loc, arr.shape[0], arr)

    def bind_textures(self, bindings: Sequence[tuple[str, int]]) -> None:
        for unit, (name, tex_id) in enumerate(bindings):
            glActiveTexture(GL_TEXTURE0 + unit)
            glBindTexture(GL_TEXTURE_2D, tex_id)
            loc = self.uniforms.get(name)
            if loc is not None and loc >= 0:
                glUniform1i(loc, unit)
        glActiveTexture(GL_TEXTURE0)

    def destroy(self) -> None:
        if self.program:
            glDeleteProgram(self.program)
            self.program = 0


def make_texture(
    width: int,
    height: int,
    internal_format: int = GL_RGBA8,
    fmt: int = GL_RGBA,
    dtype: int = GL_UNSIGNED_BYTE,
    linear: bool = True,
    data: Any = None,
) -> int:
    tex = int(glGenTextures(1))
    glBindTexture(GL_TEXTURE_2D, tex)
    glTexImage2D(GL_TEXTURE_2D, 0, internal_format, max(1, width), max(1, height), 0, fmt, dtype, data)
    filt = GL_LINEAR if linear else GL_NEAREST
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filt)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filt)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
    glBindTexture(GL_TEXTURE_2D, 0)
    return tex


def make_rgba8_tex(w: int, h: int, linear: bool = True) -> int:
    return make_texture(w, h, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, linear=linear)


def make_rg8_tex(w: int, h: int, linear: bool = True) -> int:
    return make_texture(w, h, GL_RG8, GL_RG, GL_UNSIGNED_BYTE, linear=linear)


def make_r32f_tex(w: int, h: int, linear: bool = False) -> int:
    return make_texture(w, h, GL_R32F, GL_RED, GL_FLOAT, linear=linear)


def make_rgba32f_tex(w: int, h: int, linear: bool = False) -> int:
    return make_texture(w, h, GL_RGBA32F, GL_RGBA, GL_FLOAT, linear=linear)


def make_fbo(*textures: int) -> int:
    fbo = int(glGenFramebuffers(1))
    glBindFramebuffer(GL_FRAMEBUFFER, fbo)
    attachments = []
    for i, tex in enumerate(textures):
        att = GL_COLOR_ATTACHMENT0 + i
        glFramebufferTexture2D(GL_FRAMEBUFFER, att, GL_TEXTURE_2D, tex, 0)
        attachments.append(att)
    buf_arr = (ctypes.c_uint * len(attachments))(*attachments)
    glDrawBuffers(len(attachments), buf_arr)
    status = glCheckFramebufferStatus(GL_FRAMEBUFFER)
    glBindFramebuffer(GL_FRAMEBUFFER, 0)
    if status != GL_FRAMEBUFFER_COMPLETE:
        glDeleteFramebuffers(1, [fbo])
        raise RuntimeError(f"Incomplete FBO: 0x{int(status):x}")
    return fbo


def delete_textures(*texs: int | None) -> None:
    ids = [int(t) for t in texs if t]
    if ids:
        glDeleteTextures(len(ids), ids)


def delete_fbos(*fbos: int | None) -> None:
    ids = [int(f) for f in fbos if f]
    if ids:
        glDeleteFramebuffers(len(ids), ids)


def make_empty_vao() -> int:
    return int(glGenVertexArrays(1))


def delete_vao(vao: int | None) -> None:
    if vao:
        glDeleteVertexArrays(1, [int(vao)])


def draw_fullscreen_triangle(vao: int) -> None:
    glBindVertexArray(vao)
    glDrawArrays(GL_TRIANGLES, 0, 3)
    glBindVertexArray(0)
