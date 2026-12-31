# /// script
# requires-python = ">=3.11"
# dependencies = ["moderngl", "numpy", "pillow", "scipy"]
# ///
"""Draws the octopus: the icon, its acts in the orb (`Resources/Acts`) and the welcome page.

    uv run scripts/octopus.py icon          Resources/HoverIcon.png and mintlify/favicon.png
    uv run scripts/octopus.py acts [ACT..]  the sheets of the orb, and heads.json
    uv run scripts/octopus.py welcome       the one of setup
    uv run scripts/octopus.py pointer       the arrow, cut in the same gel
    uv run scripts/octopus.py look FILE     a few images of each act in their circle, to judge

The orb is round, and so is everything here: `MIDDLE` is the middle of the orb, the arms, the keys and the headphones follow its
circle, and nothing goes past `EDGE`. Lengths count the head as a ball of radius 1; most are 2 over a power of the golden ratio.
The light is in `octopus.glsl`. While it types, its arms and its head move as `octopus-typing.py` says. The eyes of the orb are not in the images: the app draws them (`Octopus.swift`).
"""

import json
import sys
import time
from pathlib import Path

import moderngl
import numpy as np
from PIL import Image, ImageDraw
from scipy.cluster.vq import kmeans2
from scipy.ndimage import distance_transform_edt, gaussian_filter
from scipy.spatial import cKDTree

ROOT = Path(__file__).resolve().parent.parent
ACTS = ROOT / "Resources/Acts"
SQUASH, FAR, PITCH = 0.555, 9.0, np.radians(14)
# Of the orb, as in `Octopus.swift`: how many units its side is, and how far the head is above its middle.
ACROSS, ABOVE = 3.729, 0.45
EDGE = 40 / 88 * ACROSS
ENTERS, LOOP, LEAVES = 30, 144, 24
TYPING = json.loads((Path(__file__).parent / "octopus-typing.json").read_text())
NAMES = ["rest", "listen", "type", "ask", "cheer", "slump", "sleep"]


# MARK: the arms


def grow(start, turn, long, power, rise=0.0):
    """An arm leaves at `start` degrees from straight down, outwards, and bends by `turn` more and more up to its tip."""
    q = [np.array([0.34, -0.635 + rise])]
    for at, step in ((0.08, 1), (0.33, 2), (0.67, 2), (0.92, 1)):
        h = np.radians(start + turn * at**power)
        q.append(q[-1] + long * step / 6 * np.array([np.sin(h), -np.cos(h)]))
    return q


def bend(pose, rise):
    around, start, turn, long, twist, power = pose
    turns = np.radians(around + twist * np.array([0, 0.16, 0.5, 0.83, 1.0]) ** 1.5)
    return [
        np.array([v[0] * np.sin(h), v[1], v[0] * np.cos(h)])
        for v, h in zip(grow(start, turn, long, power, rise), turns, strict=True)
    ]


def curves(q):
    """Three curves that follow on, from the five points of an arm."""
    return np.array([q[0], q[1], (q[1] + q[2]) / 2, q[2], (q[2] + q[3]) / 2, q[3], q[4]])


def arm(pose, rise=0.0, edge=None):
    """`pose`: around the head from the front, start, turn, length, twist on its way, power. `edge`: how far from the middle of the
    orb it may be seen; it gets shorter rather than go past."""

    def points(long):
        return curves(bend([*pose[:3], long, *pose[4:]], rise))

    def far(p):
        # Along the three curves, with the radius the arm has there.
        t = np.linspace(0, 1, 7)[:, None]
        c = np.vstack([(1 - t) ** 2 * p[j] + 2 * t * (1 - t) * p[j + 1] + t * t * p[j + 2] for j in (0, 2, 4)])
        x = np.clip((np.linspace(0, 1, 21) + 0.1) / 1.1, 0, 1)
        return max(
            np.hypot(*(seen(v) + (0, ABOVE))) + r
            for v, r in zip(c[7:], (0.2927 + (0.1751 - 0.2927) * x * x * (3 - 2 * x))[7:], strict=True)
        )

    if edge is None or far(points(pose[3])) <= edge:
        return points(pose[3])
    low, high = 0.3, pose[3]
    for _ in range(14):
        low, high = (low, (low + high) / 2) if far(points((low + high) / 2)) > edge else ((low + high) / 2, high)
    return points(low)


def seen(p):
    """Where the camera sees a point."""
    y, z = p[1], p[2] * SQUASH
    far = FAR / (FAR - np.sin(PITCH) * y - np.cos(PITCH) * z)
    return np.array([p[0], np.cos(PITCH) * y - np.sin(PITCH) * z]) * far


