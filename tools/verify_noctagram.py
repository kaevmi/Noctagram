"""Verify the Noctagram archive and its ARM64 executables for the intended Apple platform."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import zipfile


def require(condition, description):
    if not condition:
        raise SystemExit(f"Noctagram check failed for {description}")


def check_executable(archive, name, platform):
    # Both Apple Silicon simulators and iPhones use arm64. Check LC_BUILD_VERSION too.
    with tempfile.TemporaryDirectory() as directory:
        binary = Path(directory) / "binary"
        with archive.open(name) as src, binary.open("wb") as dst:
            shutil.copyfileobj(src, dst)
        archs = subprocess.check_output(["xcrun", "lipo", "-archs", binary], text=True)
        require(archs.split() == ["arm64"], f"{name} architecture")
        metadata = subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
        platforms = [line.split()[1] for line in metadata.splitlines() if line.strip().startswith("platform ")]
        require(platforms == [platform], f"{name} platform")


def verify(archive, build, bundle, target="simulator"):
    device = target == "device"
    platform = "IOS" if device else "IOSSIMULATOR"
    root = "Payload/Swiftgram.app/"
    info = plistlib.loads(archive.read(root + "Info.plist"))
    expected = {
        "CFBundleDisplayName": "Noctagram",
        "CFBundleName": "Noctagram",
        "CFBundleIdentifier": bundle,
        "CFBundleVersion": build,
        "CFBundleShortVersionString": json.loads(Path("versions.json").read_text())["app"],
        "NoctagramVersion": "0.2.0 Alpha",
        "CFBundleSupportedPlatforms": ["iPhoneOS" if device else "iPhoneSimulator"],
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
    binaries = [root + info["CFBundleExecutable"]]
    for name in archive.namelist():
        if name.startswith(root + "Frameworks/") and name.endswith(".framework/Info.plist"):
            framework = plistlib.loads(archive.read(name))
            binaries.append(name.removesuffix("Info.plist") + framework["CFBundleExecutable"])
        if name.startswith(root + "PlugIns/") and name.endswith(".appex/Info.plist"):
            extension = plistlib.loads(archive.read(name))
            binaries.append(name.removesuffix("Info.plist") + extension["CFBundleExecutable"])
            require(extension["CFBundleIdentifier"].startswith(bundle + "."), name)
        if name.endswith("/SGLocalizable.strings"):
            data = archive.read(name)
            text = str(plistlib.loads(data)) if data.startswith(b"bplist") else data.decode("utf-8")
            require("swiftgram.app" not in text.lower() and "paywall." not in text.lower(), name)
    for binary in binaries:
        check_executable(archive, binary, platform)
    print(f"Verified {len(binaries)} arm64 executables for {platform}.")
    if device and root + "embedded.mobileprovision" not in archive.namelist():
        print("No embedded profile. Signing required before installation.")
    print(f"Noctagram {info['NoctagramVersion']} · Telegram {info['CFBundleShortVersionString']} · {target} build {build} OK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True)
    parser.add_argument("--bundle", required=True)
    parser.add_argument("--target", choices=["simulator", "device"], default="simulator")
    parser.add_argument("--ipa", default="bazel-bin/Telegram/Swiftgram.ipa")
    args = parser.parse_args()
    with zipfile.ZipFile(args.ipa) as archive:
        verify(archive, args.build, args.bundle, args.target)
