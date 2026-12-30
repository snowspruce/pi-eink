#!/usr/bin/env python3
"""输出 E2EE 公钥指纹与配对码（契约 docs/E2EE.md §3.2）。

用法（install.sh 会安装 `pi-eink-pair` 快捷命令，等价于本脚本）：
  pi-eink-pair                                 # 指纹 + 配对码（交互终端自动显示二维码）
  pi-eink-pair --fingerprint                   # 只输出指纹（与 App 上显示核对）
  pi-eink-pair --qr / --no-qr                  # 强制 / 关闭终端二维码（需要 qrencode）
  pi-eink-pair --server https://eink.example.com
  python3 viewer/pairing.py [同上参数]          # 直接从仓库运行

服务器基址优先级：--server > EINK_PAIR_SERVER > ~/.pi/eink/pair-server > http://127.0.0.1:8000
（install.sh 会把局域网地址写入 ~/.pi/eink/pair-server）。
读取 ~/.pi/eink/token 与 ~/.pi/eink/daemon-keypair.json（缺失时生成静态密钥）。
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import quote, urlencode

import e2ee

DEFAULT_SERVER = "http://127.0.0.1:8000"
SERVER_CONFIG_NAME = "pair-server"


def state_target():
    """e2ee 的 path 辅助函数只读 TOKEN_FILE，用它把状态目录指向 ~/.pi/eink。"""
    return SimpleNamespace(TOKEN_FILE=Path.home() / ".pi" / "eink" / "token")


def default_server(target) -> str:
    """解析默认 server：EINK_PAIR_SERVER > ~/.pi/eink/pair-server > 本机默认。"""
    env = (os.environ.get("EINK_PAIR_SERVER") or "").strip()
    if env:
        return env
    try:
        saved = target.TOKEN_FILE.with_name(SERVER_CONFIG_NAME).read_text().strip()
    except OSError:
        saved = ""
    return saved or DEFAULT_SERVER


def pairing_uri(server: str, pub: bytes, token: str) -> str:
    """配对码：全部参数位于 URL fragment（不随 HTTP 请求发送）。"""
    fragment = urlencode(
        {
            "v": "1",
            "server": server,
            "pub": e2ee.b64url(pub),
            "token": token,
        },
        quote_via=quote,
    )
    return "piapp://pair#" + fragment


def print_qr(text: str) -> None:
    exe = shutil.which("qrencode")
    if not exe:
        print(
            "提示: 系统没有 qrencode（macOS: brew install qrencode），"
            "跳过二维码；请手动复制上面的配对码。"
        )
        return
    try:
        proc = subprocess.run(  # noqa: S603 - fixed argv, 输入来自本机密钥与 token
            [exe, "-t", "ANSIUTF8", text],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
    except Exception:
        print("提示: qrencode 执行失败，跳过二维码；请手动复制上面的配对码。")
        return
    if proc.returncode != 0 or not proc.stdout:
        print(
            "提示: qrencode 返回 %d，跳过二维码；请手动复制上面的配对码。" % proc.returncode
        )
        return
    sys.stdout.write(proc.stdout)
    if not proc.stdout.endswith("\n"):
        sys.stdout.write("\n")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        prog="pairing.py", description="输出 pi-eink E2EE 指纹与配对码"
    )
    parser.add_argument(
        "--server",
        default=None,
        help="服务器基址（默认 %s；可用 EINK_PAIR_SERVER 或 ~/.pi/eink/pair-server 覆盖）"
        % DEFAULT_SERVER,
    )
    parser.add_argument(
        "--fingerprint", action="store_true", help="只输出公钥指纹"
    )
    parser.add_argument(
        "--qr", action="store_true", help="输出终端二维码（交互终端默认尝试；需要 qrencode）"
    )
    parser.add_argument(
        "--no-qr", action="store_true", help="不自动输出终端二维码"
    )
    args = parser.parse_args(argv)

    target = state_target()
    if not e2ee.available():
        print(
            "error: cryptography 不可用（请安装到 ~/.pi/eink/pydeps）", file=sys.stderr
        )
        return 2
    try:
        keypair = e2ee.ensure_keypair(target)
    except Exception:
        keypair = None
    if keypair is None:
        print("error: 无法读取或写入 %s" % e2ee.keypair_path(target), file=sys.stderr)
        return 2

    print(keypair["fingerprint"])
    if args.fingerprint:
        return 0

    token_path = target.TOKEN_FILE
    try:
        token = token_path.read_text().strip()
    except OSError:
        token = ""
    if not token:
        print("error: 缺少 master token：%s" % token_path, file=sys.stderr)
        return 2

    server = (args.server or "").strip() or default_server(target)
    uri = pairing_uri(server, keypair["public"], token)
    print(uri)
    auto_qr = (
        not args.no_qr
        and sys.stdout.isatty()
        and bool(shutil.which("qrencode"))
    )
    if args.qr or auto_qr:
        print_qr(uri)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