# Right side, front to back. Each act says what it changes.
REST = np.array([[25, -6, 175, 1.696, 20, 1.52], [80, 20, 157, 1.573, 4, 1.52], [136, 20, 154, 1.375, -6, 1.52]], float)


def wave(k, times=1, late=0.0):
    return np.sin(2 * np.pi * (times * k / LOOP - late))


def ease(x):
    x = np.clip(x, 0, 1)
    return x * x * x * (x * (6 * x - 15) + 10)


def pressed(which, k):
    """How far a key is down."""
    away = [(k - at) % LOOP for at, key in TYPING["hits"] if key == which]
    return max(ease((d + 1) / 3) * (1 - ease((d - TYPING["holds"]) / 7)) if d < 40 else 0.0 for d in away)


def watch(k):
    """Where it looks while it types: at the key it is about to hit."""
    key = min(TYPING["hits"], key=lambda h: (h[0] + 6 - k) % LOOP)[1]
    a = np.radians(34 * key - 51)
    return 1.25 * np.sin(a), -0.75 - 0.95 * np.cos(a)


def pose(act, k):
    """Six arms (right ones, then left ones), how far each may go, where the head is, and how it leans; `k`: the image of the loop."""
    arms, edges = np.array([REST, REST]), np.full((2, 3), EDGE - 0.03)
    up, lean = 0.018 * wave(k), 0.015 * wave(k, 1, 0.3)
    for side in range(2):
        for i in range(3):
            late = 0.13 * i + 0.07 * side
            arms[side, i, 1] += 2.5 * wave(k, 1, late)
            arms[side, i, 2] += 7 * wave(k, 1, late + 0.12)
    raised = np.array([84, 72, 126, 1.90, 0, 0.85])
    if act == "cheer":
        for side in range(2):
            arms[side, 1] = raised + [0, 5 * wave(k, 3, 0.5 * side), 13 * wave(k, 3, 0.5 * side + 0.1), 0, 0, 0]
        up, lean = 0.05 * (1 - np.cos(12 * np.pi * k / LOOP)) / 2, 0.05 * wave(k, 3)
    if act == "ask":
        arms[0, 1] = raised + [0, 4 * wave(k, 2), 15 * wave(k, 2, 0.12), 0, 0, 0]
        up, lean = 0.02 + 0.015 * wave(k, 2), -0.09 + 0.02 * wave(k)
    if act == "listen":
        for side in range(2):
            arms[side, 1] = np.array([84, 58, 128, 1.36, 0, 1.0]) + [0, 2 * wave(k, 2), 3 * wave(k, 2), 0, 0, 0]
        up, lean = -0.06 + 0.02 * wave(k, 2), 0.06 * wave(k)
    if act == "type":
        # The two arms behind; the four others are in `typing`.
        up, lean = TYPING["head"][k][:2]
        arms[:, 2, 1] += 16
        edges[:] = 1.33
    if act == "slump":
        for side in range(2):
            arms[side, 0] = [34, 14 + 1.5 * wave(k), 62, 1.42, 18, 1.6]
            arms[side, 1] = [80, 44 + 1.5 * wave(k, 1, 0.1), 42, 1.22, 4, 1.4]
            arms[side, 2] = [128, 48, 40, 1.10, -4, 1.4]
        up, lean = -0.10 + 0.012 * wave(k), 0.09
    if act == "sleep":
        for side in range(2):
            arms[side, :, 2] = [205, 200, 190] + 3 * wave(k, 1, 0.1)
            arms[side, :, 3] = [1.72, 1.42, 1.22]
        up, lean = -0.10 + 0.03 * wave(k), -0.12
    return arms, edges, up, lean


def typing(k, up):
    """The four arms that type, as curves: right ones, then left ones, inner and outer. They hold on to the head."""
    q = np.array(TYPING["arms"][k])
    q[..., 1] += (up - 0.065) * np.linspace(1, 0, 5) ** 1.5
    return np.array([[curves(q[side, i]) for i in range(2)] for side in range(2)])


PARTS = "arms", "edges", "up", "lean"


