"""Regenerate the inline badge and the larger support sheet assets from PawlyGramSupporter.tgs.

Run with rlottie-python==1.3.8, Pillow==10.2.0 and FFmpeg. No rendering tools are
needed to build or run the iOS app.
"""
from pathlib import Path
import gzip
import json
import subprocess

from PIL import Image
from rlottie_python import LottieAnimation


def render(animation, output, name, size, stride, columns=10, padding=0):
    count = 180 // stride
    span = size + padding * 2
    assert count % columns == 0
    sheet = Image.new("RGBA", (span * columns, span * (count // columns)))
    for index in range(count):
        # Start and settle at the neutral pose instead of the tongue-out loop point.
        phase = (114 + index * stride) % 180
        frame = animation.render_pillow_frame(frame_num=phase, width=size, height=size)
        # rlottie supplies premultiplied RGBA. PNG stores straight alpha.
        frame = Image.frombytes("RGBa", frame.size, frame.tobytes()).convert("RGBA")
        box = frame.getbbox()
        assert box and min(box[2] - box[0], box[3] - box[1]) >= size * 0.45, index
        sheet.paste(frame, (index % columns * span + padding, index // columns * span + padding))
    sheet.save(output / f"{name}Frames.png", optimize=True)
    # Match the TGS anchor at frame 114. Only transparent margins are trimmed.
    # Both posters use the same original artwork as the iOS app icon.
    source = Path(__file__).resolve().parents[3] / "Telegram/Telegram-iOS/Telegram.icon/Assets/Pawly.png"
    offset = round(13 * size / 176)
    layout = (f"scale={size}:{size}:flags=lanczos,format=rgba,"
              f"crop={size}:{size-offset}:0:0,pad={size}:{size}:0:{offset}:color=black@0")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(source), "-vf", layout,
                    "-frames:v", "1", str(output / f"{name}.png")], check=True)


def main():
    output = Path(__file__).resolve().parents[3] / "submodules/TelegramUI/Resources/Animations"
    source = output / "PawlyGramSupporter.tgs"
    clip = json.loads(gzip.decompress(source.read_bytes()))
    assert clip["fr"] == 60 and clip["op"] - clip["ip"] == 180
    animation = LottieAnimation.from_tgs(str(source))
    render(animation, output, "PawlyGramSupporter", 72, 2)
    # One atlas at the original 60 fps. Pad cells so filtering at fractional
    # display scales cannot sample pixels from the adjacent frame.
    render(animation, output, "PawlyGramSupportHero", 176, 1, columns=15, padding=2)


if __name__ == "__main__":
    main()
