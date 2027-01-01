"""Settings, presets, and JSON persistence for MoireDesk Linux.

Matches Sources/BoulderOpalSettings.swift, Sources/MoireSettings.swift,
and Sources/MeltSettings.swift, including full JSON import/export parity
with playground/boulder-opal.html.
"""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
import json
import math
import os
from typing import Any


CONFIG_DIR = os.path.join(
    os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")),
    "moiredesk",
)
CONFIG_PATH = os.path.join(CONFIG_DIR, "config.json")


def _clamp(val: float, lo: float, hi: float) -> float:
    if not math.isfinite(val):
        return lo
    return min(hi, max(lo, float(val)))


# ---------------------------------------------------------------------------
# Boulder Opal
# ---------------------------------------------------------------------------

BOULDER_STYLES: list[dict[str, Any]] = [
    {
        "id": 0,
        "title": "1. Lightning Ironstone",
        "short": "Lightning",
        "rockDark": (0.11, 0.068, 0.042),
        "rockMid": (0.29, 0.19, 0.115),
        "rockLight": (0.46, 0.32, 0.20),
        "rockWarm": (0.38, 0.23, 0.12),
        "rockGrainAmp": 0.54,
        "macroScale": 0.0052,
        "subScale": 0.0135,
        "potchDark": (0.012, 0.032, 0.10),
        "potchMilky": (0.09, 0.20, 0.34),
        "milkyAmt": 0.22,
        "milkyRim": 0.05,
        "specMode": 0.0,
        "hueOffset": 0.12,
        "hueSpan": 0.92,
        "rollAmp": 2.40,
        "featherAmp": 2.15,
        "glintAmp": 2.00,
        "rockPinfire": 0.0,
        "polishOpal": 0.95,
    },
    {
        "id": 1,
        "title": "2. Breccia Blue-Emerald",
        "short": "Breccia",
        "rockDark": (0.11, 0.068, 0.038),
        "rockMid": (0.30, 0.20, 0.105),
        "rockLight": (0.48, 0.34, 0.19),
        "rockWarm": (0.40, 0.26, 0.12),
        "rockGrainAmp": 0.65,
        "macroScale": 0.0068,
        "subScale": 0.0175,
        "potchDark": (0.025, 0.08, 0.20),
        "potchMilky": (0.38, 0.64, 0.74),
        "milkyAmt": 0.62,
        "milkyRim": 0.34,
        "specMode": 1.0,
        "hueOffset": 0.10,
        "hueSpan": 0.88,
        "rollAmp": 2.35,
        "featherAmp": 2.20,
        "glintAmp": 2.00,
        "rockPinfire": 0.0,
        "polishOpal": 0.85,
    },
    {
        "id": 2,
        "title": "3. Spiderweb Cobalt",
        "short": "Spiderweb",
        "rockDark": (0.10, 0.072, 0.055),
        "rockMid": (0.26, 0.19, 0.14),
        "rockLight": (0.42, 0.33, 0.25),
        "rockWarm": (0.34, 0.24, 0.14),
        "rockGrainAmp": 0.60,
        "macroScale": 0.0072,
        "subScale": 0.0195,
        "potchDark": (0.018, 0.048, 0.18),
        "potchMilky": (0.14, 0.32, 0.56),
        "milkyAmt": 0.32,
        "milkyRim": 0.12,
        "specMode": 2.0,
        "hueOffset": 0.02,
        "hueSpan": 0.82,
        "rollAmp": 2.50,
        "featherAmp": 2.25,
        "glintAmp": 2.10,
        "rockPinfire": 0.0,
        "polishOpal": 0.95,
    },
    {
        "id": 3,
        "title": "4. Ochre Fire Matrix",
        "short": "Ochre Matrix",
        "rockDark": (0.14, 0.08, 0.032),
        "rockMid": (0.40, 0.26, 0.095),
        "rockLight": (0.62, 0.44, 0.17),
        "rockWarm": (0.58, 0.37, 0.085),
        "rockGrainAmp": 0.66,
        "macroScale": 0.0056,
        "subScale": 0.0145,
        "potchDark": (0.035, 0.07, 0.20),
        "potchMilky": (0.44, 0.62, 0.80),
        "milkyAmt": 0.58,
        "milkyRim": 0.22,
        "specMode": 3.0,
        "hueOffset": 0.14,
        "hueSpan": 1.00,
        "rollAmp": 2.35,
        "featherAmp": 2.20,
        "glintAmp": 2.20,
        "rockPinfire": 2.00,
        "polishOpal": 0.90,
    },
]