def moment(act, i):
    """Image `i` of a sheet: what `frame` needs."""
    if act == "rest":
        return dict(zip(PARTS, pose("rest", i), strict=True))
    k = (i - ENTERS) % LOOP
    leaves = i >= ENTERS + LOOP
    # `rest` goes on from the image where the others end.
    x = i / 27 if i < ENTERS else 1 - (i - ENTERS - LOOP) / (LEAVES - 1) if leaves else 1.0
    w = ease(x)
    if i < ENTERS:
        w += 0.09 * np.sin(np.pi * np.clip(x, 0, 1)) * w  # it goes a little past, and settles
    a, b = pose("rest", i if i < ENTERS else (i - ENTERS - LOOP) % LOOP if leaves else k), pose(act, k)
    out = {n: u * (1 - w) + v * w for n, u, v in zip(PARTS, a, b, strict=True)}
    if act == "type":
        out["keys"] = float(ease((i - 10) / 14) * (1 - ease((i - ENTERS - LOOP) / 11)))
        out["key"] = [pressed(n, k) if ENTERS <= i and not leaves else 0.0 for n in range(4)]
        out["flat"] = TYPING["head"][k][2] * min(w, 1)
        out["typing"] = typing(k, out["up"]), w
    if act == "listen":
        out["phones"] = float(ease((i - 6) / 16) * (1 - ease((i - ENTERS - LOOP) / 12)))
    if act == "sleep" and ENTERS <= i and not leaves:
        out["zed"] = k / LOOP
    return out


# MARK: the light

_gl = None


def program():
    global _gl
    if _gl is None:
        ctx = moderngl.create_standalone_context(require=330)
        prog = ctx.program(
            vertex_shader="#version 330\nin vec2 p; void main() { gl_Position = vec4(p, 0, 1); }",
            fragment_shader=(Path(__file__).parent / "octopus.glsl").read_text(),
        )
        corners = ctx.buffer(np.array([-1, -1, 3, -1, -1, 3], "f4").tobytes())
        _gl = ctx, prog, ctx.simple_vertex_array(prog, corners, "p"), {}
    return _gl


def linear(code):
    c = np.array([int(code[i : i + 2], 16) for i in (0, 2, 4)]) / 255
    return tuple(np.where(c > 0.04045, ((c + 0.055) / 1.055) ** 2.4, c / 12.92))


def frame(
    side,
    passes,
    arms,
    edges=None,
    up=0.0,
    lean=0.0,
    flat=0.0,
    typing=None,
    keys=0.0,
    key=(0, 0, 0, 0),
    phones=0.0,
    zed=None,
    eyes=False,
    cut=True,
    across=ACROSS,
    above=ABOVE,
):
    """Red, green, blue, already multiplied, and opacity, from 0 to 1."""
    ctx, prog, square, targets = program()
    fine = 4 if side < 300 else 1  # the card is slow with small pictures
    side *= fine
    if side not in targets:
        targets[side] = ctx.framebuffer([ctx.texture((side, side), 4, dtype="f4")])
    f = targets[side]
    f.use(), f.clear()
    ctx.enable(moderngl.BLEND)
    ctx.blend_func = moderngl.ONE, moderngl.ONE
    points = np.array(
        [[arm(arms[s][i], max(up, 0), None if edges is None else edges[s][i]) for i in range(3)] for s in range(2)]
    )
    if typing:
        points[:, :2] += (typing[0] - points[:, :2]) * typing[1]
    points[1] *= [-1, 1, 1]
    values = dict(
        res=side, zoom=across / 2 / 2.3704, pitchC=np.cos(PITCH), pitchS=np.sin(PITCH), eyesOn=eyes, keysOn=keys, phonesOn=phones, cut=cut,
        middle=(0, -above), headAt=(0, up / np.cos(PITCH), 0), flat_=(1 + 0.5 * flat, 1 - flat, 1 + 0.5 * flat), skyA=linear("FBF9FF"), skyB=linear("D9CFFB"), key=tuple(key),
    )  # fmt: skip
    for name, v in values.items():
        prog[name] = v if isinstance(v, tuple) else float(v)
    prog["arm"].write(points.reshape(-1, 3).astype("f4").tobytes())
    for i in range(passes):
        prog["pass_"] = i + 1
        square.render()
        if i % 16 == 15:
            ctx.finish()
    a = np.frombuffer(f.read(components=4, dtype="f4"), "f4").reshape(side, side, 4)[::-1] / passes
    side //= fine
    a = a.reshape(side, fine, side, fine, 4).mean((1, 3))
    alpha = a[..., 3:].copy()
    c = np.maximum(a[..., :3] / np.maximum(alpha, 1e-4), 0) if cut else np.maximum(a[..., :3], 0)
    c = np.where(c > 0.8, 0.8 + 0.2 * (1 - np.exp(-(c - 0.8) / 0.2)), c)
    c = np.clip(np.where(c > 0.0031308, 1.055 * c ** (1 / 2.4) - 0.055, 12.92 * c), 0, 1)
    out = np.dstack([c * alpha if cut else c, alpha if cut else np.ones_like(alpha)])
    return out if zed is None else sleeping(out, zed)


