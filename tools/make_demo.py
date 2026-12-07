#!/usr/bin/env python3
"""Makes the README animation, docs/demo.gif, from the frames of `./build.sh demo`.

Draws the pointer on each frame (at the positions in build/demo-frames/pointer.csv), then has
ffmpeg shrink the frames to half size and write a GIF with one 32-colour palette, without
dithering. A moiré is nearly all fine detail and barely compresses, so the GIF is half size: a
full-size one is about 60 MB. Needs Pillow (pip3 install pillow) and ffmpeg.

    python3 tools/make_demo.py [--fps 20] [--colours 32] [--width 480]
"""
import argparse
import csv
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
FRAMES = ROOT / 'build' / 'demo-frames'
DOCS = ROOT / 'docs'
FPS = 20             # the frame rate of build/demo-frames

# A plain arrow pointer, tip at (0, 0), drawn 4x larger and shrunk for smooth edges
ARROW = [(0, 0), (0, 17), (4.2, 13.2), (7.2, 20), (9.8, 18.9), (6.9, 12.3), (12.4, 12.3)]


def pointer(size=1.4):
    """A black arrow with a white border and a soft shadow; returns the sprite and its tip offset."""
    k, pad, border = 4, 4, 1.3
    pts = [((x + pad) * size * k, (y + pad) * size * k) for x, y in ARROW]
    w, h = int((13 + 2 * pad) * size * k), int((21 + 2 * pad) * size * k)
    closed = pts + [pts[0]]
    edge = round(2 * border * size * k)

    shadow = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(shadow)
    off = [(x + 0.8 * size * k, y + 1.4 * size * k) for x, y in closed]
    d.polygon(off, fill=(0, 0, 0, 90))
    d.line(off, fill=(0, 0, 0, 90), width=edge, joint='curve')
    shadow = shadow.filter(ImageFilter.GaussianBlur(1.2 * size * k))

    arrow = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(arrow)
    d.polygon(pts, fill=(255, 255, 255, 255))
    d.line(closed, fill=(255, 255, 255, 255), width=edge, joint='curve')     # the white border
    d.polygon(pts, fill=(0, 0, 0, 255))
    big = Image.alpha_composite(shadow, arrow)
    return big.resize((w // k, h // k), Image.LANCZOS), pad * size


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fps', type=int, default=20)
    ap.add_argument('--colours', type=int, default=32)
    ap.add_argument('--width', type=int, default=480)
    ap.add_argument('--frames', type=Path, default=FRAMES)
    ap.add_argument('--out', type=Path, default=DOCS / 'demo.gif')
    a = ap.parse_args()

    rows = list(csv.DictReader(open(a.frames / 'pointer.csv')))
    sprite, tip = pointer()
    with tempfile.TemporaryDirectory() as tmp:
        for r in rows:
            n = int(r['frame'])
            im = Image.open(a.frames / f'frame-{n:03d}.png').convert('RGBA')
            im.alpha_composite(sprite, (round(float(r['x']) - tip), round(float(r['y']) - tip)))
            im.convert('RGB').save(Path(tmp) / f'f{n:03d}.png')
        a.out.parent.mkdir(exist_ok=True)
        rate = f'fps={a.fps},' if a.fps != FPS else ''
        subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-framerate', str(FPS),
                        '-i', str(Path(tmp) / 'f%03d.png'), '-lavfi',
                        f'{rate}scale={a.width}:-1:flags=lanczos,split[a][b];'
                        f'[a]palettegen=max_colors={a.colours}:stats_mode=full[p];'
                        f'[b][p]paletteuse=dither=none:diff_mode=rectangle',
                        str(a.out)], check=True)
    print(f'{a.out}: {len(rows)} frames in, {a.fps} fps out, {a.out.stat().st_size / 1e6:.1f} MB')


if __name__ == '__main__':
    main()
