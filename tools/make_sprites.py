#!/usr/bin/env python3
"""Author the Hornero sprite sheet.

The hornero (Furnarius rufus) is drawn from simple shapes on a 24x22 grid,
frame by frame, then frozen as text grids into Sources/Hornero/SpriteData.swift.
Swap that file to swap the character. Run:

    python3 -I tools/make_sprites.py            # writes SpriteData.swift
    python3 -I tools/make_sprites.py --preview out.png   # also a preview sheet

Pure standard library, plus Pillow only for --preview.
"""
import math
import os
import sys

W, H = 30, 22

PALETTE = {
    "o": "#3a2416",  # outline, dark earth brown
    "c": "#7e4a26",  # crown and wing, deep brown
    "r": "#b4622b",  # rufous back
    "R": "#d27f3f",  # rufous highlight
    "t": "#9c4f20",  # tail, darker rufous
    "b": "#ecd3a4",  # buff belly
    "B": "#d6b27c",  # belly shade
    "w": "#fbf5e8",  # white throat
    "s": "#f1dcb2",  # pale eyebrow
    "e": "#1d1b17",  # eye
    "h": "#ffffff",  # eye glint
    "y": "#5d4a3c",  # bill
    "l": "#8c7262",  # legs
    "f": "#6e5546",  # feet
    "p": "#e79a86",  # happy blush
    "m": "#8a6340",  # mud
    "M": "#b48a5e",  # mud light
    "d": "#5b3d26",  # oven door shadow
}


def blank():
    return [["." for _ in range(W)] for _ in range(H)]


def put(g, x, y, ch):
    if 0 <= x < W and 0 <= y < H:
        g[y][x] = ch


def ellipse(g, cx, cy, rx, ry, ch, cond=None):
    for y in range(H):
        for x in range(W):
            dx = (x + 0.5 - cx) / rx
            dy = (y + 0.5 - cy) / ry
            if dx * dx + dy * dy <= 1.0 and (cond is None or cond(x, y)):
                g[y][x] = ch


def outline(g):
    out = [row[:] for row in g]
    for y in range(H):
        for x in range(W):
            if g[y][x] != ".":
                continue
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                nx, ny = x + dx, y + dy
                if 0 <= nx < W and 0 <= ny < H and g[ny][nx] not in ".olf":
                    out[y][x] = "o"
                    break
    return out


