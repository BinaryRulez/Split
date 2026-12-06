"""
Draws the Split icon and writes:
  windows/src/Split/Resources/Split.ico   (16 to 256 px)
  mac/assets/AppIcon.png            (1024 px, turned into AppIcon.icns by mac/scripts/build-app.sh)
  docs/icon.png                       (256 px, for the README)

    python tools/make-icon.py

Needs Pillow (pip install pillow). The outputs are committed, so this only has to run
again when the drawing changes. Two window panes side by side on a blue tile, like the
tray / menu bar glyph.
"""
import os

from PIL import Image, ImageDraw

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
TOP = (64, 140, 255)
BOTTOM = (28, 92, 214)
PANE = (255, 255, 255, 255)
BAR = (210, 226, 255, 255)


def draw(size, margin_ratio=0.0):
    s = size * 4  # supersampled
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    m = int(s * margin_ratio)
    tile = Image.new("RGBA", (s - 2 * m, s - 2 * m))
    grad = ImageDraw.Draw(tile)
    h = tile.size[1]
    for y in range(h):
        t = y / max(1, h - 1)
        c = tuple(int(TOP[i] * (1 - t) + BOTTOM[i] * t) for i in range(3)) + (255,)
        grad.line([(0, y), (tile.size[0], y)], fill=c)
    mask = Image.new("L", tile.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, tile.size[0] - 1, tile.size[1] - 1], radius=int(tile.size[0] * 0.22), fill=255)
    img.paste(tile, (m, m), mask)

    d = ImageDraw.Draw(img)
    w = s - 2 * m
    pad = w * 0.17
    gap = w * 0.07
    top, bottom = m + pad, m + w - pad
    pane_w = (w - 2 * pad - gap) / 2
    r = w * 0.06
    for i in range(2):
        x0 = m + pad + i * (pane_w + gap)
        d.rounded_rectangle([x0, top, x0 + pane_w, bottom], radius=r, fill=PANE)
        d.rounded_rectangle([x0, top, x0 + pane_w, top + w * 0.11], radius=r, fill=BAR)
        d.rectangle([x0, top + w * 0.06, x0 + pane_w, top + w * 0.11], fill=BAR)
    return img.resize((size, size), Image.LANCZOS)


def main():
    ico = os.path.join(ROOT, "windows", "src", "Split", "Resources", "Split.ico")
    os.makedirs(os.path.dirname(ico), exist_ok=True)
    sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
    draw(256).save(ico, sizes=[(n, n) for n in sizes], append_images=[draw(n) for n in sizes])
    # macOS icons have a transparent margin around the tile (Big Sur grid: 824 of 1024).
    draw(1024, margin_ratio=100 / 1024).save(os.path.join(ROOT, "mac", "assets", "AppIcon.png"))
    draw(256).save(os.path.join(ROOT, "docs", "icon.png"))
    print("icons written")


if __name__ == "__main__":
    main()
