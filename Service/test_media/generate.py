"""Generate the integration-test fixtures locally, without any recorded media."""

from array import array
from fractions import Fraction
import math
from pathlib import Path

import av
from PIL import Image

HERE = Path(__file__).resolve().parent


def avatar():
    # A valid 256 px square, split into four colours to expose crop/rotation errors.
    image = Image.new("RGB", (256, 256))
    for i, color in enumerate(("#36255c", "#fff8db", "#f5d53b", "#8c6cd8")):
        x, y = i % 2 * 128, i // 2 * 128
        image.paste(color, (x, y, x + 128, y + 128))
    image.save(HERE / "avatar.jpg", quality=85)


def clip():
    # Two seconds of H.264 video with a distinct luma value in each frame.
    with av.open(str(HERE / "coast.mp4"), "w") as output:
        stream = output.add_stream("libx264", rate=12)
        stream.width, stream.height, stream.pix_fmt = 320, 180, "yuv420p"
        for i in range(24):
            frame = av.VideoFrame(stream.width, stream.height, "yuv420p")
            for plane, value in zip(frame.planes, (52 + i * 6, 128, 128)):
                plane.update(bytes([value]) * plane.buffer_size)
            output.mux(stream.encode(frame))
        output.mux(stream.encode())


def tone():
    rate = 16000
    with av.open(str(HERE / "tone.m4a"), "w", format="mp4") as output:
        stream = output.add_stream("aac", rate=rate)
        stream.layout = "mono"
        for i in range(8):
            frame = av.AudioFrame(format="s16", layout="mono", samples=1024)
            frame.pts = i * frame.samples
            frame.sample_rate, frame.time_base = rate, Fraction(1, rate)
            signal = array("h", (int(900 * math.sin(2 * math.pi * 440 * (n + frame.pts) / rate))
                                 for n in range(frame.samples)))
            frame.planes[0].update(signal.tobytes())
            output.mux(stream.encode(frame))
        output.mux(stream.encode())


if __name__ == "__main__":
    avatar()
    clip()
    tone()
