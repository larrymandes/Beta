"""Regenerate the inline badge and the larger support sheet assets from PawlyGramSupporter.tgs.

Run with rlottie-python==1.3.8 and Pillow==10.2.0. No rendering tools are
needed to build or run the iOS app.
"""
from pathlib import Path
import gzip
import json

from PIL import Image
from rlottie_python import LottieAnimation


def render(animation, output, name, size, stride):
    count = 180 // stride
    sheet = Image.new("RGBA", (size * 10, size * (count // 10)))
    for index in range(count):
        frame = animation.render_pillow_frame(frame_num=index * stride, width=size, height=size)
        # rlottie supplies premultiplied RGBA. PNG stores straight alpha.
        frame = Image.frombytes("RGBa", frame.size, frame.tobytes()).convert("RGBA")
        box = frame.getbbox()
        assert box and min(box[2] - box[0], box[3] - box[1]) >= size * 0.45, index
        if index == 0:
            frame.save(output / f"{name}.png", optimize=True)
        sheet.paste(frame, (index % 10 * size, index // 10 * size))
    sheet.save(output / f"{name}Frames.png", optimize=True)


def main():
    output = Path(__file__).resolve().parents[3] / "submodules/TelegramUI/Resources/Animations"
    source = output / "PawlyGramSupporter.tgs"
    clip = json.loads(gzip.decompress(source.read_bytes()))
    assert clip["fr"] == 60 and clip["op"] - clip["ip"] == 180
    animation = LottieAnimation.from_tgs(str(source))
    render(animation, output, "PawlyGramSupporter", 72, 2)
    render(animation, output, "PawlyGramSupportHero", 192, 3)


if __name__ == "__main__":
    main()