def parse_boulder_style(val: Any) -> int | None:
    if isinstance(val, int) and 0 <= val < len(BOULDER_STYLES):
        return val
    if isinstance(val, float) and 0 <= int(val) < len(BOULDER_STYLES):
        return int(val)
    if isinstance(val, str):
        s = val.strip().lower()
        for st in BOULDER_STYLES:
            if st["title"].lower() == s:
                return st["id"]
        if "lightning" in s or s.startswith("1"):
            return 0
        if "breccia" in s or s.startswith("2"):
            return 1
        if "spiderweb" in s or s.startswith("3"):
            return 2
        if "ochre" in s or s.startswith("4"):
            return 3
    return None


@dataclass
class BoulderOpalSettings:
    # Style & layout (triggers GPU re-bake)
    style: int = 3
    poolBias: float = -0.05
    veinBoost: float = 0.90
    seedX: float = 0.0
    seedY: float = 0.0

    # Live cursor hover light (opal only — instant uniforms)
    hoverSize: float = 0.61
    hoverBright: float = 0.00
    hoverShift: float = 0.46
    lightZ: float = 0.59

    # Opal fire & optics
    fireGain: float = 0.74
    polish: float = 1.90
    parallax: float = 8.0
    ambient: float = 0.34
    hueShift: float = -0.40

    # Stone & matrix mix
    stoneLight: float = 1.04
    pinScale: float = 0.45
    milkyScale: float = 1.35

    @property
    def params(self) -> dict[str, Any]:
        idx = max(0, min(len(BOULDER_STYLES) - 1, int(self.style)))
        return BOULDER_STYLES[idx]

    @property
    def bake_key(self) -> tuple[int, float, float, float, float]:
        return (
            int(self.style),
            round(self.poolBias, 4),
            round(self.veinBoost, 4),
            round(self.seedX, 2),
            round(self.seedY, 2),
        )

    def clamped(self) -> "BoulderOpalSettings":
        return BoulderOpalSettings(
            style=max(0, min(3, int(self.style))),
            poolBias=_clamp(self.poolBias, -0.12, 0.18),
            veinBoost=_clamp(self.veinBoost, 0.0, 1.80),
            seedX=float(self.seedX) if math.isfinite(self.seedX) else 0.0,
            seedY=float(self.seedY) if math.isfinite(self.seedY) else 0.0,
            hoverSize=_clamp(self.hoverSize, 0.05, 0.70),
            hoverBright=_clamp(self.hoverBright, 0.0, 1.0),
            hoverShift=_clamp(self.hoverShift, 0.0, 1.0),
            lightZ=_clamp(self.lightZ, 0.08, 0.95),
            fireGain=_clamp(self.fireGain, 0.40, 1.80),
            polish=_clamp(self.polish, 0.0, 2.0),
            parallax=_clamp(self.parallax, 0.0, 32.0),
            ambient=_clamp(self.ambient, 0.0, 0.80),
            hueShift=_clamp(self.hueShift, -0.50, 0.50),
            stoneLight=_clamp(self.stoneLight, 0.35, 1.35),
            pinScale=_clamp(self.pinScale, 0.0, 2.0),
            milkyScale=_clamp(self.milkyScale, 0.0, 1.60),
        )

    def export_json(self) -> str:
        """Matches playground/boulder-opal.html 'Copy settings' JSON."""
        def r(x: float) -> float:
            return round(float(x), 3)

        obj = {
            "ambient": r(self.ambient),
            "fireGain": r(self.fireGain),
            "hoverBright": r(self.hoverBright),
            "hoverShift": r(self.hoverShift),
            "hoverSize": r(self.hoverSize),
            "hueShift": r(self.hueShift),
            "lightZ": r(self.lightZ),
            "milkyScale": r(self.milkyScale),
            "parallax": r(self.parallax),
            "pinScale": r(self.pinScale),
            "polish": r(self.polish),
            "poolBias": r(self.poolBias),
            "seed": [int(round(self.seedX)), int(round(self.seedY))],
            "stoneLight": r(self.stoneLight),
            "style": self.params["title"],
            "veinBoost": r(self.veinBoost),
        }
        return json.dumps(obj, indent=2, sort_keys=True)

    @classmethod
    def import_json(cls, text: str, base: "BoulderOpalSettings | None" = None) -> "BoulderOpalSettings | None":
        try:
            obj = json.loads(text)
        except Exception:
            return None
        if not isinstance(obj, dict):
            return None
        cur = cls(**asdict(base)) if base is not None else cls()
        if "style" in obj:
            st = parse_boulder_style(obj["style"])
            if st is not None:
                cur.style = st
        for key in (
            "hoverSize", "hoverBright", "hoverShift", "lightZ",
            "fireGain", "polish", "parallax", "ambient", "hueShift",
            "stoneLight", "poolBias", "veinBoost", "pinScale", "milkyScale",
            "seedX", "seedY",
        ):
            if key in obj and isinstance(obj[key], (int, float)):
                setattr(cur, key, float(obj[key]))
        if isinstance(obj.get("seed"), list) and len(obj["seed"]) >= 2:
            if isinstance(obj["seed"][0], (int, float)) and isinstance(obj["seed"][1], (int, float)):
                cur.seedX = float(obj["seed"][0])
                cur.seedY = float(obj["seed"][1])
        return cur.clamped()


