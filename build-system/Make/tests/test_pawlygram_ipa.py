"""Test packaging with synthetic values and no network or Telegram account."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "build-system/Make"))
import PawlyGramIPA as ipa


class BrandingTests(unittest.TestCase):
    resources = ROOT / "Telegram/Telegram-iOS"

    def check_png(self, path, size, color_type=2):
        data = path.read_bytes()
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n", path)
        self.assertEqual(struct.unpack_from(">IIBB", data, 16), (size, size, 8, color_type), path)

    def test_icon_picker_and_ios_agree(self):
        manifest = (ROOT / "Telegram/BUILD").read_text(encoding="utf-8")
        names = re.search(r"alternate_icon_folders = \[([^\]]*)\]", manifest).group(1)
        alternates = re.findall(r'"([^"]+)"', names)
        self.assertEqual(alternates, ["PawlyLilac", "PawlyMint", "PawlyCoral", "PawlyAmber"])
        delegate = (ROOT / "submodules/TelegramUI/Sources/AppDelegate.swift").read_text(encoding="utf-8")
        picker = delegate.split("getAvailableAlternateIcons: {", 1)[1].split("getAlternateIconName:", 1)[0]
        self.assertEqual(re.findall(r'PresentationAppIcon\(name: "([^"]+)", imageName: "([^"]+)"', picker),
                         [(name, name) for name in ["BlueIcon", *alternates]])
        self.assertIn('imageName: "BlueIcon", isDefault: true', picker)
        self.assertNotIn("isPremium: true", picker)
        for suffix, size in (("@2x", 120), ("@3x", 180)):
            self.check_png(self.resources / f"Resources/Pawly/BlueIcon{suffix}.png", size)
        sizes = {"@2x": 120, "@3x": 180, "Ipad": 76, "Ipad@2x": 152, "LargeIpad@2x": 167}
        for purpose, points in (("Notification", 20), ("Small", 29), ("Spotlight", 40)):
            for scale, suffix in enumerate(("", "@2x", "@3x"), 1):
                sizes[purpose + suffix] = points * scale
        for name in alternates:
            for suffix, size in sizes.items():
                self.check_png(self.resources / f"{name}.alticon/{name}{suffix}.png", size)

    def test_welcome_and_primary_use_pawlygram(self):
        composer = json.loads((self.resources / "Telegram.icon/icon.json").read_text(encoding="utf-8"))
        self.assertEqual([layer["image-name"] for group in composer["groups"] for layer in group["layers"]],
                         ["Pawly.png"])
        self.assertTrue((self.resources / "Telegram.icon/Assets/Pawly.png").is_file())
        self.check_png(self.resources / "Resources/intro/PawlyWelcome.png", 720, color_type=6)
        tour = (self.resources / "en.lproj/Localizable.strings").read_text(encoding="utf-8")
        self.assertIn('"Tour.Title1" = "PawlyGram";', tour)
        intro = (ROOT / "submodules/RMIntro/Sources/platform/ios/RMIntroViewController.m").read_text(encoding="utf-8")
        self.assertIn('set_pawly_texture(setup_texture(@"PawlyWelcome.png", color))', intro)
        self.assertIn('imageNamed:@"PawlyWelcome.png"', intro)
        for text, key in [(tour, '"Tour.Text{}" = "'), (intro, 'tourStrings[@"Tour.Text{}"] = @"')]:
            first = text.split(key.format(1), 1)[1].split('";', 1)[0]
            chats = text.split(key.format(2), 1)[1].split('";', 1)[0]
            self.assertEqual(first.count(r"\n"), 1)
            self.assertIn("Telegram", first)
            self.assertNotIn("API", first)
            self.assertIn("**Telegram API**", chats)
        self.assertNotIn("telegram_plane", intro)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.input = self.work / ipa.TEMPLATE
        self.input.parent.mkdir()
        self.output = self.work / ipa.OUTPUT
        self.root = "Payload/Telegram.app/"
        self.api_id = "16909060"
        self.api_hash = bytes(range(16)).hex()
        self.encoded = bytes([1, 2, 3, 4]) + bytes(range(16))
        self.bundle()

    def bundle(self, identifier="com.larrymandes.pawlygram", marker=True):
        with zipfile.ZipFile(self.input, "w") as archive:
            info = {"CFBundleIdentifier": identifier, "CFBundleExecutable": "Telegram"}
            archive.writestr(self.root + "Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
            entry = zipfile.ZipInfo(self.root + "Telegram")
            entry.external_attr = 0o100755 << 16
            data = b"x" * (1024 * 1024 - 2) + (b"PGClient-v1" if marker else b"old")
            archive.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)
        self.digest = hashlib.sha256(self.input.read_bytes()).hexdigest()

    def invoke(self, mode, expected, **override):
        env = dict(os.environ, TELEGRAM_API_ID=self.api_id, TELEGRAM_API_HASH=self.api_hash,
                   TEMPLATE_SHA256=self.digest)
        env.update(override)
        result = subprocess.run([sys.executable, "-I", "-B", ipa.__file__, mode],
                                cwd=self.work, env=env, capture_output=True, text=True)
        logs = result.stdout + result.stderr
        self.assertNotIn(self.api_id, logs)
        self.assertNotIn(self.api_hash, logs.lower())
        self.assertNotIn("Traceback", logs)
        self.assertEqual(result.returncode == 0, expected, logs)

    def test_build_inputs_have_no_release_credentials(self):
        config = json.loads((ROOT / "build-system/appstore-configuration.json").read_text())
        self.assertTrue(config["api_id"] == "0" and config["api_hash"] == "")
        self.assertEqual(config["bundle_id"], "com.larrymandes.pawlygram")
        loader = (ROOT / "submodules/BuildConfig/Sources/BuildConfig.m").read_text(encoding="utf-8")
        self.assertIn('URLForResource:@"PGClient-v1" withExtension:@"dat"', loader)

    def test_check_does_not_package(self):
        self.invoke("--check", True)
        self.assertFalse(self.output.exists())

    def test_bad_values_are_rejected_without_logging(self):
        for value in ("", "0", "01234", "2147483648", "-25", self.api_id + " ", "１"):
            self.invoke("--check", False, TELEGRAM_API_ID=value)
        for value in ("", "0" * 32, "z" * 32, self.api_hash + "\n", self.api_hash[:-1]):
            self.invoke("--package", False, TELEGRAM_API_HASH=value)
        self.assertFalse(self.output.exists())

    def test_stale_or_wrong_build_rejected(self):
        self.invoke("--package", False, TEMPLATE_SHA256="0" * 64)
        self.bundle(marker=False)
        self.invoke("--package", False)
        self.bundle(identifier="com.example.other")
        self.invoke("--package", False)
        self.assertFalse(self.output.exists())

    def test_add_one_resource_and_keep_executable(self):
        self.invoke("--package", True, TELEGRAM_API_HASH=self.api_hash.upper())
        self.assertEqual(self.digest, hashlib.sha256(self.input.read_bytes()).hexdigest())
        with zipfile.ZipFile(self.input) as before, zipfile.ZipFile(self.output) as after:
            self.assertEqual(after.namelist(), before.namelist() + [self.root + ipa.RESOURCE])
            self.assertEqual(after.read(self.root + ipa.RESOURCE), self.encoded)
            for entry in before.infolist():
                self.assertEqual(after.read(entry.filename), before.read(entry.filename))
                self.assertEqual(after.getinfo(entry.filename).external_attr, entry.external_attr)
        self.invoke("--package", False)
        self.output.replace(self.input)
        self.digest = hashlib.sha256(self.input.read_bytes()).hexdigest()
        self.invoke("--package", False)
        self.assertFalse(self.output.exists())

    def test_build_config_in_ui_framework(self):
        self.bundle(marker=False)
        with zipfile.ZipFile(self.input, "a") as archive:
            archive.writestr(self.root + "Frameworks/TelegramUI.framework/TelegramUI", b"PGClient-v1")
        self.digest = hashlib.sha256(self.input.read_bytes()).hexdigest()
        self.invoke("--package", True)
        with zipfile.ZipFile(self.output) as after:
            self.assertEqual(after.read(self.root + ipa.RESOURCE), self.encoded)

    def test_client_reads_packaged_resource(self):
        self.invoke("--package", True)
        with zipfile.ZipFile(self.output) as archive:
            record = archive.read(self.root + ipa.RESOURCE)
        header = ROOT / "submodules/BuildConfig/Sources/PGClientConfig.h"
        shutil.copyfile(header, self.work / header.name)
        (self.work / "check.c").write_text(r'''
#include "PGClientConfig.h"
#include <stdio.h>
#include <string.h>
int main(void) {
    uint8_t bytes[20];
    char hash[33];
    int32_t id = 0;
    if (fread(bytes, 1, 20, stdin) != 20) return 1;
    if (!PGReadClientConfig(bytes, 20, &id, hash) || id != 16909060) return 2;
    if (strcmp(hash, "000102030405060708090a0b0c0d0e0f") != 0) return 3;
    if (PGReadClientConfig(bytes, 19, &id, hash)) return 4;
    bytes[0] = 128;
    if (PGReadClientConfig(bytes, 20, &id, hash)) return 5;
    memset(bytes, 0, 4);
    if (PGReadClientConfig(bytes, 20, &id, hash)) return 6;
    memset(bytes, 0, 20);
    bytes[3] = 1;
    if (PGReadClientConfig(bytes, 20, &id, hash)) return 7;
    return 0;
}
''', encoding="ascii")
        cc = shutil.which("cc") or shutil.which("gcc")
        self.assertIsNotNone(cc)
        executable = "check.exe" if os.name == "nt" else "check"
        subprocess.run([cc, "-Wall", "-Wextra", "-Werror", "-std=c11", "check.c", "-o", executable],
                       cwd=self.work, check=True)
        subprocess.run([str(self.work / executable)], cwd=self.work, input=record, check=True)


if __name__ == "__main__":
    unittest.main()
