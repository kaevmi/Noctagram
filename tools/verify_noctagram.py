"""Check the Bazel simulator archive without extracting or publishing it."""
import argparse
import json
from pathlib import Path
import plistlib
import zipfile


def require(condition, description):
    if not condition:
        raise SystemExit(f"Noctagram check failed for {description}")


def verify(archive, build, bundle):
    root = "Payload/Swiftgram.app/"
    info = plistlib.loads(archive.read(root + "Info.plist"))
    expected = {
        "CFBundleDisplayName": "Noctagram",
        "CFBundleName": "Noctagram",
        "CFBundleIdentifier": bundle,
        "CFBundleVersion": build,
        "CFBundleShortVersionString": json.loads(Path("versions.json").read_text())["app"],
        "NoctagramVersion": "0.1.0 Alpha",
        "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
    }
    for key, value in expected.items():
        require(info.get(key) == value, key)
    icons = info["CFBundleIcons"]
    require(icons["CFBundlePrimaryIcon"].get("CFBundleIconName") == "Noctagram", "primary icon")
    alternates = {"SGDefault", "SGBlack", "SGWhite", "SGNight"}
    require(set(icons["CFBundleAlternateIcons"]) == alternates, "alternate icon names")
    for name in alternates:
        for scale in (2, 3):
            require(archive.getinfo(f"{root}{name}@{scale}x.png").file_size > 0, name)
    require(archive.getinfo(root + "telegram_sphere@2x.png").file_size > 0, "intro logo")
    for name in archive.namelist():
        if name.startswith(root + "PlugIns/") and name.endswith(".appex/Info.plist"):
            extension = plistlib.loads(archive.read(name))
            require(extension["CFBundleIdentifier"].startswith(bundle + "."), name)
        if name.endswith("/SGLocalizable.strings"):
            data = archive.read(name)
            text = str(plistlib.loads(data)) if data.startswith(b"bplist") else data.decode("utf-8")
            require("swiftgram.app" not in text.lower() and "paywall." not in text.lower(), name)
    print(f"Noctagram {info['NoctagramVersion']} · Telegram {info['CFBundleShortVersionString']} · simulator build {build} OK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True)
    parser.add_argument("--bundle", required=True)
    parser.add_argument("--ipa", default="bazel-bin/Telegram/Swiftgram.ipa")
    args = parser.parse_args()
    with zipfile.ZipFile(args.ipa) as archive:
        verify(archive, args.build, args.bundle)
