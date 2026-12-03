# AUR：molia-bin

`packaging/aur/molia-bin/` 是可直接提交到 AUR 的 **二进制包**（`-bin`）：
不编译 Flutter，下载 GitHub **正式版** Release 的
`molia-<版本>-linux-x64.tar.gz`，安装到 `/opt/molia`，并提供
`/usr/bin/molia`、`.desktop` 与 hicolor 图标。beta 版不发布到 AUR。

## 安装

```bash
git clone ssh://aur@aur.archlinux.org/molia-bin.git
cd molia-bin
makepkg -si
```

运行时依赖由 PKGBUILD 声明：GTK3、X11 / XInput、`mpv`（提供 libmpv）、
libsecret、`xdg-utils`、`desktop-file-utils`。发布包**不含 libmpv**，
所以 `mpv` 是必需依赖；GNOME 托盘图标需要 AppIndicator 扩展（optdepends）。

## 发新版本

**正式版** Linux 产物发布后，用当前 release 的 tar.gz 校验和更新两个文件：

```bash
sha256sum molia-<版本>-linux-x64.tar.gz
python3 tool/ci/update_aur.py \
  --version <版本> \
  --sha256 <上面的 sha256>
```

脚本只改 `PKGBUILD` 与 `.SRCINFO`，不访问网络、不提交。确认后：

```bash
cd packaging/aur/molia-bin
namcap PKGBUILD
makepkg --printsrcinfo > .SRCINFO   # 有 makepkg 时可作为二次校验
cd -
git diff -- packaging/aur/molia-bin
```

把 `PKGBUILD`、`.SRCINFO`、`molia-bin.install` 推送到 AUR 仓库即可。
脚本只接受不带 `-` 的正式版版本号；beta 版本会直接报错，避免把测试版推进 AUR。

## 约定

- **只跟随正式版**；`v0.5.0-beta.x` 等预发布版本不更新 `molia-bin`。
- 二进制包只支持 `x86_64`；当前 Release 不提供其他 Linux 架构。
- 应用安装到 `/opt/molia` 后目录不可写，应用内更新会按现有逻辑降级为手动下载。
- 不安装发布包里的 `install.sh` / `uninstall.sh`：系统包由 pacman 管理桌面条目和图标。