# ---------------------------------------------------------------------------
# Moiré Wallpaper
# ---------------------------------------------------------------------------

@dataclass
class MoireSettings:
    scale: float = 590.0
    bands: float = 164.0
    warp: float = 3.0
    palSmooth: float = 0.88
    palShift: float = 0.0
    palEdge: float = 0.0
    palette: list[int] = field(
        default_factory=lambda: [0xFF0000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x1A00CE, 0xFF3DF8]
    )

    blend: float = 0.0
    gap: float = 0.0
    gamma: float = 0.9
    contrast: float = 3.0
    bright: float = 0.32
    sat: float = 0.84
    textureScale: float | None = 2.0
    edgeAA: float = 0.45

    shape: str = "contours"  # "circle" | "contours"
    radius: float = 217.0
    soft: float = 0.01
    contourWidth: float = 10.0
    reach: float = 170.0
    contourSoft: float = 0.01
    flow: float = 0.36
    settle: float = 8.6
    restFlow: float = 0.0
    follow: float = 0.09

    style: str = "spin"  # "shift" | "opal" | "spin"
    lightSize: float = 40.0
    lightRise: float = 0.19
    play: float = 1.2
    rings: float = 2.14
    relief: float = 0.83
    lightHeight: float = 0.6
    sheen: float = 0.29
    sheenSharpness: float = 6.0
    shimmer: float = 44.0
    lightFollowsBand: float = 0.41

    spin: float = 0.22
    spinBoost: float = 1.35
    spinSize: float = 240.0
    spinRest: float = 0.01

    stopBelow: float = 0.03
    spinFPSMoving: float = 60.0
    spinFPSDesk: float = 30.0
    spinFPSWindows: float = 15.0

    def apply_scheme(self, scheme: str) -> None:
        if scheme == "colour":
            self.palette = [0xFF0000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x1A00CE, 0xFF3DF8]
            self.palSmooth = 0.88
            self.palShift = 0.0
            self.palEdge = 0.0
            self.blend = 0.0
            self.gap = 0.0
            self.gamma = 0.9
            self.contrast = 3.0
            self.bright = 0.32
            self.sat = 0.84
        elif scheme == "blackAndWhite":
            self.palette = [0x000000, 0xFFFFFF]
            self.palSmooth = 0.0
            self.palShift = 0.28
            self.palEdge = 0.0
            self.blend = 0.0
            self.gap = 0.0
            self.gamma = 1.0
            self.contrast = 1.0
            self.bright = 0.0
            self.sat = 0.0

    def pick_custom(self, colours: list[int], edges: float) -> None:
        self.palette = [int(c) & 0xFFFFFF for c in colours[:8]]
        if len(self.palette) < 2:
            self.palette = [0xFF0000, 0x00FFFF]
        self.palShift = 0.0
        self.blend = 0.0
        self.gap = 0.0
        self.gamma = 1.0
        self.contrast = 1.0
        self.bright = 0.0
        self.sat = 1.0
        x = _clamp(edges, 0.0, 1.0)
        if x < 0.005:
            self.palSmooth = 0.0
            self.palEdge = 0.0
        else:
            self.palSmooth = 1.0
            self.palEdge = x

    @property
    def shown_palette(self) -> list[int]:
        out: list[int] = []
        g = max(0.05, self.gamma)
        for c in self.palette[:8]:
            v = [((c >> 16) & 255) / 255.0, ((c >> 8) & 255) / 255.0, (c & 255) / 255.0]
            v = [(pow(ch, 1.0 / g) - 0.5) * self.contrast + 0.5 + self.bright for ch in v]
            grey = 0.299 * v[0] + 0.587 * v[1] + 0.114 * v[2]
            b = [int(round(_clamp(grey + (ch - grey) * self.sat, 0.0, 1.0) * 255.0)) for ch in v]
            out.append((b[0] << 16) | (b[1] << 8) | b[2])
        return out

    @property
    def extent(self) -> float:
        if self.style == "opal":
            return self.lightSize + self.shimmer
        if self.style == "spin":
            return self.spinSize * 2.0
        return self.radius if self.shape == "circle" else self.reach


