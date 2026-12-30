#!/usr/bin/python3
"""Publish, install or renew a signed Venus build for a paired iPhone."""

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
import zipfile


PROFILE_LIFETIME = timedelta(days=7)


def choose_iphone(device_id=None):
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
    if device_id:
        iphones = [d for d in iphones if d["hardwareProperties"]["udid"] == device_id]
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


def move_cached_profiles(team, bundle_ids, backup_folder, moved):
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


def verify_profiles(app, bundle_ids, started, moved, device_id, team):
    previous_ids = {identifier for _, _, identifier in moved}
    verified = set()
    expirations = []
    for bundle in [app, *sorted(app.glob("Watch/*.app")), *sorted(app.rglob("*.appex"))]:
        profile = read_profile(bundle / "embedded.mobileprovision")
        if not profile:
            raise RuntimeError(f"无法验证 {bundle.name} 的签名描述文件。")
        bundle_id = plistlib.loads((bundle / "Info.plist").read_bytes())["CFBundleIdentifier"]
        identifier = profile["Entitlements"]["application-identifier"].partition(".")[2]
        if (identifier != bundle_id or team not in profile.get("TeamIdentifier", []) or
                (device_id and device_id not in profile.get("ProvisionedDevices", []))):
            raise RuntimeError(f"{bundle.name} 的描述文件与应用或目标设备不匹配。")
        issued = profile["CreationDate"].replace(tzinfo=timezone.utc)
        expires = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
        if started is not None and (profile["UUID"] in previous_ids or issued < started - timedelta(minutes=1)):
            raise RuntimeError(f"Apple 未给 {bundle.name} 签发新描述文件，请稍后重试。")
        # Apple counts the seven days from issuance, including the build and installation time.
        if expires - issued < PROFILE_LIFETIME or expires <= datetime.now(timezone.utc):
            raise RuntimeError(f"{bundle.name} 的新描述文件有效期不足七天或已过期。")
        verified.add(bundle_id)
        expirations.append(expires)
    if verified != bundle_ids:
        raise RuntimeError("签名检查未覆盖 Venus 主程序、手表应用和两个扩展。")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    print(f"所有组件签名已验证，最早到期时间为 {min(expirations).astimezone():%Y-%m-%d %H:%M %Z}。", flush=True)
    return min(expirations)


def package_app(app, output):
    """Publish the full signed bundle, including both extensions and Watch."""
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output.parent) as work:
        payload = Path(work) / "Payload"
        payload.mkdir()
        subprocess.run(["/usr/bin/ditto", app, payload / app.name], check=True)
        archive = Path(work) / "package.ipa"
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", payload, archive], check=True)
        archive.replace(output)
    version = plistlib.loads((app / "VenusBuildVersion.plist").read_bytes())["Version"]
    print("VENUS_VERSION=" + version, flush=True)


def unpack_app(ipa, work, app_name, expected_version):
    with zipfile.ZipFile(ipa) as archive:
        for entry in archive.infolist():
            path = Path(entry.filename)
            if path.is_absolute() or ".." in path.parts or path.parts[0] != "Payload":
                raise RuntimeError("安装包路径异常。")
            if (entry.external_attr >> 16) & 0o170000 == 0o120000:
                raise RuntimeError("安装包含有符号链接。")
    subprocess.run(["/usr/bin/ditto", "-x", "-k", ipa, work], check=True)
    app = work / "Payload" / app_name
    version = plistlib.loads((app / "VenusBuildVersion.plist").read_bytes())["Version"]
    if version != expected_version:
        raise RuntimeError("安装包版本与请求不一致。")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    return app


def resign_app(app, signing_template, work):
    # Xcode issues profiles for the selected phone. Apply only its signing material,
    # keeping the requested package's executable and build stamp.
    identities = subprocess.check_output(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True)
    certificate = work / "certificate"
    subprocess.run(["/usr/bin/codesign", "-d", "--extract-certificates=" + str(certificate), signing_template], check=True)
    import hashlib
    identity = hashlib.sha1((work / "certificate0").read_bytes()).hexdigest().upper()
    if identity not in identities:
        raise RuntimeError("缺少本机 Xcode 签名身份。")
    bundles = [*app.rglob("*.appex"), *app.glob("Watch/*.app"), app]
    for bundle in bundles:
        reference = signing_template / bundle.relative_to(app)
        signed = subprocess.check_output(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", reference])
        old = subprocess.check_output(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", bundle])
        if plistlib.loads(old) != plistlib.loads(signed):
            raise RuntimeError(f"{bundle.name} 的签名权限与当前项目不一致。")
        entitlements = work / "entitlements.plist"
        entitlements.write_bytes(signed)
        shutil.copyfile(reference / "embedded.mobileprovision", bundle / "embedded.mobileprovision")
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--entitlements", entitlements,
                        "--timestamp=none", bundle], check=True)


def install_app(device_id, app, app_id):
    subprocess.run(["xcrun", "devicectl", "device", "install", "app", "--timeout", "360",
                    "--device", device_id, app], check=True)
    print("Venus 已覆盖安装。", flush=True)
    # Only the app can write its task database. If iOS defers launch, its next
    # foreground activation performs the same idempotent reminder update.
    launch = subprocess.run(["xcrun", "devicectl", "device", "process", "launch", "--timeout", "30",
                             "--device", device_id, app_id], capture_output=True)
    if launch.returncode:
        print("请打开 Venus 完成激活提醒更新。", flush=True)


