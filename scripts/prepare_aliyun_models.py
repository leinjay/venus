#!/usr/bin/env python3
"""Embed the private API settings in the iPhone app without logging the key."""
import argparse
import csv
import os
from pathlib import Path
import plistlib
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "VenusTools/iOS/Resources/AliyunCredentials.plist"
DEFAULT_BASE_URL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
UNCONFIGURED = {"apiKey": "", "baseURL": DEFAULT_BASE_URL}


def settings_from_csv(path):
    with Path(path).open(encoding="utf-8-sig", newline="") as stream:
        rows = dict(csv.reader(stream))
    return {"apiKey": rows.get("apiKey", "").strip(),
            "baseURL": rows.get("openAiCompatible", "").strip().rstrip("/")}


def validate(settings):
    key, base = settings.get("apiKey", ""), settings.get("baseURL", "")
    if not key or len(key) > 4096 or any(ord(c) < 32 or ord(c) == 127 for c in key):
        raise ValueError("阿里云 API Key 为空或格式无效")
    url = urlsplit(base)
    if (url.scheme != "https" or not url.hostname or
            not url.hostname.endswith(".aliyuncs.com") or url.username or
            url.password or url.query or url.fragment or
            url.path != "/compatible-mode/v1"):
        raise ValueError("请提供阿里云 OpenAI 兼容 API 根地址")
    return {"apiKey": key, "baseURL": base}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", type=Path)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    args = parser.parse_args()
    allow_missing = os.environ.get("ALIYUN_ALLOW_MISSING") == "1"
    unconfigured = False
    configured = os.environ.get("ALIYUN_API_KEY_CSV")
    candidates = ([args.csv] if args.csv else [Path(configured)] if configured else
                  [ROOT.parent / "aliyunModel/aliyun-apikey.csv", Path.home() / "aliyunModel/aliyun-apikey.csv"])
    source = next((p for p in candidates if p.is_file()), None)
    if os.environ.get("ALIYUN_API_KEY"):
        settings = {"apiKey": os.environ["ALIYUN_API_KEY"].strip(),
                    "baseURL": os.environ.get("ALIYUN_BASE_URL") or DEFAULT_BASE_URL}
    elif source:
        settings = settings_from_csv(source)
    elif args.csv or configured:
        raise ValueError("指定的阿里云密钥 CSV 不存在")
    elif args.output.is_file():
        settings = plistlib.loads(args.output.read_bytes())
        unconfigured = allow_missing and settings == UNCONFIGURED
    elif allow_missing:
        settings = UNCONFIGURED
        unconfigured = True
    else:
        raise ValueError("未找到阿里云密钥 CSV，请设置 ALIYUN_API_KEY_CSV 或 ALIYUN_API_KEY")
    content = plistlib.dumps(UNCONFIGURED if unconfigured else validate(settings), fmt=plistlib.FMT_BINARY)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    if not args.output.is_file() or args.output.read_bytes() != content:
        temporary = args.output.with_suffix(".tmp")
        temporary.write_bytes(content)
        temporary.chmod(0o600)
        temporary.replace(args.output)
    print("本次构建未配置阿里云模型" if unconfigured else "已准备阿里云内置模型配置（未输出密钥）")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, csv.Error, plistlib.InvalidFileException):
        raise SystemExit("阿里云配置准备失败：请检查 CSV 路径、API Key 和 OpenAI 兼容地址") from None
