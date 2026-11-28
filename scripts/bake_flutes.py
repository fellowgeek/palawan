"""Bake the authored carbonate height tile into matching Metal and CPU samples."""
from math import sqrt
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts/assets/KarstFlutes.png"
SIDE, OVERLAP = 768, 64
METRES, RELIEF = 7.2, 1.03


def main():
    source = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(SOURCE), "-frames:v", "1",
        "-f", "rawvideo", "-pix_fmt", "gray", "-",
    ])
    stride = SIDE + OVERLAP
    assert len(source) == stride * stride
    height = bytearray(SIDE * SIDE)
    # Join the surplus right and bottom edges to the start of each period.
    def weight(i):
        t = min(1, i / OVERLAP)
        return t*t*(3-2*t)

    for y in range(SIDE):
        for x in range(SIDE):
            i = y*stride + x
            lx = SIDE if x < OVERLAP else 0
            ly = SIDE*stride if y < OVERLAP else 0
            wx, wy = weight(x), weight(y)
            top = wx*source[i] + (1-wx)*source[i+lx]
            bottom = wx*source[i+ly] + (1-wx)*source[i+ly+lx]
            height[y*SIDE+x] = round(wy*top + (1-wy)*bottom)

    # Store signed unit-normal XY and elevation in RGB. Positive green points up the wall.
    radius = 3
    scale = RELIEF * SIDE / (255 * 2 * radius * METRES)
    detail = bytearray()
    for y in range(SIDE):
        for x in range(SIDE):
            gx = scale * (height[y*SIDE+(x-radius) % SIDE] - height[y*SIDE+(x+radius) % SIDE])
            gy = scale * (height[((y+radius) % SIDE)*SIDE+x] - height[((y-radius) % SIDE)*SIDE+x])
            length = sqrt(1 + gx*gx + gy*gy)
            detail.extend((round(127.5*(1+gx/length)), round(127.5*(1+gy/length)), height[y*SIDE+x]))
    subprocess.run([
        "ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-s", f"{SIDE}x{SIDE}", "-pix_fmt", "rgb24",
        "-i", "-", "-frames:v", "1", str(ROOT / "Sources/CoastRenderer/Materials/FluteDetail.png"),
    ], input=detail, check=True)
    coarse = bytearray()
    step = SIDE // 64
    for y in range(0, SIDE, step):
        for x in range(0, SIDE, step):
            total = sum(sum(height[j*SIDE+x:j*SIDE+x+step]) for j in range(y,y+step))
            coarse.append(round(total / (step*step)))
    (ROOT / "Sources/CoastCore/Resources/FluteHeight.r8").write_bytes(coarse)


if __name__ == "__main__":
    main()