def bird(dy=0, blink=False, beak_open=False, happy=False, wings="down",
         pellet=False, fluff=0, tilt=0, legs=True, oven=False, look_up=False):
    """Return a frame grid. dy shifts the whole bird down (bob/squash)."""
    g = blank()
    base = 0
    if oven:
        # the hornero's mud oven: a dome with a dark arched door, on a ground line
        ellipse(g, 6.5, 15.2, 6.0, 5.6, "m", cond=lambda x, y: y <= 19)
        ellipse(g, 5.6, 14.4, 4.4, 4.2, "M", cond=lambda x, y: y <= 19)
        for y in range(15, 20):
            for x in range(4, 10):
                if (x + 0.5 - 6.8) ** 2 / 3.2 + (y + 0.5 - 18.6) ** 2 / 9.0 <= 1.0:
                    g[y][x] = "d"
        for x, y in ((3, 13), (8, 11), (5, 10), (10, 15), (2, 16)):
            if g[y][x] in "mM":
                g[y][x] = "m" if g[y][x] == "M" else "M"
        for x in range(0, 14):
            put(g, x, 20, "m")
    ox = 10 if oven else 4  # bird sits right of the oven when it is in frame
    by = base + dy
    # tail: cocked up and back to the left
    for i in range(6):
        for w_ in range(2):
            put(g, ox + 4 - i // 2 + w_, by + 12 - i, "t")
    put(g, ox + 2, by + 6, "t")
    put(g, ox + 3, by + 6, "t")
    # body
    ellipse(g, ox + 10.5, by + 13.5 - fluff * 0.3, 6.2 + fluff * 0.6, 4.9 + fluff * 0.4, "r")
    # belly (lower right of body)
    ellipse(g, ox + 12.0, by + 14.5, 4.6 + fluff * 0.5, 3.6 + fluff * 0.3, "b",
            cond=lambda x, y: x >= ox + 9)
    for x in range(ox + 9, ox + 17):
        if g[min(H - 1, by + 17)][x] == "b":
            g[by + 17][x] = "B"
    # highlight on back
    for x, y in ((ox + 8, by + 10), (ox + 9, by + 10), (ox + 7, by + 11)):
        if g[y][x] == "r":
            g[y][x] = "R"
    # wing
    if wings == "down":
        ellipse(g, ox + 8.2, by + 13.2, 3.4, 2.0, "c")
        for x in range(ox + 6, ox + 11):
            if g[by + 12][x] == "c":
                g[by + 12][x] = "R"
    elif wings == "mid":
        for i in range(5):
            put(g, ox + 7 - i, by + 11 - (i // 2), "c")
            put(g, ox + 8 - i, by + 12 - (i // 2), "c")
    elif wings == "up":
        for i in range(6):
            put(g, ox + 8 - i // 2, by + 11 - i, "c")
            put(g, ox + 9 - i // 2, by + 11 - i, "c")
            put(g, ox + 7 - i // 2, by + 11 - i, "R" if i < 4 else "c")
    # head
    hx, hy = ox + 15.0 + tilt * 0.4, by + 7.0 - (1 if look_up else 0)
    ellipse(g, hx, hy, 4.2, 4.0, "c")
    # throat and cheek white, lower right of the head
    ellipse(g, hx + 1.2, hy + 1.6, 2.6, 2.0, "w", cond=lambda x, y: y >= int(hy) + 1)
    # eyebrow
    ex, ey = int(hx + 0.5), int(hy - 0.5)
    for x in range(ex - 2, ex + 3):
        if g[ey - 1][x] in "c":
            g[ey - 1][x] = "s"
    # eye
    if happy:
        put(g, ex, ey, "e")
        put(g, ex - 1, ey + 1, "e")
        put(g, ex + 1, ey + 1, "e")
        put(g, ex + 1, ey + 2, "p")
        put(g, ex + 2, ey + 2, "p")
    elif blink:
        put(g, ex, ey + 1, "e")
        put(g, ex + 1, ey + 1, "e")
    else:
        put(g, ex, ey, "e")
        put(g, ex + 1, ey, "e")
        put(g, ex, ey + 1, "e")
        put(g, ex + 1, ey + 1, "e")
        put(g, ex + 1, ey, "h")
    # bill: slender, slightly down-curved
    bx, byy = int(hx + 3.6), int(hy + 0.4) + (-1 if look_up else 0)
    if beak_open:
        put(g, bx, byy - 1, "y"); put(g, bx + 1, byy - 1, "y"); put(g, bx + 2, byy - 1, "y")
        put(g, bx, byy + 1, "y"); put(g, bx + 1, byy + 1, "y")
    else:
        put(g, bx, byy, "y"); put(g, bx + 1, byy, "y"); put(g, bx + 2, byy, "y")
        put(g, bx + 3, byy + 1, "y")
    if pellet:
        put(g, bx + 2, byy + 1, "m"); put(g, bx + 3, byy + 1, "M")
        put(g, bx + 2, byy + 2, "m"); put(g, bx + 3, byy + 2, "m")
    # legs: thin, two pixels apart, with toes (not outlined)
    if legs:
        ly = by + 18
        for lx in (ox + 9, ox + 12):
            for y in range(ly, min(H - 1, ly + 3)):
                if g[y][lx] == ".":
                    g[y][lx] = "l"
            put(g, lx + 1, min(H - 1, ly + 2), "f")
            put(g, lx, min(H - 1, ly + 2), "f")
    g = outline(g)
    return g
    return outline(g)


FRAMES = {
    # appear: drops in with wings up, wings mid, lands
    "appear": [bird(dy=-3, wings="up", legs=False), bird(dy=-1, wings="mid"), bird(dy=0)],
    # listening: neutral, blink, bob down, beak open (loud). The app picks frames by mic level.
    "listening": [bird(), bird(blink=True), bird(dy=1), bird(beak_open=True)],
    # thinking: carries a mud pellet and looks up, then dips (building)
    "thinking": [bird(pellet=True, look_up=True), bird(pellet=True, look_up=True, blink=True),
                 bird(pellet=True, dy=1)],
    # done: beside its finished mud oven, hop with wings up, happy
    "done": [bird(oven=True, happy=True), bird(oven=True, happy=True, dy=-2, wings="up", legs=False),
             bird(oven=True, happy=True, dy=-1, wings="mid"), bird(oven=True, happy=True)],
    # error: fluffed up, eyes closed, calm breathing
    "error": [bird(fluff=1, blink=True), bird(fluff=2, blink=True, dy=0)],
}


def swift_source():
    lines = [
        "// SpriteData.swift: the Hornero character, authored as text grids.",
        "// Generated by tools/make_sprites.py, then frozen here. Swap this file to swap the character.",
        "// Each frame is WxH characters (see width/height); '.' is transparent.",
        "",
        "enum SpriteSheet {",
        f"    static let width = {W}",
        f"    static let height = {H}",
        "    /// Palette: character -> sRGB hex.",
        "    static let palette: [Character: UInt32] = [",
    ]
    for k, v in PALETTE.items():
        lines.append(f'        "{k}": 0x{v[1:]},')
    lines.append("    ]")
    lines.append("    /// Frames per state, in play order.")
    lines.append("    static let frames: [String: [[String]]] = [")
    for state, frames in FRAMES.items():
        lines.append(f'        "{state}": [')
        for f in frames:
            lines.append("            [")
            for row in f:
                lines.append(f'                "{"".join(row)}",')
            lines.append("            ],")
        lines.append("        ],")
    lines.append("    ]")
    lines.append("}")
    return "\n".join(lines) + "\n"


def preview(path, scale=8):
    from PIL import Image
    states = list(FRAMES)
    cols = max(len(v) for v in FRAMES.values())
    img = Image.new("RGB", (cols * (W + 2) * scale, len(states) * (H + 2) * scale), "#f3efe6")
    for si, s in enumerate(states):
        for fi, f in enumerate(FRAMES[s]):
            for y in range(H):
                for x in range(W):
                    ch = f[y][x]
                    if ch == ".":
                        continue
                    hexv = PALETTE[ch]
                    col = tuple(int(hexv[i:i + 2], 16) for i in (1, 3, 5))
                    x0 = (fi * (W + 2) + 1 + x) * scale
                    y0 = (si * (H + 2) + 1 + y) * scale
                    for yy in range(y0, y0 + scale):
                        for xx in range(x0, x0 + scale):
                            img.putpixel((xx, yy), col)
    img.save(path)


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, "..", "Sources", "Hornero", "SpriteData.swift")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as fh:
        fh.write(swift_source())
    print("wrote", os.path.normpath(out))
    if "--preview" in sys.argv:
        p = sys.argv[sys.argv.index("--preview") + 1]
        preview(p)
        print("preview", p)
