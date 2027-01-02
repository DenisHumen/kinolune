# SPDX-License-Identifier: MPL-2.0
"""The mark v3 as true geometry.

The same formulas as design/brand/v3/src/glass.frag (the shape the owner chose), turned
into a mesh: a rough surface out of a grid, then every point is pulled onto the exact
surface and gets its exact normal. Glass shows every dent, so nothing is rounded here.
"""

import numpy as np

# BASE of design/brand/v3/src/poses.mjs.
HOLE = (0.4465, 0.308, 0.811)
TIP, MELT = 0.018, 0.6
PLAY = (0.39, 0.10, 0.26, 0.15)
DEPTH = (0.288, 0.145)
CENTRE = (-0.05, -0.02)


def crescent(x, y):
    a = np.hypot(x, y) - 1.0
    b = HOLE[2] - np.hypot(x - HOLE[0], y - HOLE[1])
    g = a - b
    m = -0.5 * (a + b + np.sqrt(g * g + 0.02))
    k = TIP + MELT * 0.5 * (m + np.sqrt(m * m + 0.002))
    return np.maximum(a, b) + k * np.log1p(np.exp(-np.abs(g) / k))


def moon(x, y, z):
    h = 0.36
    qx, qy = crescent(x, y) + h, np.abs(z * (h / DEPTH[0]))
    d = np.minimum(np.maximum(qx, qy), 0.0) + np.hypot(np.maximum(qx, 0.0), np.maximum(qy, 0.0)) - h
    return d * min(1.0, DEPTH[0] / h)


def triangle(x, y):
    """Distance to the outline of the button: exactly the logo at the edge, softer inside.

    Inside, the arcs of the corners shrink to a point and the light on the bevel breaks
    there with a cut. So the deeper the bevel goes, the more it follows a triangle whose
    sides run into each other without any jump of curvature.
    """
    k = 3.0**0.5
    px, py = np.abs(y - PLAY[1]) - PLAY[2], x - PLAY[0] + PLAY[2] / k
    fold = px + k * py > 0.0
    px, py = np.where(fold, (px - k * py) / 2.0, px), np.where(fold, (-k * px - py) / 2.0, py)
    px = px - np.clip(px, -2.0 * PLAY[2], 0.0)
    exact = -np.hypot(px, py) * np.sign(py) - PLAY[3]
    c = 0.05  # as round as the arcs are at half of the bevel: there the two run together
    far = PLAY[2] / 3.0**0.5 + PLAY[3]
    sides = [(x - PLAY[0]) * np.cos(t) + (y - PLAY[1]) * np.sin(t) - far for t in (np.pi, np.pi / 3, -np.pi / 3)]
    top = np.maximum(np.maximum(sides[0], sides[1]), sides[2])
    soft = top + c * np.log(sum(np.exp((s - top) / c) for s in sides))
    w = np.clip(-exact / 0.16, 0.0, 1.0)
    w = w * w * (3.0 - 2.0 * w)
    return exact * (1.0 - w) + soft * w


def horns(x, y):
    """1 at the two tips of the crescent, 0 where the glass is thick."""
    d = np.hypot(HOLE[0], HOLE[1])
    ax, ay = HOLE[0] / d, HOLE[1] / d
    along = (1.0 - HOLE[2] ** 2 + d * d) / (2.0 * d)
    u, v = x * ax + y * ay, np.abs(y * ax - x * ay)
    away = np.hypot(u - along, v - np.sqrt(1.0 - along * along))
    t = np.clip((0.60 - away) / 0.50, 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def button(x, y, z):
    h = DEPTH[1]
    qx, qy = np.maximum(triangle(x, y) + h, 0.0), np.maximum(np.abs(z), 0.0)
    return (qx**2.2 + qy**2.2) ** (1.0 / 2.2) - h


def gradient(f, p, e=1e-4):
    out = np.empty_like(p)
    for i in range(3):
        d = np.zeros(3)
        d[i] = e
        out[:, i] = (f(*(p + d).T) - f(*(p - d).T)) / (2 * e)
    return out


def mesh(f, lo, hi, step):
    """Points, normals and quads of the surface f = 0 inside the box lo…hi."""
    import openvdb

    axes = [np.arange(a, b + step, step) for a, b in zip(lo, hi)]
    field = np.empty([len(a) for a in axes], np.float32)
    y, z = np.meshgrid(axes[1], axes[2], indexing="ij")
    for i, x in enumerate(axes[0]):
        field[i] = f(x, y, z)
    grid = openvdb.FloatGrid(background=1.0)
    grid.copyFromArray(np.clip(field, -4 * step, 4 * step), tolerance=0.0)
    points, quads = grid.convertToQuads(0.0)
    p = points.astype(np.float64) * step + np.array(lo)
    for _ in range(12):
        g = gradient(f, p)
        move = f(*p.T)[:, None] * g / np.maximum((g * g).sum(1, keepdims=True), 1e-3)
        size = np.linalg.norm(move, axis=1, keepdims=True)
        p -= move * np.minimum(1.0, 0.5 * step / np.maximum(size, 1e-12))
    n = gradient(f, p)
    n /= np.linalg.norm(n, axis=1, keepdims=True)
    return p, n, quads, float(np.abs(f(*p.T)).max())


def build(step=0.006):
    c = np.array([CENTRE[0], CENTRE[1], 0.0])
    out = {}
    for name, f, lo, hi in (
        ("moon", moon, (-1.04, -1.04, -0.32), (1.04, 1.04, 0.32)),
        ("play", button, (-0.1, -0.4, -0.17), (0.9, 0.6, 0.17)),
    ):
        p, n, q, err = mesh(f, lo, hi, step)
        print(f"{name}: {len(p)} points, {len(q)} quads, furthest from the surface {err:.2e}")
        out[name] = (p - c, n, q, horns(p[:, 0], p[:, 1]) if f is moon else np.zeros(len(p)))
    return out
