"""Regenerate the small static badge and the one-shot animation from PawlyGramSupporter.tgs.

Run with rlottie-python==1.3.8 and Pillow==10.2.0. No rendering tools are
needed to build or run the iOS app.
"""
from pathlib import Path
import gzip
import json

from PIL import Image
from rlottie_python import LottieAnimation


def main():
    output = Path(__file__).resolve().parents[3] / "submodules/TelegramUI/Resources/Animations"
    source = output / "PawlyGramSupporter.tgs"
    clip = json.loads(gzip.decompress(source.read_bytes()))
    assert clip["fr"] == 60 and clip["op"] - clip["ip"] == 180
    animation = LottieAnimation.from_tgs(str(source))
    size = 72
    sheet = Image.new("RGBA", (size * 10, size * 9))
    for index in range(90):
        frame = animation.render_pillow_frame(frame_num=index * 2, width=size, height=size)
        # rlottie supplies premultiplied RGBA. PNG stores straight alpha.
        frame = Image.frombytes("RGBa", frame.size, frame.tobytes()).convert("RGBA")
        assert frame.getbbox(), index
        if index == 0:
            frame.save(output / "PawlyGramSupporter.png", optimize=True)
        sheet.paste(frame, (index % 10 * size, index // 10 * size))
    sheet.save(output / "PawlyGramSupporterFrames.png", optimize=True)


if __name__ == "__main__":
    main()
