"""Draws the pixel art of the site (needs Pillow): python scripts/draw-pixels.py

Everything is shown at the pet's scale, two screen pixels each, and its colours come from the pet.
card-scene, card-petals: the provider card. town, train, cloud-*: the foot of the home page's first screen.
dusk: the footer. scene-*: the cards of the newest models. icons: one row of 24 x 24 pictures, in the order of ICONS in src/components/icons.ts.
The console's sidebar has a row of its own in public/site/console-8.
"""
import math
import random
from pathlib import Path

from PIL import Image

out = Path(__file__).parent.parent / "src/assets"
BAYER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
INK = "#2b1420"


def rgb(value):
    return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5)) + (255,)


def canvas(width, height):
    """Makes the picture the drawing functions below work on."""
    global scene, px, W, H
    W, H = width, height
    scene = Image.new("RGBA", (W, H))
    px = scene.load()


def put(x, y, colour):
    if 0 <= x < W and 0 <= y < H:
        px[x, y] = rgb(colour)


def rect(x0, y0, x1, y1, colour):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            put(x, y, colour)


def disc(cx, cy, r, colour):
    for y in range(math.floor(cy - r), math.ceil(cy + r) + 1):
        for x in range(math.floor(cx - r), math.ceil(cx + r) + 1):
            if math.hypot(x - cx, y - cy) <= r:
                put(x, y, colour)


def save(name, colours=64):
    if scene.getextrema()[3][0] == 255:
        scene.quantize(colours).save(out / name, optimize=True)
    else:
        scene.save(out / name, optimize=True)


# ---------------------------------------------------------------- The provider card
FLOOR = 100
rnd = random.Random(11)
canvas(106, 152)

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
def cloud(cx, foot, puffs, light="#fff3e4", middle="#fbc9b4", dark="#e89a9c"):
    top = {}
    for dx, dy, r in puffs:
        for x in range(cx + dx - r, cx + dx + r + 1):
            y = foot - dy - round(math.sqrt(r * r - (x - cx - dx) ** 2))
            top[x] = min(top.get(x, foot), y)
    for x, y0 in top.items():
        for y in range(y0, foot + 1):
            depth = y - y0
            put(x, y, light if depth < 2 else middle if depth < 5 or (depth < 7 and (x + y) % 2) else dark)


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
save("card-scene.png")

petals = Image.new("RGBA", (W, H))
pp = petals.load()
for i in range(13):
    x, y = rnd.randrange(W), (i * H) // 13 + rnd.randrange(6)
    light = i % 3 == 0
    for dx, dy, c in ((0, 0, "#ffd7de"), (1, 0, "#f7a8bb")) + (((0, 1, "#f7a8bb"),) if light else ()):
        pp[(x + dx) % W, (y + dy) % H] = rgb(c)
petals.save(out / "card-petals.png", optimize=True)


