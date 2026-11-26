#!/usr/bin/python3
"""Build and install Venus with freshly issued Xcode provisioning profiles."""

import argparse
from datetime import datetime, timedelta, timezone
import fcntl
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from xml.etree import ElementTree


def choose_iphone():
    with TemporaryDirectory() as work:
        report = Path(work) / "devices.json"
        subprocess.run(
            ["xcrun", "devicectl", "list", "devices", "--quiet", "--json-output", report],
            check=True,
        )
        devices = json.loads(report.read_text())["result"]["devices"]

    iphones = [
        device for device in devices
        if device["hardwareProperties"].get("deviceType") == "iPhone"
        and device["hardwareProperties"].get("reality") == "physical"
        and device["connectionProperties"].get("pairingState") == "paired"
        and device["connectionProperties"].get("tunnelState") in {"connected", "connecting"}
    ]
    if not iphones:
        sys.exit("未找到已连接的 iPhone。请连接并解锁 iPhone，再确认已信任此 Mac。")
    if len(iphones) == 1:
        return iphones[0]

    for index, device in enumerate(iphones, start=1):
        print(f"{index}. {device['deviceProperties']['name']}")
    choice = input("输入要安装 Venus 的 iPhone 编号：").strip()
    if not choice.isdecimal() or not 1 <= int(choice) <= len(iphones):
        sys.exit("iPhone 编号无效。")
    return iphones[int(choice) - 1]


def read_profile(path):
    result = subprocess.run(
        ["/usr/bin/security", "cms", "-D", "-i", path], capture_output=True
    )
    return None if result.returncode else plistlib.loads(result.stdout)


def move_cached_profiles(team, app_id, backup_folder, moved):
    bundle_ids = {app_id, f"{app_id}.AudioShare", f"{app_id}.RecordingActivity", f"{app_id}.watchkitapp"}
    profile_folders = (
        Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
        Path.home() / "Library/MobileDevice/Provisioning Profiles",
    )
    for folder in profile_folders:
        for path in folder.glob("*.mobileprovision"):
            profile = read_profile(path)
            if not profile or team not in profile.get("TeamIdentifier", []):
                continue
            identifier = profile.get("Entitlements", {}).get("application-identifier", "")
            if identifier.partition(".")[2] not in bundle_ids:
                continue

            backup = backup_folder / folder.parent.name / path.name
            backup.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(path, backup)
            moved.append((path, backup, profile["UUID"]))


def verify_profiles(app, started, moved):
    previous_ids = {identifier for _, _, identifier in moved}
    for bundle in [app, *sorted(app.glob("Watch/*.app")), *sorted(app.rglob("*.appex"))]:
        profile = read_profile(bundle / "embedded.mobileprovision")
        if not profile:
            raise RuntimeError(f"无法验证 {bundle.name} 的签名描述文件。")
        issued = profile["CreationDate"].replace(tzinfo=timezone.utc)
        expires = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
        if profile["UUID"] in previous_ids or issued < started - timedelta(minutes=1):
            raise RuntimeError(f"Apple 未给 {bundle.name} 签发新描述文件，请稍后重试。")
        print(f"{bundle.name} 的新签名到期时间为 {expires.astimezone():%Y-%m-%d %H:%M %Z}", flush=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)


def build_app(command, root):
    missing_profile = False
    with subprocess.Popen(
        [*command, "clean", "build"], cwd=root, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, errors="replace",
    ) as build:
        for line in build.stdout:
            print(line, end="", flush=True)
            if line.startswith("error: Build input file cannot be found:") and ".mobileprovision" in line:
                missing_profile = True
        result = build.wait()
    if result and missing_profile:
        # Xcode can replace a profile after the first build has selected its path.
        print("Xcode 已更新描述文件，使用新缓存再构建一次。", flush=True)
        subprocess.run([*command, "build"], cwd=root, check=True)
    elif result:
        raise subprocess.CalledProcessError(result, build.args)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="Verify a signed build without installing on an iPhone.")
    args = parser.parse_args()
    device = None if args.build_only else choose_iphone()
    destination = "generic/platform=iOS"
    if device:
        device_id = device["hardwareProperties"]["udid"]
        destination = f"id={device_id}"
        print(f"准备在 {device['deviceProperties']['name']} 上覆盖安装 Venus。", flush=True)

    root = Path(__file__).resolve().parents[1]
    project = root / "VenusTools.xcodeproj"
    scheme = ElementTree.parse(project / "xcshareddata/xcschemes/VenusTools.xcscheme")
    configuration = scheme.find("LaunchAction").attrib["buildConfiguration"]
    build_folder = root / ".build"
    build_folder.mkdir(exist_ok=True)
    command = [
        "xcodebuild", "-project", project, "-scheme", "VenusTools", "-configuration", configuration,
        "-destination", destination, "-derivedDataPath", build_folder / "VenusDeviceInstall",
    ]
    with (build_folder / "venus-install.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("另一个 Venus 安装流程正在运行。")

        output = subprocess.check_output([*command, "-showBuildSettings", "-json"], cwd=root)
        settings = next(entry["buildSettings"] for entry in json.loads(output) if entry["target"] == "VenusTools")
        if settings.get("CODE_SIGN_STYLE") != "Automatic" or not settings.get("DEVELOPMENT_TEAM"):
            sys.exit("请在 Xcode 的 Signing & Capabilities 中启用自动签名并选择签名团队。")

        app = Path(settings["TARGET_BUILD_DIR"]) / settings["FULL_PRODUCT_NAME"]
        moved = []
        started = datetime.now(timezone.utc)
        signing_options = ["-allowProvisioningUpdates"]
        if device:
            signing_options.append("-allowProvisioningDeviceRegistration")
        try:
            move_cached_profiles(
                settings["DEVELOPMENT_TEAM"], settings["PRODUCT_BUNDLE_IDENTIFIER"],
                build_folder / "venus-provisioning-backups", moved,
            )
            build_app([*command, *signing_options], root)
            verify_profiles(app, started, moved)
        except (Exception, KeyboardInterrupt):
            for path, backup, _ in moved:
                if not path.exists():
                    shutil.copy2(backup, path)
            raise

        if device:
            subprocess.run(["xcrun", "devicectl", "device", "install", "app", "--device", device_id, app], check=True)
            print("Venus 已覆盖安装。")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
