"""Configure an unsigned PawlyGram IPA on an isolated runner, after Bazel."""

import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import sys
import tempfile
import zipfile


RESOURCE = "PGClient-v1.dat"
TEMPLATE = Path("input/PawlyGram.ipa.in")
OUTPUT = Path("PawlyGram.ipa")


def credentials(api_id, api_hash):
    if not re.fullmatch(r"[1-9][0-9]{0,9}", api_id) or int(api_id) > 2147483647:
        raise ValueError
    if not re.fullmatch(r"[0-9a-fA-F]{32}", api_hash) or api_hash == "0" * 32:
        raise ValueError
    return struct.pack(">I", int(api_id)) + bytes.fromhex(api_hash)


def has_loader(archive, name):
    marker = RESOURCE.split(".")[0].encode("ascii")
    with archive.open(name) as file:
        tail = b""
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            if marker in tail + chunk:
                return True
            tail = chunk[-len(marker):]
    return False


def bundle_resource(archive):
    names = archive.namelist()
    plists = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
    if len(plists) != 1 or len(names) != len(set(names)):
        raise ValueError
    plist = plists[0]
    root = plist.removesuffix("Info.plist")
    info = plistlib.loads(archive.read(plist))
    if info.get("CFBundleIdentifier") != "com.larrymandes.pawlygram":
        raise ValueError
    executable = info["CFBundleExecutable"]
    if not executable or "/" in executable or not archive.getinfo(root + executable).file_size:
        raise ValueError
    # BuildConfig can be statically linked into the app or a framework
    # (notably TelegramUI). Ignore unrelated files, translations and plugins.
    framework = re.compile(re.escape(root) + r"Frameworks/([^/]+)\.framework/\1")
    binaries = [root + executable] + [n for n in names if framework.fullmatch(n)]
    if not any(has_loader(archive, name) for name in binaries):
        raise ValueError
    target = root + RESOURCE
    if any(n.casefold() == target.casefold() for n in names):
        raise ValueError
    return target


def package(template, output, digest, config):
    checksum = hashlib.sha256()
    with template.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            checksum.update(chunk)
    if checksum.hexdigest() != digest:
        raise ValueError
    with zipfile.ZipFile(template) as archive:
        target = bundle_resource(archive)
    if output.exists():
        raise FileExistsError
    # Append only the bundle resource. Never extract, execute or re-sign the
    # downloaded app. Keep permissions, symlinks and existing entries intact.
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        staged = Path(temp) / output.name
        shutil.copyfile(template, staged)
        with zipfile.ZipFile(staged, "a") as archive:
            item = zipfile.ZipInfo(target)
            item.external_attr = 0o100644 << 16
            archive.writestr(item, config)
        with zipfile.ZipFile(staged) as archive:
            if archive.testzip() is not None or archive.read(target) != config:
                raise ValueError
        staged.replace(output)


def main():
    # Keep both the success and failure paths free of values, lengths,
    # prefixes and exception details. No secrets in command-line arguments.
    try:
        config = credentials(os.environ.pop("TELEGRAM_API_ID", ""),
                             os.environ.pop("TELEGRAM_API_HASH", ""))
    except ValueError:
        sys.exit("Set TELEGRAM_API_ID (positive decimal ID) and TELEGRAM_API_HASH "
                 "(32 hex digits) in the pawlygram-ios environment secrets.")
    if sys.argv[1:] == ["--check"]:
        print("Telegram API configuration format checked.")
        return
    if sys.argv[1:] != ["--package"]:
        sys.exit("Expected --check or --package.")
    try:
        package(TEMPLATE, OUTPUT, os.environ["TEMPLATE_SHA256"], config)
    except Exception:
        sys.exit("IPA integrity or packaging check failed. No release produced.")
    print("Release IPA configured and checked.")


if __name__ == "__main__":
    main()