# ---------------------------------------------------------------- The town below the first screen
def town(name, far, near, wall, roof, window, lit, stone, stone_dark, grass, grass_light, blossom, trunk):
    rnd = random.Random(5)
    canvas(720, 84)
    rail = 52
    turn = math.tau / W  # whole waves, so the tile repeats without a seam
    for x in range(W):
        y = 26 + round(7 * math.sin(x * turn * 3) + 4 * math.sin(x * turn * 7 + 1))
        rect(x, y, x, rail, far)
        y = 38 + round(5 * math.sin(x * turn * 4 + 2) + 3 * math.sin(x * turn * 9))
        rect(x, y, x, rail, near)
    x = 4
    while x < W - 20:
        width, height = rnd.randint(12, 20), rnd.randint(9, 22)
        top = rail - height
        rect(x, top, x + width - 1, rail, rnd.choice(wall))
        colour = rnd.choice(roof)
        if rnd.random() < 0.55:
            for i in range(5):
                rect(x - 1 + i, top - i, x + width - i, top - i, colour)
        else:
            rect(x - 1, top - 1, x + width, top, colour)
            rect(x + 3, top - 5, x + 5, top - 2, colour)
        for wy in range(top + 4, rail - 3, 6):
            for wx in range(x + 2, x + width - 4, 5):
                rect(wx, wy, wx + 2, wy + 2, lit if rnd.random() < 0.55 else window)
        x += width + rnd.choice([0, 0, 1, 5, 12])
    # The viaduct the train runs on.
    rect(0, rail, W - 1, rail, INK)
    rect(0, rail + 1, W - 1, rail + 4, stone)
    rect(0, rail + 5, W - 1, rail + 5, stone_dark)
    for x in range(0, W, 40):
        rect(x + 15, rail + 6, x + 24, H - 1, stone)
        rect(x + 23, rail + 6, x + 24, H - 1, stone_dark)
        for i in range(5):
            rect(x + 15 - 5 + i, rail + 6 + i, x + 24 + 5 - i, rail + 6 + i, stone)
    for x in range(W):
        y = H - 9 - round(2.5 * math.sin(x * turn * 5) + 1.5 * math.sin(x * turn * 13))
        rect(x, y, x, H - 1, grass)
        put(x, y, grass_light)
        if x % 5 == 0:
            put(x, y - 1, grass_light)
        if rnd.random() < 0.12:
            put(x, rnd.randint(y + 2, H - 2), rnd.choice(blossom))
    for x in (34, 118, 196, 246, 338, 402, 476, 562, 598, 684):
        foot, r = H - 7, rnd.randint(8, 11)
        rect(x, foot - 13, x + 2, foot, trunk)
        for dx, dy, size in ((0, -17, r), (-r + 2, -14, r - 3), (r, -14, r - 3)):
            disc(x + 1 + dx, foot + dy, size, blossom[1])
        for _ in range(r * 14):
            a, d = rnd.random() * math.tau, math.sqrt(rnd.random()) * r * 1.25
            px_, py_ = round(x + 1 + math.cos(a) * d), round(foot - 17 + math.sin(a) * d * 0.8)
            if 0 <= px_ < W and px[px_, py_] == rgb(blossom[1]):
                put(px_, py_, blossom[0] if math.sin(a) < 0.1 else blossom[2])
    save(name)


town("town.png", far="#33263c", near="#422c46", wall=["#54364f", "#5f3c54", "#4a3049"], roof=["#8f4860", "#2f1d33", "#a05a4a"],
     window="#2b1d33", lit="#ffc56e", stone="#6a4b5c", stone_dark="#3d2838", grass="#2f3d3a", grass_light="#48594c",
     blossom=["#f3b3c4", "#c9748f", "#96506f"], trunk="#2b1420")

# The train: two cars, with the lights on.
canvas(98, 19)
for x in (0, 49):
    rect(x + 1, 1, x + 47, 14, INK)
    rect(x, 3, x + 48, 13, INK)
    rect(x + 2, 2, x + 46, 13, "#fff3e4")
    rect(x + 1, 4, x + 47, 12, "#fff3e4")
    rect(x + 2, 2, x + 46, 2, "#fbd295")
    rect(x + 1, 10, x + 47, 12, "#c96442")
    for wx in (5, 13, 28, 36):
        rect(x + wx, 4, x + wx + 5, 8, INK)
        rect(x + wx + 1, 5, x + wx + 4, 7, "#ffd98a")
    rect(x + 21, 4, x + 25, 12, INK)
    rect(x + 22, 5, x + 24, 11, "#f7b98a")
    for wx in (8, 13, 34, 39):
        disc(x + wx, 15.5, 1.6, INK)
        put(x + wx, 16, "#b89a90")
rect(48, 11, 49, 12, INK)
put(97, 11, "#ffd98a")
save("train.png")