def sleeping(image, t):
    """A z that rises along the edge of the orb."""
    side, n = len(image), 8
    big = Image.new("L", (side * n, side * n))
    angle, r = np.radians(52 - 18 * t), EDGE - 0.24
    x, y, size, tilt = r * np.sin(angle), -r * np.cos(angle), 0.085 + 0.05 * t, 0.25 * np.sin(2 * np.pi * t)
    turn = np.array([[np.cos(tilt), -np.sin(tilt)], [np.sin(tilt), np.cos(tilt)]])
    line = [
        tuple((turn @ p * size + (x, y)) / ACROSS * side * n + side * n / 2)
        for p in np.array([[-1, -1], [1, -1], [-1, 1], [1, 1.0]])
    ]
    draw, wide = ImageDraw.Draw(big), 0.052 / ACROSS * side * n
    draw.line(line, 255, round(wide), "curve")
    for a, b in line:
        draw.ellipse((a - wide / 2, b - wide / 2, a + wide / 2, b + wide / 2), 255)
    m = (
        np.asarray(big, "f4").reshape(side, n, side, n).mean((1, 3))[..., None]
        / 255
        * ease(t * 6)
        * (1 - ease((t - 0.75) / 0.25))
    )
    return image * (1 - m) + m


# MARK: the files


def picture(a):
    alpha = a[..., 3:]
    rgb = np.where(alpha > 0, a[..., :3] / np.maximum(alpha, 1e-5), 0)
    return (np.clip(np.dstack([rgb, alpha]), 0, 1) * 255 + 0.5).astype("u1")


def save(a, path):
    """With 256 colours, the first one clear: a quarter of the size."""
    flat = picture(a).reshape(-1, 4)
    flat[flat[:, 3] < 3] = 0
    there, weight = flat[:, 3] > 0, np.array([1, 1, 1, 1.5])
    c, random = flat[there] * weight, np.random.default_rng(1)
    some = c[random.choice(len(c), min(len(c), 30000), replace=False)]
    table, _ = kmeans2(some, some[random.choice(len(some), 255, replace=False)], 14, minit="matrix", seed=1)
    index = np.zeros(len(flat), "u1")
    index[there] = cKDTree(table).query(c)[1] + 1
    table = np.vstack([np.zeros(4), np.clip(table / weight + 0.5, 0, 255)]).astype("u1")
    out = Image.fromarray(index.reshape(a.shape[:2]), "P")
    out.putpalette(table[:, :3].tobytes())
    out.save(path, optimize=True, transparency=table[:, 3].tobytes())


def count(act):
    return LOOP if act == "rest" else ENTERS + LOOP + LEAVES


def head(act, i):
    """Where the head is and how it leans; for `type`, also where it looks, and how much it looks there."""
    m = moment(act, i)
    look = [*watch((i - ENTERS) % LOOP), m["keys"]] if act == "type" else []
    return [round(float(v), 4) for v in (m["up"], m["lean"], *look)]


