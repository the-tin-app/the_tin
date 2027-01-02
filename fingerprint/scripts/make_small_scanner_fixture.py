"""Makes ios/TheTin/Tests/Fixtures/SmallScanner/toy.json: a stand-in small scanner for the iOS tests.

The real models are a download and never part of this repository, and Core ML only runs on Apple's
systems. So the tests install three tiny made-up models with the same inputs, outputs and weight format,
run them over a made-up picture, and compare with the numbers this script got by following FORMAT.md in
PyTorch and OpenCV. A wrong crop, color order, strip, table layout or weight shows up as a different score.

Needs torch 2.7, coremltools 9, opencv-python and numpy. Run again only when the recipe changes.
"""
import base64
import json
import os
import struct
import tempfile

import coremltools as ct
import coremltools.optimize.coreml as cto
import cv2
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

OUT = os.path.join(os.path.dirname(__file__), "../../ios/TheTin/Tests/Fixtures/SmallScanner/toy.json")
CARDS, D = 40, 128
torch.manual_seed(7)
rng = np.random.RandomState(7)


class Finder(nn.Module):
    """Each corner is the spot of its own color: red, green, blue, yellow."""
    def __init__(self):
        super().__init__()
        self.heat = nn.Conv2d(3, 4, 1)
        self.off = nn.Conv2d(3, 8, 1)
        with torch.no_grad():
            self.heat.weight.copy_(torch.tensor([[1., -1, -1], [-1, 1, -1], [-1, -1, 1], [1, 1, -3]]).view(4, 3, 1, 1) * 8)
            self.heat.bias.zero_()
            self.off.weight.mul_(0.2)

    def forward(self, x):
        x = F.avg_pool2d(x / 255.0, 4)
        heat = self.heat(x)
        return heat, self.off(x), heat.amax((2, 3)).sum(1) * 0.5 - 6


class Embedder(nn.Module):
    def __init__(self, channels, pool, cells):
        super().__init__()
        self.pool, self.line = pool, nn.Linear(channels * cells, D)

    def forward(self, x):
        return F.normalize(self.line(F.avg_pool2d(x / 255.0, self.pool).flatten(1) - 0.4), dim=-1)


finder, whole, strip = Finder().eval(), Embedder(3, (39, 28), 64).eval(), Embedder(1, (8, 20), 128).eval()


def package(model, shape, name, gray, outputs):
    traced = torch.jit.trace(model, torch.rand(*shape) * 255)
    layout = ct.colorlayout.GRAYSCALE if gray else ct.colorlayout.RGB
    ml = ct.convert(traced, inputs=[ct.ImageType(name=name, shape=shape, color_layout=layout)],
                    outputs=[ct.TensorType(name=o) for o in outputs], convert_to="mlprogram",
                    minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
    config = cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(
        mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=512))
    return cto.linear_quantize_weights(ml, config)


def files_of(ml, top):
    with tempfile.TemporaryDirectory() as tmp:
        root = os.path.join(tmp, top)
        ml.save(root)
        return {os.path.relpath(os.path.join(d, f), tmp): open(os.path.join(d, f), "rb").read()
                for d, _, fs in os.walk(root) for f in fs}


def quantize(model):
    """What the packages above hold: one int8 scale per output channel."""
    for m in model.modules():
        if isinstance(m, (nn.Conv2d, nn.Linear)) and m.weight.numel() > 512:
            w = m.weight.data
            s = w.abs().flatten(1).amax(1).div(127).view(-1, *[1] * (w.dim() - 1))
            m.weight.data = (w / s).round().clamp(-127, 127) * s


# --- the picture: a made-up card, upside down and tilted, a colored spot on each of its corners ---
def card_art():
    h, w = 920, 660
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    b = 120 + 60 * np.sin(x / 90) * np.cos(y / 130)
    g = 110 + 50 * np.cos((x + 2 * y) / 210)
    r = 130 + 45 * np.sin((3 * x - y) / 260)
    art = np.stack([b, g, r], -1)
    for k in range(7):                       # lines of "text" at the top and bottom, so strips differ
        for top in (30 + 14 * k, 790 + 15 * k):
            left = 40 + (k * 83) % 300
            art[top:top + 8, left:left + 220] = 60 + 12 * k
    return np.clip(art, 50, 200).astype(np.uint8)


W, H = 600, 800
art = card_art()
truth = np.float32([[470, 640], [150, 610], [170, 170], [455, 190]])   # the card's own TL, TR, BR, BL
warp = cv2.getPerspectiveTransform(np.float32([[0, 0], [659, 0], [659, 919], [0, 919]]), truth)
picture = np.full((H, W, 3), 128, np.uint8)
picture[:, :, 0] = np.linspace(110, 140, W, dtype=np.uint8)
mask = cv2.warpPerspective(np.full(art.shape[:2], 255, np.uint8), warp, (W, H))
picture = np.where(mask[..., None] > 0, cv2.warpPerspective(art, warp, (W, H)), picture)
yy, xx = np.mgrid[0:H, 0:W]
for (cx, cy), bgr in zip(truth, [(0, 0, 255), (0, 255, 0), (255, 0, 0), (0, 255, 255)]):
    a = np.clip(1.4 - np.hypot(xx - cx, yy - cy) / 22, 0, 1)[..., None]
    picture = (picture * (1 - a) + np.array(bgr) * a).astype(np.uint8)