for name, puffs, width in (("cloud-1.png", [(-20, 0, 6), (-9, 2, 10), (5, 5, 12), (18, 1, 8), (28, 0, 4)], 62),
                           ("cloud-2.png", [(-10, 0, 5), (0, 2, 8), (11, 0, 6)], 36)):
    canvas(width, 20)
    cloud(28 if width == 62 else 16, 19, puffs, "#fff9f0", "#fbdccb", "#f3bfb4")
    save(name)


# ---------------------------------------------------------------- The dusk over the footer
rnd = random.Random(3)
canvas(960, 110)
FLOOR = 88
for y in range(FLOOR):
    place = (y / FLOOR) ** 0.9 * (len(SKY) - 1)
    for x in range(W):
        step = int(place) + (place % 1 > (BAYER[y % 4][x % 4] + 0.5) / 16)
        put(x, y, SKY[min(step, len(SKY) - 1)])
for _ in range(150):
    put(rnd.randrange(W), rnd.randrange(28), rnd.choice(["#fff3d6", "#f7b9c4"]))
disc(480, 44, 30, "#f8bd85")
disc(480, 44, 28, "#fbd295")
disc(477, 41, 25, "#ffe9b8")
for x, y, r in ((464, 34, 4), (492, 38, 3), (478, 54, 5)):
    disc(x, y, r, "#fbd295")
