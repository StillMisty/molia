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

## 发新版本（GitHub Actions 自动）

**正式版**发布后由 `.github/workflows/aur.yml` 自动更新：

1. `release.yml` 成功结束后触发；`workflow_dispatch` 可手动补发已发布的正式版
   （`gh workflow run aur.yml -f tag=v0.5.0`）。
2. 校验 tag 为正式版 `vX.Y.Z` 且 Release 非 prerelease，下载 Linux x64 tar.gz 并与
   `SHA256SUMS.txt` 交叉校验。
3. 运行 `tool/ci/update_aur.py` 更新 `PKGBUILD` 与 `.SRCINFO`。
4. 使用仓库 secret `AUR_SSH_PRIVATE_KEY` 推送 `PKGBUILD`、`.SRCINFO`、
   `molia-bin.install` 到 `ssh://aur@aur.archlinux.org/molia-bin.git`，并把更新后的
   主仓库元数据提交回 `main`。beta 与 dry-run 不会触发。

### 一次性配置

1. 生成专用 SSH 密钥（无口令）：

   ```bash
   ssh-keygen -t ed25519 -C "molia-github-actions-aur" -N "" -f /tmp/aur_key
   ```

2. 把公钥 `/tmp/aur_key.pub` 添加到 AUR 账号的 **My Account → SSH Public Key**。
3. 把私钥写入 GitHub 仓库 secret（Settings → Secrets and variables → Actions）：

   ```bash
   gh secret set AUR_SSH_PRIVATE_KEY --repo StillMisty/molia < /tmp/aur_key
   ```

   然后删除本地私钥文件。`aur.yml` 固定使用 AUR 的 ed25519 主机公钥校验连接。
4. 首次配置前已发布的正式版可手动补发：`gh workflow run aur.yml -f tag=v0.5.0`。

### 本地手动排查

脚本只改 `PKGBUILD` 与 `.SRCINFO`，不访问网络、不提交：

```bash
sha256sum molia-<版本>-linux-x64.tar.gz
python3 tool/ci/update_aur.py \
  --version <版本> \
  --sha256 <上面的 sha256>
cd packaging/aur/molia-bin
namcap PKGBUILD
makepkg --printsrcinfo > .SRCINFO   # 有 makepkg 时可作为二次校验
```

脚本只接受不带 `-` 的正式版版本号；beta 版本会直接报错，避免把测试版推进 AUR。

## 约定

- **只跟随正式版**；`v0.5.0-beta.x` 等预发布版本不更新 `molia-bin`。
- 二进制包只支持 `x86_64`；当前 Release 不提供其他 Linux 架构。
- 应用安装到 `/opt/molia` 后目录不可写，应用内更新会按现有逻辑降级为手动下载。
- 不安装发布包里的 `install.sh` / `uninstall.sh`：系统包由 pacman 管理桌面条目和图标。
