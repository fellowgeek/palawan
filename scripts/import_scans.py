"""Rebuild the bundled Poly Haven CC0 maps with Python 3 and FFmpeg."""
from array import array
from concurrent.futures import ThreadPoolExecutor
from hashlib import md5
from math import frexp, ldexp, pi
from pathlib import Path
import shutil
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
MATERIALS = ROOT / "Sources/CoastRenderer/Materials"
HEIGHTS = ROOT / "Sources/CoastCore/Resources"
BASE = "https://dl.polyhaven.org/file/ph-assets/"
SOURCES = [
    ("CliffColor.jpg", "Textures/jpg/2k/aerial_rocks_02/aerial_rocks_02_diff_2k.jpg", "f493fa9b31911f8a30ecd1d41cbc6f3d"),
    ("CliffNormal.jpg", "Textures/jpg/2k/aerial_rocks_02/aerial_rocks_02_nor_gl_2k.jpg", "7c405cfd3308a2672c99b44e102c328e"),
    ("CliffARM.jpg", "Textures/jpg/1k/aerial_rocks_02/aerial_rocks_02_arm_1k.jpg", "22ed967ce76d332166ae3abb1cabb465"),
    ("height.jpg", "Textures/jpg/1k/aerial_rocks_02/aerial_rocks_02_disp_1k.jpg", "15879b7681e87fbab663b28ae6a1a934"),
    ("JointColor.jpg", "Textures/jpg/2k/marble_cliff_01/marble_cliff_01_diff_2k.jpg", "d280c84d1623875c2fb5f269d9e85d26"),
    ("joint-normal.jpg", "Textures/jpg/2k/marble_cliff_01/marble_cliff_01_nor_gl_2k.jpg", "d0dff0d1d8965df58312f0ca564a4c37"),
    ("joint-height.jpg", "Textures/jpg/2k/marble_cliff_01/marble_cliff_01_disp_2k.jpg", "8c3ab0274b2a2ff293f8dfaacb1659c9"),
    ("ShoreColor.jpg", "Textures/jpg/2k/rock_3/rock_3_diff_2k.jpg", "634318bbac171f66dd76493a52f4bb14"),
    ("ShoreNormal.jpg", "Textures/jpg/2k/rock_3/rock_3_nor_gl_2k.jpg", "e29e16f0e2c893e816597355cb727d33"),
    ("SandColor.jpg", "Textures/jpg/2k/coast_sand_03/coast_sand_03_diff_2k.jpg", "9515eccb1cc53cb07615012076e0e5b2"),
    ("SandNormal.jpg", "Textures/jpg/2k/coast_sand_03/coast_sand_03_nor_gl_2k.jpg", "db16a7a0ea5fe5a346f7b51422720bd6"),
    ("sky.hdr", "HDRIs/hdr/4k/kloofendal_48d_partly_cloudy_puresky_4k.hdr", "816340c969d2e60d659051d13ac3c4dc"),
]


def import_sky(source, destination):
    width, height = 4096, 1024
    pixels = array("f")
    pixels.frombytes(subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(source), "-vf", f"crop={width}:{height}:0:0",
        "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "gbrpf32le", "-",
    ]))
    if sys.byteorder != "little":
        pixels.byteswap()
    count = width * height
    assert len(pixels) == 3 * count
    green, blue, red = pixels[:count], pixels[count:count * 2], pixels[count * 2:]
    luma = array("f", (0.2126 * r + 0.7152 * g + 0.0722 * b for r, g, b in zip(red, green, blue)))
    solar = max(range(count), key=luma.__getitem__)
    sun_u = ((solar % width) + 0.5) / width
    sun_altitude = (1 - ((solar // width) + 0.5) / height) * pi / 2
    # Expose the sky at a fixed luminance percentile, keeping the bright cloud range above white.
    sample = sorted(luma[::79])
    exposure = 0.47 / sample[len(sample) // 2]
    # RGB9E5 stores linear HDR radiance in one filterable 32-bit texel.
    out = bytearray(struct.pack("<4sIIff", b"PSK9", width, height, sun_u, sun_altitude))
    for r, g, b in zip(red, green, blue):
        rgb = [max(0, min(96, c * exposure)) for c in (r, g, b)]
        peak = max(rgb)
        exponent = max(-15, frexp(peak)[1])
        scale = ldexp(1.0, 9 - exponent)
        if int(peak * scale + 0.5) == 512:
            exponent += 1
            scale *= 0.5
        red9, green9, blue9 = (int(c * scale + 0.5) for c in rgb)
        out.extend(struct.pack("<I", ((exponent + 15) << 27) | (blue9 << 18) | (green9 << 9) | red9))
    destination.write_bytes(out)
    print(f"Daylight hemisphere {width} × {height}, solar altitude {sun_altitude * 180/pi:.2f}°")


def main():
    with TemporaryDirectory() as temporary:
        staging = Path(temporary)

        def download(spec):
            name, path, checksum = spec
            request = Request(BASE + path, headers={"User-Agent": "Palawan wallpaper asset importer/1"})
            with urlopen(request, timeout=75) as response:
                content = response.read()
            if md5(content).hexdigest() != checksum:
                raise ValueError(f"Published source checksum differs for {name}")
            (staging / name).write_bytes(content)

        with ThreadPoolExecutor(max_workers=4) as workers:
            list(workers.map(download, SOURCES))
        for source, destination, side in [("height.jpg", "CliffHeight.r8", 256), ("joint-height.jpg", "JointHeight.r8", 64)]:
            subprocess.run([
                "ffmpeg", "-v", "error", "-i", str(staging / source), "-vf", f"scale={side}:{side}:flags=area",
                "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "gray", str(staging / destination),
            ], check=True)
        def channel(name, fmt):
            return subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(staging / name), "-frames:v", "1",
                                            "-f", "rawvideo", "-pix_fmt", fmt, "-"])
        packed = bytearray(channel("joint-normal.jpg", "rgb24"))
        packed[2::3] = channel("joint-height.jpg", "gray")
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-s", "2048x2048", "-pix_fmt", "rgb24",
                        "-i", "-", "-frames:v", "1", str(staging / "JointDetail.png")], input=packed, check=True)
        import_sky(staging / "sky.hdr", staging / "Daylight.sky")
        MATERIALS.mkdir(parents=True, exist_ok=True)
        HEIGHTS.mkdir(parents=True, exist_ok=True)
        for name, _, _ in SOURCES:
            if name[0].isupper():
                shutil.copyfile(staging / name, MATERIALS / name)
        for name in ("Daylight.sky", "JointDetail.png"):
            shutil.copyfile(staging / name, MATERIALS / name)
        for name in ("CliffHeight.r8", "JointHeight.r8"):
            shutil.copyfile(staging / name, HEIGHTS / name)


if __name__ == "__main__":
    main()
