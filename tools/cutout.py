"""Turn the sticker art into a clean, transparent-background character sprite.

Pipeline
--------
1. "paper" mask  = near-white pixels
2. background    = paper connected to the image border (scanline flood fill,
                   written by hand because Pillow 12's floodfill is broken here)
3. character     = the non-background blob that contains the face seed, which
                   drops the manga speed lines and the 难道说 lettering
4. soften + erode the alpha, bleed interior colours outwards (no white halo)
5. crop tight and premultiply-resize to a crisp 2x sprite
"""
import os

import numpy as np
from PIL import Image, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC = os.path.join(ROOT, "assets", "pet_source.png")
OUT = os.path.join(ROOT, "assets", "pet.png")
PREVIEW = os.path.join(ROOT, "assets", "cutout_preview.png")

PAPER_MIN = 244  # every channel at least this bright counts as paper


def scanline_flood(cand: np.ndarray, seeds) -> np.ndarray:
    """4-connected flood fill over a boolean candidate mask."""
    h, w = cand.shape
    filled = np.zeros_like(cand, dtype=bool)
    stack = [s for s in seeds if cand[s]]
    while stack:
        y, x = stack.pop()
        if filled[y, x] or not cand[y, x]:
            continue
        xl = x
        while xl > 0 and cand[y, xl - 1] and not filled[y, xl - 1]:
            xl -= 1
        xr = x
        while xr < w - 1 and cand[y, xr + 1] and not filled[y, xr + 1]:
            xr += 1
        filled[y, xl : xr + 1] = True
        for ny in (y - 1, y + 1):
            if not (0 <= ny < h):
                continue
            lo = max(xl - 1, 0)
            hi = min(xr + 2, w)
            run_start = -1
            for nx in range(lo, hi):
                ok = cand[ny, nx] and not filled[ny, nx]
                if ok and run_start < 0:
                    run_start = nx
                elif not ok and run_start >= 0:
                    stack.append((ny, run_start))
                    run_start = -1
            if run_start >= 0:
                stack.append((ny, run_start))
    return filled


def border_seeds(w: int, h: int, step: int = 2):
    seeds = []
    for x in range(0, w, step):
        seeds.append((0, x))
        seeds.append((h - 1, x))
    for y in range(0, h, step):
        seeds.append((y, 0))
        seeds.append((y, w - 1))
    return seeds


def feather(mask: np.ndarray, erode: int = 1, blur: float = 1.1) -> np.ndarray:
    m = Image.fromarray((mask * 255).astype(np.uint8), "L")
    if erode:
        m = m.filter(ImageFilter.MinFilter(2 * erode + 1))
    if blur:
        m = m.filter(ImageFilter.GaussianBlur(blur))
    return np.asarray(m, dtype=np.float64) / 255.0


def bleed_colors(rgb: np.ndarray, alpha: np.ndarray, rounds: int = 10) -> np.ndarray:
    out = rgb.astype(np.float64).copy()
    known = alpha > 0.6
    for _ in range(rounds):
        blurred = np.asarray(
            Image.fromarray(out.astype(np.uint8)).filter(ImageFilter.GaussianBlur(3)),
            dtype=np.float64,
        )
        out = np.where(known[..., None], out, blurred)
    return out


def build() -> None:
    src = Image.open(SRC).convert("RGB")
    w, h = src.size
    print("source", src.size)

    arr = np.asarray(src, dtype=np.int16)
    paper = np.all(arr >= PAPER_MIN, axis=-1)

    bg = scanline_flood(paper, border_seeds(w, h))
    print("background %.1f%% of frame" % (100 * bg.mean()))

    seed = (int(h * 0.55), int(w * 0.50))  # between the eyes / face
    if bg[seed]:
        seed = (int(h * 0.83), int(w * 0.52))  # fall back to the shirt
    fig = scanline_flood(~bg, [seed])
    print("character %.1f%% of frame" % (100 * fig.mean()))

    alpha = feather(fig, erode=1, blur=1.1)
    rgb = bleed_colors(np.asarray(src, dtype=np.float64), alpha)

    ys, xs = np.nonzero(alpha > 0.02)
    pad = 2
    y0, y1 = max(int(ys.min()) - pad, 0), min(int(ys.max()) + pad + 1, h)
    x0, x1 = max(int(xs.min()) - pad, 0), min(int(xs.max()) + pad + 1, w)
    rgb = rgb[y0:y1, x0:x1]
    alpha = alpha[y0:y1, x0:x1]
    print("crop", x1 - x0, "x", y1 - y0)

    target_h = 760
    scale = target_h / rgb.shape[0]
    new_w = max(int(round(rgb.shape[1] * scale)), 1)

    premul = Image.fromarray((rgb * alpha[..., None]).astype(np.uint8), "RGB").resize(
        (new_w, target_h), Image.LANCZOS
    )
    a_img = Image.fromarray((alpha * 255).astype(np.uint8), "L").resize(
        (new_w, target_h), Image.LANCZOS
    )

    p = np.asarray(premul, dtype=np.float64)
    a = np.asarray(a_img, dtype=np.float64)
    rgb_out = np.clip(p / np.maximum(a / 255.0, 1e-3)[..., None], 0, 255)
    sprite = Image.fromarray(
        np.dstack([rgb_out, a]).astype(np.uint8), "RGBA"
    )
    sprite.save(OUT)
    print("sprite", sprite.size, "->", OUT)

    write_preview(sprite)


def write_preview(sprite: Image.Image) -> None:
    sw, sh = sprite.size
    gap = 16
    tile = 24
    checker = Image.new("RGB", (sw, sh), (255, 255, 255))
    for yy in range(0, sh, tile):
        for xx in range(0, sw, tile):
            if ((xx // tile) + (yy // tile)) % 2:
                checker.paste((206, 206, 206), (xx, yy, min(xx + tile, sw), min(yy + tile, sh)))

    bases = [Image.new("RGB", (sw, sh), c) for c in ((26, 30, 44), (236, 239, 246))]
    bases.append(checker)

    board = Image.new("RGB", (sw * 3 + gap * 4, sh + gap * 2), (128, 128, 128))
    for i, base in enumerate(bases):
        base.paste(sprite, (0, 0), sprite)
        board.paste(base, (gap + i * (sw + gap), gap))
    board.thumbnail((1800, 1800), Image.LANCZOS)
    board.save(PREVIEW)
    print("preview", board.size, "->", PREVIEW)


if __name__ == "__main__":
    build()