for cx, foot in ((40, 58), (190, 48), (330, 64), (446, 66), (560, 54), (700, 62), (860, 46)):
    size = rnd.randint(7, 11)
    cloud(cx, foot, [(-2 * size, 0, size - 2), (-size // 2, 2, size), (size, 3, size), (2 * size + 2, 0, size - 3)])
x = 0
while x < W:
    width, height = rnd.randint(8, 16), rnd.randint(8, 26)
    rect(x, FLOOR - height, x + width - 1, FLOOR, "#6b3352")
    rect(x, FLOOR - height, x + width - 1, FLOOR - height, "#8f4860")
    if rnd.random() < 0.3:
        rect(x + 3, FLOOR - height - 5, x + 3, FLOOR - height, "#6b3352")
    for wy in range(FLOOR - height + 3, FLOOR - 1, 4):
        for wx in range(x + 2, x + width - 2, 3):
            if rnd.random() < 0.5:
                rect(wx, wy, wx, wy + 1, "#ffc56e")
    x += width
rect(0, FLOOR - 13, W - 1, FLOOR - 13, INK)
rect(0, FLOOR - 12, W - 1, FLOOR - 12, "#a35a62")
for x in range(2, W, 6):
    rect(x, FLOOR - 11, x, FLOOR - 1, "#3d1c2e")
rect(0, FLOOR, W - 1, H - 1, "#4a2338")
rect(0, FLOOR, W - 1, FLOOR, "#a35a62")
for y in range(FLOOR + 1, H):
    for x in range(W):
        if (y - FLOOR) % 6 == 0 or (x + ((y - FLOOR) // 6) * 7) % 15 == 0:
            put(x, y, "#3d1c2e")
save("dusk.png")


# ---------------------------------------------------------------- The cards of the newest models
def sky(colours, foot):
    for y in range(foot):
        place = (y / foot) ** 0.9 * (len(colours) - 1)
        for x in range(W):
            step = int(place) + (place % 1 > (BAYER[y % 4][x % 4] + 0.5) / 16)
            put(x, y, colours[min(step, len(colours) - 1)])


def sparkle(x, y, colour):
    for dx, dy in ((0, 0), (1, 0), (-1, 0), (0, 1), (0, -1), (2, 0), (-2, 0), (0, 2), (0, -2)):
        put(x + dx, y + dy, colour)


def ground(foot, top, body, dark):
    rect(0, foot, W - 1, H - 1, body)
    rect(0, foot, W - 1, foot, top)
    for x in range(W):
        for y in range(foot + 2, H):
            if (x * 7 + y * 13) % 23 == 0:
                put(x, y, dark)


def tower(x, top, foot, width, roof):
    rect(x, top, x + width - 1, foot, "#4a3560")
    rect(x, top, x, foot, "#6d5285")
    for i in range(width // 2 + 2):
        rect(x - 1 + i, top - 1 - i * 2, x + width - i, top - i * 2, roof)
    for y in range(top + 4, foot - 3, 7):
        rect(x + width // 2 - 1, y, x + width // 2, y + 2, "#ffd98a")


# Fable: a castle under the stars.
rnd = random.Random(21)
canvas(220, 80)
sky(["#1d1738", "#2b2050", "#45306b", "#6e4684", "#a8648f", "#e29a96"], 66)
for _ in range(90):
    put(rnd.randrange(W), rnd.randrange(44), rnd.choice(["#fff3d6", "#ffd98a", "#c9b8f0"]))
for x, y in ((24, 12), (70, 22), (128, 9), (176, 20), (204, 8)):
    sparkle(x, y, "#ffe9b8")
for x in range(150, 180):
    for y in range(8, 36):
        if math.hypot(x - 164, y - 22) <= 11 and math.hypot(x - 169, y - 19) > 10:
            put(x, y, "#ffe9b8")
for x, top, width, roof in ((22, 44, 9, "#c96442"), (34, 34, 11, "#e07a98"), (48, 46, 8, "#c96442"), (168, 42, 9, "#e07a98"), (181, 32, 12, "#c96442"), (197, 46, 8, "#e07a98")):
    tower(x, top, 66, width, roof)
rect(22, 54, 56, 66, "#4a3560")
rect(168, 54, 205, 66, "#4a3560")
ground(66, "#8a6aa0", "#38284f", "#2a1d3e")
save("scene-fable.png")

# Opus: sunrise over the peaks.
rnd = random.Random(22)
canvas(220, 80)
sky(["#5b2f5e", "#94476c", "#cf6a68", "#ee9365", "#f9c07f", "#fde3ae"], 66)
disc(110, 44, 30, "#fbd295")
disc(110, 44, 27, "#ffe9b8")
for peak, top, slope, colour, snow in ((30, 26, 1.0, "#7d4468", "#ffe3d0"), (196, 22, 1.0, "#7d4468", "#ffe3d0"), (68, 42, 1.3, "#5a3154", "#f7b98a"), (160, 40, 1.3, "#5a3154", "#f7b98a")):
    for x in range(W):
        y = top + round(abs(x - peak) / slope) + (x * 5 % 3 == 0)
        if y < 66:
            rect(x, y, x, 66, colour)
            if y < top + 9:
                rect(x, y, x, min(y + 3 + x % 3, top + 11), snow)
cloud(20, 58, [(-12, 0, 5), (0, 2, 8), (12, 0, 6)])
cloud(198, 60, [(-10, 0, 5), (2, 2, 8), (14, 0, 6)])
ground(66, "#a35a62", "#4a2338", "#3d1c2e")
save("scene-opus.png")

# Sonnet: a clear night over a meadow, with notes in the air.
rnd = random.Random(23)
canvas(220, 80)
sky(["#17304a", "#1f4660", "#2f6675", "#549085", "#93bd95", "#d9e2ae"], 66)
for _ in range(50):
    put(rnd.randrange(W), rnd.randrange(30), "#eaf6e4")
for x in range(W):
    y = 54 + round(5 * math.sin(x / 23) + 3 * math.sin(x / 9 + 1))
    rect(x, y, x, 66, "#2f6057")
for x, y, colour in ((28, 22, "#ffd98a"), (62, 36, "#f7b4c4"), (158, 16, "#f7b4c4"), (188, 34, "#ffd98a")):
    rect(x, y, x + 1, y + 11, colour)
    rect(x + 8, y - 2, x + 9, y + 9, colour)
    for i in range(10):
        rect(x + i, y - i // 4, x + i, y + 2 - i // 4, colour)
    disc(x - 1, y + 12, 2.3, colour)
    disc(x + 7, y + 10, 2.3, colour)
ground(66, "#8fc08a", "#2c5548", "#214439")
for _ in range(46):
    x = rnd.randrange(W)
    put(x, rnd.randint(67, 77), rnd.choice(["#ffe3e8", "#f7b4c4", "#ffd98a"]))
save("scene-sonnet.png")


# ---------------------------------------------------------------- Icons
RED, ROSE, ORANGE, GOLD, CREAM, PEACH, PLUM, GREEN, BLUE = (
    "#c96442", "#e07a98", "#e8843c", "#ffc94f", "#fff3e4", "#f7b98a", "#6b3352", "#7fa86b", "#8fb4cf")


def envelope():
    rect(3, 7, 20, 18, CREAM)
    for i in range(9):
        put(3 + i, 7 + i * 3 // 4, PEACH)
        put(20 - i, 7 + i * 3 // 4, PEACH)
        put(3 + i, 8 + i * 3 // 4, INK)
        put(20 - i, 8 + i * 3 // 4, INK)
    rect(3, 18, 20, 18, PEACH)
    for x, y in ((11, 10), (13, 10), (10, 11), (11, 11), (12, 11), (13, 11), (14, 11), (11, 12), (12, 12), (13, 12), (12, 13)):
        put(x, y, ROSE)


def key():
    disc(7.5, 8.5, 5, GOLD)
    disc(7.5, 8.5, 1.6, INK)
    for i in range(10):
        rect(11 + i, 11 + i, 12 + i, 12 + i, GOLD)
    rect(17, 20, 18, 21, GOLD)
    rect(14, 17, 15, 18, GOLD)
    for x, y in ((4, 6), (5, 5), (6, 5), (4, 7)):
        put(x, y, CREAM)


def terminal():
    rect(2, 4, 21, 19, PLUM)
    rect(2, 4, 21, 6, PEACH)
    for x, colour in ((4, RED), (6, GOLD), (8, GREEN)):
        put(x, 5, colour)
    for x, y in ((5, 10), (6, 11), (7, 12), (6, 13), (5, 14)):
        rect(x, y, x + 1, y, GOLD)
    rect(10, 14, 15, 15, CREAM)


def coin():
    disc(11.5, 11.5, 9, GOLD)
    disc(11.5, 11.5, 6.6, ORANGE)
    disc(11, 11, 6, GOLD)
    rect(11, 6, 12, 17, INK)
    rect(8, 8, 15, 9, INK)
    rect(8, 11, 15, 12, INK)
    rect(8, 14, 15, 15, INK)
    rect(8, 10, 9, 10, INK)
    rect(14, 13, 15, 13, INK)
    for x, y in ((5, 7), (6, 6), (7, 5), (4, 8)):
        put(x, y, CREAM)


def price():
    for i in range(6):
        rect(3 + i, 11 - i, 20, 11 - i, RED)
        rect(3 + i, 12 + i, 20, 12 + i, RED)
    rect(9, 7, 19, 7, PEACH)
    disc(7.5, 11.5, 1.6, CREAM)
    rect(12, 10, 17, 10, CREAM)
    rect(12, 13, 17, 13, CREAM)


def receipt():
    rect(4, 3, 16, 20, CREAM)
    for x in range(4, 17, 4):
        rect(x, 20, x + 1, 20, "#010101")
    for y, end in ((6, 13), (9, 11), (12, 9)):
        rect(6, y, end, y, PLUM)
    disc(15, 14, 4.6, INK)
    disc(15, 14, 3.4, BLUE)
    put(14, 12, CREAM)
    put(13, 13, CREAM)
    for i in range(3):
        rect(18 + i, 17 + i, 19 + i, 18 + i, ORANGE)


def jar():
    rect(7, 3, 16, 5, ORANGE)
    rect(5, 7, 18, 20, BLUE)
    rect(6, 6, 17, 6, CREAM)
    rect(5, 12, 18, 20, ROSE)
    for x, y, colour in ((7, 14, GOLD), (12, 13, CREAM), (15, 17, GOLD), (9, 18, CREAM), (12, 16, ORANGE)):
        rect(x, y, x + 1, y + 1, colour)
    rect(6, 8, 6, 17, CREAM)


def book():
    rect(2, 5, 21, 19, RED)
    rect(3, 4, 11, 17, CREAM)
    rect(12, 4, 20, 17, CREAM)
    rect(11, 5, 12, 18, PEACH)
    for y in (7, 10, 13):
        rect(5, y, 9, y, PLUM)
        rect(14, y, 18, y, PLUM)
    rect(16, 3, 17, 9, ROSE)


def wrench():
    for i in range(11):
        rect(8 + i, 8 + i, 10 + i, 10 + i, BLUE)
    disc(7, 7, 4.8, BLUE)
    rect(6, 1, 8, 6, "#010101")
    rect(2, 2, 5, 3, "#010101")
    for x, y in ((3, 7), (3, 8), (4, 9), (10, 11), (12, 13)):
        put(x, y, CREAM)
    for x, y in ((18, 4), (17, 5), (18, 5), (19, 5), (18, 6), (5, 18), (4, 19), (5, 19), (6, 19), (5, 20)):
        put(x, y, GOLD)


def puzzle():
    rect(3, 8, 11, 19, ORANGE)
    rect(12, 8, 20, 19, GREEN)
    disc(7, 6.5, 2.3, ORANGE)
    disc(13, 13.5, 2.3, ORANGE)
    disc(16.5, 8, 2, "#010101")
    rect(4, 9, 10, 9, PEACH)
    rect(19, 11, 19, 18, "#b5cc94")


def crown():
    rect(4, 13, 19, 18, GOLD)
    for x in (4, 11, 18):
        for i in range(6):
            rect(x - (i > 3) * (x > 4), 7 + i, x + 1 + (i > 3) * (x < 18), 7 + i, GOLD)
        disc(x + 0.5, 5.5, 1.5, ROSE)
    rect(4, 17, 19, 18, ORANGE)
    for x, colour in ((7, RED), (11, BLUE), (15, RED)):
        rect(x, 14, x + 1, 15, colour)
    rect(5, 10, 5, 13, CREAM)


def gem():
    for i in range(5):
        rect(7 - i, 4 + i, 16 + i, 4 + i, ORANGE)
    for i in range(11):
        rect(3 + i * 3 // 4, 9 + i, 20 - i * 3 // 4, 9 + i, RED)
    for i in range(11):
        rect(9 + i // 5, 9 + i, 14 - i // 5, 9 + i, PEACH)
    rect(9, 4, 14, 8, CREAM)
    rect(3, 9, 20, 9, GOLD)


def note():
    rect(8, 5, 9, 17, ROSE)
    rect(18, 3, 19, 15, ROSE)
    for i in range(12):
        rect(8 + i, 5 - i // 5, 8 + i, 8 - i // 5, ROSE)
    disc(6.5, 17.5, 3, ROSE)
    disc(16.5, 15.5, 3, ROSE)
    for x, y in ((5, 16), (15, 14), (10, 5), (11, 5)):
        put(x, y, CREAM)


def leaf():
    for y in range(3, 19):
        half = round(6.5 * math.sin((y - 2) / 17 * math.pi) ** 0.8)
        rect(12 - half, y, 12 + half, y, GREEN)
    rect(12, 6, 12, 21, "#48694a")
    for i in range(3):
        put(11 - i, 11 - i, "#48694a")
        put(13 + i, 14 - i, "#48694a")
        put(9 - i // 2, 7 + i * 2, "#d3e3b0")


def trophy():
    rect(7, 3, 16, 10, GOLD)
    for i in range(4):
        rect(7 + i, 11 + i, 16 - i, 11 + i, GOLD)
    rect(4, 5, 5, 9, ORANGE)
    rect(18, 5, 19, 9, ORANGE)
    rect(6, 10, 6, 10, ORANGE)
    rect(17, 10, 17, 10, ORANGE)
    rect(11, 15, 12, 17, ORANGE)
    rect(7, 18, 16, 20, PLUM)
    rect(8, 4, 8, 9, CREAM)
    rect(14, 4, 15, 10, ORANGE)


ICONS = [envelope, key, terminal, coin, price, receipt, jar, book, wrench, puzzle, crown, gem, note, leaf, trophy]


def row(icons):
    sheet = Image.new("RGBA", (24 * len(icons), 24))
    for index, icon in enumerate(icons):
        canvas(24, 24)
        icon()
        # #010101 cuts a hole. Everything else gets a dark outline, like the pet.
        solid = {(x, y) for x in range(24) for y in range(24) if px[x, y][3] and px[x, y][:3] != (1, 1, 1)}
        for x in range(24):
            for y in range(24):
                if (x, y) not in solid:
                    near = any((x + dx, y + dy) in solid for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)))
                    px[x, y] = rgb(INK) if near else (0, 0, 0, 0)
        sheet.paste(scene, (24 * index, 0))
    return sheet


row(ICONS).save(out / "icons.png", optimize=True)


# ---------------------------------------------------------------- The console's sidebar: its own row of icons
def house():
    for i in range(8):
        rect(11 - i, 3 + i, 12 + i, 3 + i, RED)
    rect(16, 3, 17, 7, ORANGE)
    rect(5, 11, 18, 19, CREAM)
    rect(10, 14, 13, 19, PLUM)
    put(12, 17, GOLD)
    rect(6, 13, 8, 15, BLUE)
    rect(15, 13, 17, 15, BLUE)


def gift():
    rect(3, 8, 20, 11, ROSE)
    rect(4, 12, 19, 20, RED)
    rect(10, 8, 13, 20, GOLD)
    for x in (6, 13):
        rect(x, 4, x + 4, 7, GOLD)
        rect(x + 1, 5, x + 3, 6, ORANGE)


def card():
    rect(2, 5, 21, 19, CREAM)
    rect(2, 5, 21, 7, ORANGE)
    disc(7.5, 11.5, 2, PEACH)
    rect(5, 14, 10, 17, PLUM)
    for y, end in ((10, 19), (13, 17), (16, 18)):
        rect(13, y, end, y, PLUM)


def gauge():
    rect(3, 14, 6, 20, GREEN)
    rect(8, 10, 11, 20, BLUE)
    rect(13, 6, 16, 20, GOLD)
    rect(18, 3, 21, 20, ROSE)


def computer():
    rect(3, 3, 20, 15, CREAM)
    rect(5, 5, 18, 13, PLUM)
    rect(10, 16, 13, 17, ROSE)
    rect(6, 18, 17, 20, CREAM)
    rect(11, 6, 12, 9, GOLD)
    rect(9, 9, 14, 9, GOLD)
    rect(10, 10, 13, 10, GOLD)
    rect(11, 11, 12, 11, GOLD)


def shield():
    rect(4, 4, 19, 12, ORANGE)
    rect(10, 2, 13, 3, ORANGE)
    for i in range(8):
        rect(4 + i, 13 + i, 19 - i, 13 + i, ORANGE)
    rect(6, 6, 11, 12, CREAM)
    rect(12, 6, 17, 12, GOLD)
    for i in range(6):
        rect(6 + i, 13 + i, 11, 13 + i, CREAM)
        rect(12, 13 + i, 17 - i, 13 + i, GOLD)


CONSOLE = [house, crown, book, gauge, key, receipt, gift, card, wrench, computer, shield]
row(CONSOLE).save(Path(__file__).parent.parent / "public/site/console-8/icons.png", optimize=True)
