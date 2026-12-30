#!/usr/bin/python3
"""Run the fixed Venus installer in the signed-in Mac user's Xcode session."""
import argparse
import os
from pathlib import Path
import plistlib
import subprocess


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("remote", type=Path)
    args = parser.parse_args()
    remote = args.remote.resolve()
    project = Path(__file__).resolve().parents[1]
    node = remote / "macos/runtime/node/bin/node"
    worker = project / "remote/manager/venus-install-worker.mjs"
    directory = remote / "data/nginx-manager/venus-install"
    if not node.is_file() or not worker.is_file() or not (project / "scripts/install_venus.command").is_file():
        parser.error("缺少 Remote 运行环境或安装脚本。")
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    label = "local.venus.install-worker"
    agent = Path.home() / "Library/LaunchAgents" / (label + ".plist")
    agent.parent.mkdir(parents=True, exist_ok=True)
    domain = f"gui/{os.getuid()}"
    target = domain + "/" + label
    logs = Path.home() / "Library/Logs/VenusRemotes"
    logs.mkdir(parents=True, exist_ok=True)
    configuration = {
        "Label": label,
        "ProgramArguments": [str(node), str(worker), str(directory), str(project)],
        "WorkingDirectory": str(Path.home()),
        "RunAtLoad": True,
        "KeepAlive": True,
        "ThrottleInterval": 30,
        "StandardOutPath": str(logs / "install-worker.log"),
        "StandardErrorPath": str(logs / "install-worker-error.log"),
    }
    data = plistlib.dumps(configuration)
    launchctl = "/bin/launchctl"
    running = subprocess.run([launchctl, "print", target], capture_output=True).returncode == 0
    if agent.exists() and agent.read_bytes() != data:
        previous = plistlib.loads(agent.read_bytes())
        if previous.get("ProgramArguments") != configuration["ProgramArguments"]:
            raise RuntimeError("已有同名安装服务指向另一个工作区，请先核对配置。")
        if running:
            subprocess.run([launchctl, "bootout", target], check=True)
            running = False
    agent.write_bytes(data)
    agent.chmod(0o600)
    if not running:
        subprocess.run([launchctl, "bootstrap", domain, agent], check=True)
    print("Venus 安装主机已注册。")


if __name__ == "__main__":
    main()
