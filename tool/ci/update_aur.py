#!/usr/bin/env python3
"""更新 AUR `molia-bin` 的版本、源码 URL 与校验和。

用法：

    python3 tool/ci/update_aur.py \
      --version 0.5.0-beta.8 \
      --sha256 <molia-0.5.0-beta.8-linux-x64.tar.gz 的 sha256>

只改 `packaging/aur/molia-bin/{PKGBUILD,.SRCINFO}`，不访问网络、不提交。
正式版发布后由 `.github/workflows/aur.yml` 自动调用并推送 AUR。
"""

from __future__ import annotations

import argparse
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
AUR_DIR = ROOT / "packaging" / "aur" / "molia-bin"
PKGBUILD = AUR_DIR / "PKGBUILD"
SRCINFO = AUR_DIR / ".SRCINFO"


def arch_pkgver(version: str) -> str:
    # 只接受正式版；保留函数以明确 pkgver 的映射点。
    return version


def replace_once(pattern: str, replacement: str, text: str, label: str) -> str:
    updated, count = re.subn(pattern, replacement, text, count=1, flags=re.M)
    if count != 1:
        raise SystemExit(f"未找到唯一的 {label}，检查 {PKGBUILD.name}")
    return updated


def main() -> int:
    parser = argparse.ArgumentParser(description="更新 molia-bin AUR 元数据")
    parser.add_argument("--version", required=True, help="例如 0.5.0-beta.8")
    parser.add_argument("--sha256", required=True, help="Linux x64 tar.gz 的 sha256")
    args = parser.parse_args()

    version = args.version.strip()
    checksum = args.sha256.strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", checksum):
        raise SystemExit("--sha256 必须是 64 位十六进制")
    if not re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?", version):
        raise SystemExit("--version 必须是 semver，例如 0.5.0")
    if "-" in version:
        raise SystemExit("AUR molia-bin 只发布正式版；beta 不更新 AUR")

    pkgver = arch_pkgver(version)
    archive = f"molia-{version}-linux-x64.tar.gz"
    url = (
        "https://github.com/StillMisty/molia/releases/download/"
        f"v{version}/{archive}"
    )

    pkgbuild = PKGBUILD.read_text(encoding="utf-8")
    pkgbuild = replace_once(
        r"^_releasever=.*$", f"_releasever={version}", pkgbuild, "_releasever"
    )
    pkgbuild = replace_once(r"^pkgver=.*$", f"pkgver={pkgver}", pkgbuild, "pkgver")
    pkgbuild = replace_once(
        r"^sha256sums=\('.*'\)$",
        f"sha256sums=('{checksum}')",
        pkgbuild,
        "sha256sums",
    )
    PKGBUILD.write_text(pkgbuild, encoding="utf-8")

    srcinfo = SRCINFO.read_text(encoding="utf-8")
    srcinfo = replace_once(
        r"^\tpkgver = .*$", f"\tpkgver = {pkgver}", srcinfo, "SRCINFO pkgver"
    )
    srcinfo = replace_once(
        r"^\tsource = .*$",
        f"\tsource = {archive}::{url}",
        srcinfo,
        "SRCINFO source",
    )
    srcinfo = replace_once(
        r"^\tsha256sums = .*$",
        f"\tsha256sums = {checksum}",
        srcinfo,
        "SRCINFO sha256sums",
    )
    SRCINFO.write_text(srcinfo, encoding="utf-8")

    print(f"已更新 molia-bin：{version}（pkgver {pkgver}）")
    print(f"  {PKGBUILD.relative_to(ROOT)}")
    print(f"  {SRCINFO.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