packages = {}
packages.update(files_of(package(finder, (1, 3, 256, 256), "image", False, ["heat", "offset", "presence"]), "finder.mlpackage"))
packages.update(files_of(package(whole, (1, 3, 312, 224), "image", False, ["embedding"]), "embedder.mlpackage"))
packages.update(files_of(package(strip, (1, 1, 64, 320), "strip", True, ["embedding"]), "strip.mlpackage"))
for m in (finder, whole, strip):
    quantize(m)


# --- FORMAT.md, line by line ---
def chw(bgr):
    return torch.from_numpy(cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)).permute(2, 0, 1)[None].float()


@torch.no_grad()
def find(photo):
    h, w = photo.shape[:2]
    s = 256 / max(h, w)
    rw, rh = max(1, round(w * s)), max(1, round(h * s))
    px, py = (256 - rw) // 2, (256 - rh) // 2
    square = np.zeros((256, 256, 3), np.uint8)
    square[py:py + rh, px:px + rw] = cv2.resize(photo, (rw, rh), interpolation=cv2.INTER_AREA)
    heat, off, presence = (t[0].numpy() for t in finder(chw(square)))
    corners = []
    for k in range(4):
        iy, ix = divmod(int(heat[k].argmax()), 64)
        corners.append([((ix + off[2 * k, iy, ix] + 0.5) * 4 - px) / s, ((iy + off[2 * k + 1, iy, ix] + 0.5) * 4 - py) / s])
    return np.float32(corners), float(1 / (1 + np.exp(-presence)))


@torch.no_grad()
def codes_of(crop):
    e = whole(chw(cv2.resize(crop, (224, 312), interpolation=cv2.INTER_AREA)))[0]
    gray = cv2.resize(cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY), (320, 446), interpolation=cv2.INTER_AREA)
    windows = []
    for line, band in ((0, gray[:112]), (48, gray[-112:])):
        padded = np.pad(band, ((16, 16), (0, 0)), mode="edge")
        for shift in (-12, 0, 12):
            start = int(np.clip(line + shift + 16, 0, 80))
            windows.append(padded[start:start + 64])
    return e, strip(torch.from_numpy(np.stack(windows))[:, None].float())


corners, presence = find(picture)
straight = cv2.warpPerspective(picture, cv2.getPerspectiveTransform(
    corners, np.float32([[0, 0], [659, 0], [659, 919], [0, 919]])), (660, 920), flags=cv2.INTER_LINEAR)
e, strips = codes_of(straight)

# --- the card codes: this card in row 7, made-up ones around it ---
art_e, art_s = codes_of(art)
tables = []
for mine in (art_e, art_s[1], art_s[4]):
    t = mine[None] * 0.5 + torch.from_numpy(rng.randn(CARDS, D).astype(np.float32)) * 0.08
    t[7] = mine
    tables.append(F.normalize(t, dim=1))
ids = [f"toy-{i}" for i in range(CARDS)]
scales = [t.abs().amax(1) / 127 for t in tables]
rows = [(t / s[:, None]).round().clamp(-127, 127) for t, s in zip(tables, scales)]
id_bytes = "\n".join(ids).encode()
body = b"".join(r.to(torch.int8).numpy().tobytes() for r in rows) + b"".join(s.numpy().astype("<f4").tobytes() for s in scales)
codes = b"TINC" + struct.pack("<IIIII", 1, CARDS, D, 32 + len(body), len(id_bytes)) + b"\0" * 8 + body + id_bytes
g, n, m = (r * s[:, None] for r, s in zip(rows, scales))
scores = g @ e + 0.4 * ((n @ strips[:3].T).amax(1) + (m @ strips[3:].T).amax(1))

top = scores.argsort(descending=True)[:4].tolist()
png = cv2.imencode(".png", picture, [cv2.IMWRITE_PNG_COMPRESSION, 9])[1].tobytes()
check = {"picture": "picture.png", "corners": corners.round(3).tolist(),
         "answers": [{"id": ids[i], "score": round(float(scores[i]), 5)} for i in top]}
files = {**packages, "codes.bin": codes, "check/picture.png": png, "check/check.json": json.dumps(check).encode()}
with open(OUT, "w") as f:
    json.dump({"files": {k: base64.b64encode(v).decode() for k, v in sorted(files.items())},
               "presence": round(presence, 5), "scores": [round(float(s), 5) for s in scores]}, f, indent=0)
print("corner error px", np.linalg.norm(corners - truth, axis=1).round(1), "presence", round(presence, 4))
print("top", [(ids[i], round(float(scores[i]), 3)) for i in top], "KB", os.path.getsize(OUT) // 1024,
      {k: len(v) for k, v in files.items()})
cv2.imwrite("/tmp/toy_picture.png", picture); cv2.imwrite("/tmp/toy_straight.png", straight)