def acts(names):
    side, columns = 88, 18
    y, x = (np.mgrid[:side, :side] + 0.5) / side * 2 - 1
    for act in names or NAMES:
        start, n = time.time(), count(act)
        sheet, far = np.zeros(((n + columns - 1) // columns * side, columns * side, 4)), 0.0
        for i in range(n):
            a = frame(side, 40, **moment(act, i))
            far = max(far, (np.hypot(x, y) * (a[..., 3] > 0.35)).max() * 44)
            r, c = i // columns * side, i % columns * side
            sheet[r : r + side, c : c + side] = a
        save(sheet, ACTS / f"{act}.png")
        print(f"{act}: {n} images, {far:.1f} of 44 from the middle, {time.time() - start:.0f} s", flush=True)
    heads = {act: [head(act, i) for i in range(count(act))] for act in NAMES}
    (ACTS / "heads.json").write_text(json.dumps(heads, separators=(",", ":")))


def welcome():
    side, columns, n = 264, 9, 72
    sheet = np.zeros((n // columns * side, columns * side, 4))
    for i in range(n):
        r, c = i // columns * side, i % columns * side
        sheet[r : r + side, c : c + side] = frame(side, 24, **moment("rest", 2 * i), across=3.42, above=0.36)
    save(sheet, ACTS / "welcome.png")


def pointer():
    """36 images of the arrow, its light on a slow round. Its tip is where `Companion.swift` expects it."""
    side, fine, columns, n, passes = 120, 4, 9, 36, 48
    span, tip, seen = 2.433, np.array([-0.771, 0.854]), np.array([0.18, 0.84])
    ctx = moderngl.create_standalone_context(require=330)
    source = (
        (Path(__file__).parent / "octopus.glsl").read_text().replace("#version 330", "#version 330\n#define ARROW", 1)
    )
    prog = ctx.program(
        vertex_shader="#version 330\nin vec2 p; void main() { gl_Position = vec4(p, 0, 1); }", fragment_shader=source
    )
    square = ctx.simple_vertex_array(prog, ctx.buffer(np.array([-1, -1, 3, -1, -1, 3], "f4").tobytes()), "p")
    f = ctx.framebuffer([ctx.texture((side * fine, side * fine), 4, dtype="f4")])
    f.use()
    ctx.enable(moderngl.BLEND)
    ctx.blend_func = moderngl.ONE, moderngl.ONE
    values = dict(res=side * fine, zoom=span / 2 / 2.3704, pitchC=1, pitchS=0, cut=1, middle=tuple(tip - (seen - 0.5) * span), skyA=linear("FBF9FF"), skyB=linear("D9CFFB"))  # fmt: skip
    for name, v in values.items():
        if name in prog:
            prog[name] = v
    sheet = np.zeros((n // columns * side, columns * side, 4))
    for i in range(n):
        f.clear()
        prog["turn"] = 2 * np.pi * i / n
        for k in range(passes):
            prog["pass_"] = k + 1
            square.render()
        a = np.frombuffer(f.read(components=4, dtype="f4"), "f4").reshape(side * fine, side * fine, 4)[::-1] / passes
        # What is under its heart shows a little. Its skin is whole, to be seen on any background.
        a = (
            a
            * (1 - 0.16 * np.clip((distance_transform_edt(a[..., 3] > 0.5) / side / fine - 0.012) / 0.07, 0, 1))[
                ..., None
            ]
        )
        a = a.reshape(side, fine, side, fine, 4).mean((1, 3))
        c = a[..., :3] / np.maximum(a[..., 3:], 1e-4)
        c = np.where(c > 0.8, 0.8 + 0.2 * (1 - np.exp(-(c - 0.8) / 0.2)), c)
        c = np.clip(np.where(c > 0.0031308, 1.055 * np.maximum(c, 0) ** (1 / 2.4) - 0.055, 12.92 * c), 0, 1)
        r, q = i // columns * side, i % columns * side
        sheet[r : r + side, q : q + side] = np.dstack([c * a[..., 3:], a[..., 3:]])
    save(sheet, ACTS / "pointer.png")


def icon():
    n = 1024
    a = frame(n, 260, np.array([REST, REST]), eyes=True, cut=False, across=4.575, above=0.40)[..., :3]
    y, x = (np.mgrid[: n * 4, : n * 4] + 0.5) / 4
    r, bend = 226.0, 2.35
    u, v = (np.maximum(np.abs(q - 512) - (412 - r), 0) / r for q in (x, y))
    w = (u**bend + v**bend) ** (1 / bend)
    d = np.where(w > 0, (w - 1) * r, np.maximum(np.abs(x - 512), np.abs(y - 512)) - 412)
    m = np.clip(0.5 - d * 4, 0, 1).reshape(n, 4, n, 4).mean((1, 3))
    rim = np.clip((m - gaussian_filter(m, 2.2)) * 2.2, 0, 1) * np.abs(np.linspace(-1, 1, n))[:, None] * 0.55
    a = a + (1 - a) * rim[..., None]
    alpha = m + np.roll(gaussian_filter(m, 9), 7, 0) * 0.26 * (1 - m)
    out = Image.fromarray(picture(np.dstack([a * m[..., None], alpha])))
    for path in ("Resources/HoverIcon.png", "mintlify/favicon.png"):
        out.save(ROOT / path, optimize=True)


def look(path, *names, side=176):
    names = names or NAMES
    rows = [(act, i) for act in names for i in ((0, 36, 72, 108, 130) if act == "rest" else (9, 16, 37, 84, 186))]
    out = Image.new("RGB", (len(names) * (side + 8), 5 * (side + 8)), (205, 208, 214))
    draw = ImageDraw.Draw(out)
    for n, (act, i) in enumerate(rows):
        a = Image.fromarray(picture(frame(side, 4, **moment(act, i), eyes=True)))
        x, y = n // 5 * (side + 8) + 4, n % 5 * (side + 8) + 4
        draw.ellipse((x, y, x + side, y + side), (30, 26, 40))
        out.paste(a, (x, y), a)
    out.save(path)


if __name__ == "__main__":
    what, *more = sys.argv[1:] or ["-h"]
    if what == "acts":
        acts(more)
    elif what in ("welcome", "pointer", "icon", "look"):
        globals()[what](*more)
    else:
        sys.exit(__doc__)