def build_app(command, root):
    missing_profile = False
    missing_account = False
    missing_username = False
    with subprocess.Popen(
        [*command, "build"], cwd=root, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, errors="replace",
    ) as build:
        for line in build.stdout:
            print(line, end="", flush=True)
            if line.startswith("error: Build input file cannot be found:") and ".mobileprovision" in line:
                missing_profile = True
            if "error: No Accounts:" in line:
                missing_account = True
            if "missing Xcode-Username" in line:
                missing_username = True
        result = build.wait()
    if result and missing_account:
        if missing_username:
            raise RuntimeError("Xcode 命令行申请新签名描述文件失败。钥匙串中的一条账号记录缺少 Xcode-Username。若 Xcode 已登录，请保留当前登录状态。")
        raise RuntimeError("Xcode 命令行暂时无法为项目的签名团队申请新描述文件。请检查该团队的签名状态。")
    if result and missing_profile:
        # Xcode can replace a profile after the first build has selected its path.
        print("Xcode 已更新描述文件，使用新缓存再构建一次。", flush=True)
        subprocess.run([*command, "build"], cwd=root, check=True)
    elif result:
        raise subprocess.CalledProcessError(result, build.args)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="Verify a signed build without installing on an iPhone.")
    parser.add_argument("--personal-team", action="store_true", help="Build without the Sign in with Apple capability for a Personal Team.")
    parser.add_argument("--device-id", help="Target this paired iPhone for signing or installation.")
    parser.add_argument("--publish-to", type=Path, help="Build a signed IPA without installing it.")
    parser.add_argument("--ipa", type=Path, help="Install the selected published IPA.")
    parser.add_argument("--version", help="Expected build stamp for --ipa.")
    parser.add_argument("--renew", action="store_true", help="Require new profiles even if the IPA is still valid.")
    args = parser.parse_args()
    if args.ipa and (not args.device_id or not args.version or args.publish_to):
        parser.error("--ipa requires --device-id and --version.")
    use_generic = (args.build_only or args.publish_to) and not args.device_id
    device = None if use_generic else choose_iphone(args.device_id)
    destination = "generic/platform=iOS"
    device_id = None
    if device:
        device_id = device["hardwareProperties"]["udid"]
        destination = f"id={device_id}"
        operation = "编译安装包" if args.publish_to or args.build_only else "覆盖安装 Venus"
        print(f"准备为 {device['deviceProperties']['name']} {operation}。", flush=True)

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
    if args.personal_team:
        command.append("VENUS_SIGN_IN_WITH_APPLE=NO")
    with (build_folder / "venus-install.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("另一个 Venus 安装流程正在运行。")

        # Keep the last signed build intact until all new profiles have been verified.
        staging = build_folder / "VenusDeviceInstall" / "Staging"
        command.append(f"SYMROOT={staging}")
        output = subprocess.check_output([*command, "-showBuildSettings", "-json"], cwd=root)
        settings = next(entry["buildSettings"] for entry in json.loads(output) if entry["target"] == "VenusTools")
        if settings.get("CODE_SIGN_STYLE") != "Automatic" or not settings.get("DEVELOPMENT_TEAM"):
            sys.exit("请在 Xcode 的 Signing & Capabilities 中启用自动签名并选择签名团队。")

        app = Path(settings["TARGET_BUILD_DIR"]) / settings["FULL_PRODUCT_NAME"]
        app_id = settings["PRODUCT_BUNDLE_IDENTIFIER"]
        team = settings["DEVELOPMENT_TEAM"]
        bundle_ids = {app_id, f"{app_id}.AudioShare", f"{app_id}.RecordingActivity", f"{app_id}.watchkitapp"}
        if args.publish_to:
            # Publication can reuse valid profiles. Only an actual install requires fresh ones.
            build_app([*command, "-allowProvisioningUpdates"], root)
            verify_profiles(app, bundle_ids, None, [], device_id, team)
            package_app(app, args.publish_to)
            return

        if args.ipa and not args.renew:
            # A valid device-specific IPA can be installed even when the checkout has
            # changed or Xcode is offline. Never silently reuse a nearly expired profile.
            with TemporaryDirectory(dir=build_folder) as temporary:
                selected = unpack_app(args.ipa, Path(temporary), app.name, args.version)
                try:
                    expiration = verify_profiles(selected, bundle_ids, None, [], device_id, team)
                except RuntimeError:
                    expiration = None
                if expiration and expiration > datetime.now(timezone.utc) + timedelta(days=1):
                    if not args.build_only:
                        install_app(device_id, selected, app_id)
                    return
        moved = []
        started = datetime.now(timezone.utc)
        signing_options = ["-allowProvisioningUpdates"]
        if device:
            signing_options.append("-allowProvisioningDeviceRegistration")
        try:
            move_cached_profiles(
                team, bundle_ids,
                build_folder / "venus-provisioning-backups", moved,
            )
            build_app([*command, *signing_options], root)
            verify_profiles(app, bundle_ids, started, moved, device_id, team)
        except (Exception, KeyboardInterrupt):
            for path, backup, _ in moved:
                if not path.exists():
                    shutil.copy2(backup, path)
            raise

        if args.ipa:
            with TemporaryDirectory(dir=build_folder) as temporary:
                work = Path(temporary)
                selected = unpack_app(args.ipa, work, app.name, args.version)
                resign_app(selected, app, work)
                verify_profiles(selected, bundle_ids, started, moved, device_id, team)
                if not args.build_only:
                    install_app(device_id, selected, app_id)
        elif device and not args.build_only:
            install_app(device_id, app, app_id)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