# ---------------------------------------------------------------------------
# Melt Screensaver
# ---------------------------------------------------------------------------

@dataclass
class MeltSettings:
    referenceHeight: float = 2240.0

    # Timing
    delay: float = 0.0
    buildUp: float = 1.0

    # Waterfalls
    wfSpacing: float = 550.0
    wfCover: float = 0.27
    wfEdge: float = 0.5
    wfStagger: float = 0.0
    brightPow: float = 0.5
    dripVar: float = 0.4

    # Liquid
    gravity: float = 605.0
    maxSpeed: float = 115.0
    drag: float = 8.8
    wobble: float = 0.05
    smooth: float = 1.0

    # Tiny-pixel TV static
    tvStatic: float = 0.24
    tvPixel: float = 3.0
    tvSpeed: float = 22.0

    # Background static & sparkling frost grains
    stTone: float = 1.0
    stContrast: float = 0.0
    stGrain: float = 340.0
    stCrackle: float = 20.0
    stCrackleSharp: float = 1.0
    stSparkle: float = 0.78
    stSparkleSpeed: float = 0.25

    # Sunlit crystal suncatcher reflections
    sunDensity: float = 0.72
    sunStrength: float = 1.1
    sunSize: float = 0.55
    sunSoft: float = 1.75
    sunElong: float = 0.8
    sunStar: float = 0.45
    sunStarSize: float = 0.8
    sunDrift: float = 0.75
    sunWhite: float = 0.3

    # Rainbow colours behind
    bhSpeed: float = 0.245
    bhSpread: float = 1.57
    bhSat: float = 1.0
    bhBright: float = 0.73
    # Optional picked colours: list of [r, g, b] in 0..1 (1..8 entries), or None for rainbow
    behind: list[list[float]] | None = None

    # Colour of the whole melt
    hue: float = 0.0
    hueSpeed: float = 0.49
    hueScale: float = 0.2
    chroma: float = 0.0

    # Performance
    fps: float = 30.0
    restAfter: float = 600.0
    restFPS: float = 20.0

    def rainbow_rgb(self) -> list[list[float]]:
        pure = [
            (1.0, 0.0, 0.0),
            (1.0, 1.0, 0.0),
            (0.0, 1.0, 0.0),
            (0.0, 1.0, 1.0),
            (0.0, 0.0, 1.0),
            (1.0, 0.0, 1.0),
        ]
        out = []
        for r, g, b in pure:
            grey = 0.299 * r + 0.587 * g + 0.114 * b
            out.append([
                (grey + (r - grey) * self.bhSat) * self.bhBright,
                (grey + (g - grey) * self.bhSat) * self.bhBright,
                (grey + (b - grey) * self.bhSat) * self.bhBright,
            ])
        return out


