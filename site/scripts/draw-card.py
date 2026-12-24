"""Draws the pixel art of the provider card: python scripts/draw-card.py

card-scene.png is the backdrop, card-petals.png a tile of falling petals. Both are 106 x 152 pixels and are shown at
the pet's scale (two screen pixels each). The colours come from the pet.
"""
import math
import random
from pathlib import Path

from PIL import Image

W, H = 106, 152
FLOOR = 100
out = Path(__file__).parent.parent / "src/assets"
rnd = random.Random(11)
BAYER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]


def rgb(value):
    return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5)) + (255,)


scene = Image.new("RGBA", (W, H))
px = scene.load()


def put(x, y, colour):
    if 0 <= x < W and 0 <= y < H:
        px[x, y] = rgb(colour)


def rect(x0, y0, x1, y1, colour):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            put(x, y, colour)


# Sky: bands of dusk, dithered into each other.
SKY = ["#4a2a5c", "#6e3a6b", "#a04f74", "#d56f73", "#f0966f", "#f8bd85", "#fcdca6"]
for y in range(FLOOR):
    place = (y / FLOOR) ** 0.9 * (len(SKY) - 1)
    for x in range(W):
        step = int(place) + (place % 1 > (BAYER[y % 4][x % 4] + 0.5) / 16)
        put(x, y, SKY[min(step, len(SKY) - 1)])
for _ in range(26):
    put(rnd.randrange(W), rnd.randrange(34), rnd.choice(["#fff3d6", "#f7b9c4"]))
for x, y in ((14, 24), (91, 12), (60, 7)):
    for dx, dy in ((0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)):
        put(x + dx, y + dy, "#fff3d6")

# The moon behind the pet's head.
MX, MY, R = 55, 46, 31
for y in range(MY - R - 3, MY + R + 4):
    for x in range(MX - R - 3, MX + R + 4):
        d = math.hypot(x - MX, y - MY)
        if d <= R:
            put(x, y, "#ffe9b8" if math.hypot(x - MX + 5, y - MY + 5) < R - 3 else "#fbd295")
        elif d <= R + 3 and (x + y) % 2 == 0:
            put(x, y, "#f8bd85")
for x, y, r in ((40, 30, 4), (72, 36, 3), (35, 52, 3), (70, 62, 5)):
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            if math.hypot(dx, dy) <= r:
                put(x + dx, y + dy, "#fbd295")


# Clouds: heaps of discs with a lit top and a flat foot.
def cloud(cx, foot, puffs):
    top = {}
    for dx, dy, r in puffs:
        for x in range(cx + dx - r, cx + dx + r + 1):
            y = foot - dy - round(math.sqrt(r * r - (x - cx - dx) ** 2))
            top[x] = min(top.get(x, foot), y)
    for x, y0 in top.items():
        for y in range(y0, foot + 1):
            depth = y - y0
            put(x, y, "#fff3e4" if depth < 2 else "#fbc9b4" if depth < 5 or (depth < 7 and (x + y) % 2) else "#e89a9c")


cloud(12, 66, [(-10, 0, 8), (0, 3, 9), (11, 0, 7), (20, 0, 4)])
cloud(95, 60, [(-15, 0, 5), (-6, 2, 8), (6, 4, 10)])

# The town.
x = 0
while x < W:
    width, height = rnd.randint(7, 13), rnd.randint(9, 24)
    rect(x, FLOOR - height, x + width - 1, FLOOR, "#6b3352")
    rect(x, FLOOR - height, x + width - 1, FLOOR - height, "#8f4860")
    if rnd.random() < 0.4:
        rect(x + 3, FLOOR - height - 5, x + 3, FLOOR - height, "#6b3352")
    for wy in range(FLOOR - height + 3, FLOOR - 1, 4):
        for wx in range(x + 2, x + width - 2, 3):
            if rnd.random() < 0.5:
                rect(wx, wy, wx, wy + 1, "#ffc56e")
    x += width

# The roof with its railing.
rect(0, FLOOR - 13, W - 1, FLOOR - 13, "#2b1420")
rect(0, FLOOR - 12, W - 1, FLOOR - 12, "#a35a62")
for x in range(2, W, 6):
    rect(x, FLOOR - 11, x, FLOOR - 1, "#3d1c2e")
rect(0, FLOOR, W - 1, H - 1, "#4a2338")
rect(0, FLOOR, W - 1, FLOOR, "#a35a62")
for y in range(FLOOR + 1, H):
    for x in range(W):
        if (y - FLOOR) % 6 == 0 or (x + ((y - FLOOR) // 6) * 7) % 14 == 0:
            put(x, y, "#3d1c2e")
for x in range(32, 77):
    for y in range(105, 110):
        if ((x - 54) / 22) ** 2 + ((y - 107) / 2.6) ** 2 <= 1:
            put(x, y, "#2b1420")


# A cherry branch from the upper right corner.
def branch(points, thick):
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        steps = max(abs(x1 - x0), abs(y1 - y0))
        for i in range(steps + 1):
            x, y = round(x0 + (x1 - x0) * i / steps), round(y0 + (y1 - y0) * i / steps)
            for t in range(thick):
                put(x, y + t, "#3d1c2e" if t else "#6b3a3a")


branch([(106, 4), (90, 9), (76, 8), (62, 13)], 3)
branch([(92, 9), (84, 18), (80, 25)], 2)
branch([(106, 18), (98, 25), (96, 34)], 2)
for cx, cy, r in ((101, 3, 8), (88, 5, 7), (76, 6, 6), (64, 12, 5), (83, 20, 5), (79, 27, 4), (102, 20, 6), (96, 33, 5)):
    for _ in range(r * r):
        a, d = rnd.random() * math.tau, math.sqrt(rnd.random()) * r
        x, y = round(cx + math.cos(a) * d), round(cy + math.sin(a) * d * 0.75)
        colour = rnd.choice(["#ffd7de", "#f7a8bb", "#f7a8bb", "#e07a98"])
        put(x, y, colour)
        put(x + 1, y, colour)
    for _ in range(max(2, r // 2)):
        x, y = cx + rnd.randint(-r + 2, r - 2), cy + rnd.randint(-r // 2, r // 2)
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            put(x + dx, y + dy, "#fff0f2")
        put(x, y, "#d9527c")
scene.quantize(64).save(out / "card-scene.png", optimize=True)

petals = Image.new("RGBA", (W, H))
pp = petals.load()
for i in range(13):
    x, y = rnd.randrange(W), (i * H) // 13 + rnd.randrange(6)
    light = i % 3 == 0
    for dx, dy, c in ((0, 0, "#ffd7de"), (1, 0, "#f7a8bb")) + (((0, 1, "#f7a8bb"),) if light else ()):
        pp[(x + dx) % W, (y + dy) % H] = rgb(c)
petals.save(out / "card-petals.png", optimize=True)