# ---------------------------------------------------------------------------
# App Config Persistence
# ---------------------------------------------------------------------------

@dataclass
class AppConfig:
    # Default wallpaper scheme on Linux install: Boulder Opal!
    scheme: str = "boulderOpal"  # "colour" | "blackAndWhite" | "boulderOpal" | "custom"
    customColours: list[int] = field(default_factory=list)
    customEdges: float = 0.3
    saverColours: list[list[float]] | None = None  # [[r,g,b], ...] or None for rainbow
    hotCorner: str = "bl"  # "bl" | "br" | "tl" | "tr" | "none"
    boulderOpal: BoulderOpalSettings = field(default_factory=BoulderOpalSettings)

    @classmethod
    def load(cls, path: str = CONFIG_PATH) -> "AppConfig":
        cfg = cls()
        if not os.path.exists(path):
            return cfg
        try:
            with open(path, "r", encoding="utf-8") as f:
                data = json.load(f)
        except Exception:
            return cfg
        if not isinstance(data, dict):
            return cfg

        scheme = data.get("scheme")
        if scheme in ("colour", "blackAndWhite", "boulderOpal", "custom"):
            cfg.scheme = scheme

        cc = data.get("customColours")
        if isinstance(cc, list) and len(cc) >= 2:
            cfg.customColours = [int(c) & 0xFFFFFF for c in cc[:8] if isinstance(c, (int, float))]
        if cfg.scheme == "custom" and len(cfg.customColours) < 2:
            cfg.scheme = "boulderOpal"

        if isinstance(data.get("customEdges"), (int, float)):
            cfg.customEdges = _clamp(float(data["customEdges"]), 0.0, 1.0)

        sc = data.get("saverColours")
        if isinstance(sc, list) and len(sc) >= 1:
            parsed: list[list[float]] = []
            for item in sc[:8]:
                if isinstance(item, list) and len(item) >= 3:
                    parsed.append([_clamp(float(item[i]), 0.0, 1.0) for i in range(3)])
            cfg.saverColours = parsed if parsed else None
        else:
            cfg.saverColours = None

        hc = data.get("hotCorner")
        if hc in ("bl", "br", "tl", "tr", "none"):
            cfg.hotCorner = hc

        bo = data.get("boulderOpal")
        if isinstance(bo, dict):
            parsed_bo = BoulderOpalSettings.import_json(json.dumps(bo))
            if parsed_bo is not None:
                cfg.boulderOpal = parsed_bo

        return cfg

    def save(self, path: str = CONFIG_PATH) -> None:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        payload = {
            "scheme": self.scheme,
            "customColours": self.customColours,
            "customEdges": round(self.customEdges, 4),
            "saverColours": self.saverColours,
            "hotCorner": self.hotCorner,
            "boulderOpal": asdict(self.boulderOpal.clamped()),
        }
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2, sort_keys=True)
        os.replace(tmp, path)
