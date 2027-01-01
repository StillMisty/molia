---
name: Molia 发布流程
description: 发布 Molia 版本，或改动发布产物 / 更新清单 / 平台打包时使用：版本号对齐、签名 tag、稳定版与 beta 渠道、构建号、Actions secrets 与 GPG 前置、产物清单、latest.json、各平台更新限制。触发词：发布、release、tag、版本号、latest.json、GitHub Release、secrets、试发。
---

# Molia 发布流程

工作流在 `.github/workflows/`，清单生成脚本 `tool/ci/gen_update_manifest.py`，客户端更新在
`lib/data/update` + `lib/services/update`（决策见 `docs/adr/0006-in-app-update.md`）。

发布构建的体积 / native 库守卫见 `molia-perf-tooling` skill：Linux 走
`tool/agent/check_linux_bundle.sh`，Android 走 `dart run tool/agent/cli.dart size apk
--check`；release workflow 已接入。

## 1. 流水线总览

| 工作流 | 触发 | 做什么 |
|---|---|---|
| `ci.yml` | PR / push main / 手动 | docs check + analyze + 单测 + 工具 CLI 冒烟 |
| `release.yml` | 推 `v*` tag | 矩阵构建 → 产物 + sha256 + `latest.json` → GitHub Release |
| `aur.yml` | `release.yml` 成功完成后 / 手动 | 正式版更新 AUR `molia-bin`；beta 与 dry-run 跳过 |

集成测试不进 CI（需要真实设备 / 显示，见 `docs/dev_workflow.md` §5.3）；本地用
`dart run tool/agent/cli.dart test linux|android`。生成物 drift 与 Windows / macOS
编译也不进 CI：本地按 `AGENTS.md`「生成物」重跑并提交，跨平台验证发 `Release`
dry-run（`workflow_dispatch`）。

工具链版本（Flutter / Dart / JDK / Gradle / AGP / Kotlin / SDK / NDK）只以 `AGENTS.md`
的「工具链」一行为准，这里不复列；改版本时先改那一行，再让 `.github/workflows/` 与
`android/app/build.gradle` 跟上。

## 2. 发一个版本

1. `pubspec.yaml` 的 `version` 改成与 tag 同一个版本号（tag 即版本：稳定版 `v1.2.3`，
   测试版 `v1.2.3-beta.1` 发布为 prerelease）。对不上 `prepare` job 直接失败。
2. 走完 PR 校验后合并到 `main`。
3. （可选，正式版建议写）公告放在 `docs/releases/<tag>.md`：它是 Release 正文；
   同名 `<tag>.summary.txt` 是 `latest.json` 的 `notes`，也就是应用内「设置 › 关于 ›
   检查更新」显示的文字——纯文本、几行以内，不渲染 Markdown，需要细节时靠 `notesUrl` 指回正文。
   两个文件都随 tag 提交。缺正文时流水线才退回 `generate-notes`，而它只跟「上一个
   已发布 Release」比对，稳定版会把整个 beta 期的提交算丢。
4. 打签名 tag 并推送（稳定版 / 测试版二选一）：

   ```bash
   git tag -s v1.2.3 -m "Molia 1.2.3" && git push origin v1.2.3
   git tag -s v1.2.3-beta.1 -m "Molia 1.2.3-beta.1" && git push origin v1.2.3-beta.1
   ```

   必须显式 `-s` + `-m`：签名只能挂在附注标签（tag 对象）上，裸 `git tag` 签不签取决于
   发布机的 `tag.gpgSign`（没配 → 未签名轻量标签；配了 → 附注签名标签并要求消息）；`-m` 免开编辑器。
5. 看 `release.yml` 跑完：版本校验 → 矩阵构建 → 汇总产物 + sha256 + `latest.json`
   → GitHub Release；测试版为 prerelease，并原地覆盖滚动 `beta` release 的
   `latest.json`（不删除 release、不动 tag target），避免删除重建期间客户端取
   清单 404。正式版完成后 `aur.yml` 自动更新 AUR `molia-bin` 并同步主仓库元数据。

完成判据：Release 页出现该 tag，资产含全部平台产物 + `latest.json` + `SHA256SUMS.txt`；
正式版的 `aur.yml` 成功。

## 3. 渠道与构建号

- 客户端按固定地址取清单（无需 GitHub API，不受匿名限流）：
  - 稳定版 `https://github.com/StillMisty/molia/releases/latest/download/latest.json`
  - 测试版 `https://github.com/StillMisty/molia/releases/download/beta/latest.json`
- `beta` 是滚动 release：流水线原地 clobber 其中的 `latest.json`，不删除
  release；客户端地址和 tag target 都保持不变。
- 构建号（Android versionCode 与更新新旧判定）取 `github.run_number`，单调递增，
  保证覆盖安装永远被系统接受。

## 4. 一次性准备（换机 / 重建仓库时）

1. **Actions secrets**（Settings → Secrets and variables → Actions；Android 签名四项缺一个
   发布就失败）：

   | Secret | 内容 |
   |---|---|
   | `ANDROID_KEYSTORE_BASE64` | `base64 -w0 android/molia-release.jks` 的输出 |
   | `ANDROID_KEYSTORE_PASSWORD` | keystore 口令 |
   | `ANDROID_KEY_ALIAS` | key alias（现有 keystore 为 `molia`） |
   | `ANDROID_KEY_PASSWORD` | key 口令 |
   | `MOLIA_LASTFM_API_KEY` | Last.fm API key（**可空**） |
   | `MOLIA_LASTFM_API_SECRET` | Last.fm 请求签名用 shared secret（**可空**） |
   | `AUR_SSH_PRIVATE_KEY` | 推送 AUR `molia-bin` 的专用 SSH 私钥；对应公钥配置在 AUR 账号 |

   **签名必须与用户已安装的 APK 一致**，否则系统安装器拒绝覆盖安装；
   keystore 必须长期保存（丢了就只能让用户卸载重装）。

   `AUR_SSH_PRIVATE_KEY` 只影响正式版 AUR 自动更新；缺失时 `aur.yml` 失败但不影响
   GitHub Release 本身。生成与配置步骤见 `packaging/aur/README.md`。

   Last.fm 两项按桌面 scrobbler 惯例内置进构建、不提交进仓库；release.yml 各平台构建
   都以 `--dart-define` 传入，未配置时为空字符串，应用照常构建，但设置页的 Last.fm
   连接入口会显示「这个版本没有内置 Last.fm 应用密钥」。共享密钥无法在分发型客户端里
   真正保密，保护模型是每用户会话密钥 + TLS；不要把密钥写进日志、错误文案或 UI。

2. **签名 tag 的 GPG**：发布机要有私钥，且公钥已上传 GitHub（Settings → SSH and GPG keys），
   Release 页才显示 Verified；发布机没有私钥时 `git tag -s` 直接失败——宁可不发，
   也不发未签名标签。

3. **pub 源**：`pubspec.lock` 指向 `pub.dev`，工作流与 `tool/agent/perf.sh` 都默认
   使用它。需要走镜像时自行设 `PUB_HOSTED_URL`，并接受 lock 被改写的代价。

## 5. 产物清单

```
molia-1.2.3-android-arm64.apk / -armv7 / -x86_64
molia-1.2.3-android.aab                 # 上架用，不进更新清单
molia-1.2.3-android-symbols.zip         # obfuscate 调试符号
molia-1.2.3-windows-x64-setup.exe       # Windows 安装器（Inno Setup，安装版首选）
molia-1.2.3-windows-x64.zip             # Windows 便携版
molia-1.2.3-linux-x64.tar.gz
molia-1.2.3-linux-symbols.zip          # split-debug-info 符号，不进更新清单
molia-1.2.3-ios-unsigned.zip            # 无签名，仅侧载
molia-1.2.3-macos-arm64-unsigned.zip    # ad-hoc 签名，仅验证（架构随构建机）
latest.json                             # 应用内更新清单
SHA256SUMS.txt
```

桌面压缩包顶层是 `molia-<版本>-<平台>/` 单目录，应用内更新会自动下钻一层。
Actions 运行页下载的 artifact 是「zip 套 zip」（CI 中间产物），分发给用户请用 Release 资产。

## 6. AUR 二进制包

**只更新正式版**；beta 不发布到 AUR。`release.yml` 成功后由 `aur.yml` 自动完成：

1. 校验标签是 `vX.Y.Z` 且 Release 不是预发布；
2. 下载 `molia-<版本>-linux-x64.tar.gz`，与 Release 的 `SHA256SUMS.txt` 交叉校验；
3. 运行 `tool/ci/update_aur.py` 更新 `packaging/aur/molia-bin/`；
4. 用 `AUR_SSH_PRIVATE_KEY` 推 `PKGBUILD`、`.SRCINFO`、`molia-bin.install`
   到 `ssh://aur@aur.archlinux.org/molia-bin.git`，并同步主仓库元数据。

手动补发已发布正式版：

```bash
gh workflow run aur.yml -f tag=v0.5.0
```

本地只更新文件、不提交的排查方式：`sha256sum molia-<版本>-linux-x64.tar.gz` 后运行
`python3 tool/ci/update_aur.py --version <版本> --sha256 <sha256>`，可再
`cd packaging/aur/molia-bin && namcap PKGBUILD`。依赖与取舍见
`packaging/aur/README.md`。

## 7. 本地验证

```bash
python3 tool/ci/gen_update_manifest.py --help      # 清单脚本自测
flutter test --no-pub test/update                  # 更新链路单测/组件测试
# 试发：先推一个测试 tag（会真的创建 Release，确认后再发正式版）
git tag -s v0.0.1-beta.1 -m "Molia 0.0.1-beta.1" && git push origin v0.0.1-beta.1
# 本地带 Last.fm 凭证调试（不配置也能跑，只是连接入口会提示缺密钥）
flutter run \
  --dart-define=MOLIA_LASTFM_API_KEY=... \
  --dart-define=MOLIA_LASTFM_API_SECRET=...
```

Windows 安装器可在 Windows 机器上单独编译验证：

```powershell
flutter build windows --release
& "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" `
  /DAppVersion=0.0.0-test /DVersionNum=0.0.0.0 `
  /DSourceDir="$PWD\build\windows\x64\runner\Release" `
  /DOutputDir="$PWD\dist" windows\installer\molia.iss
```

## 参考

- `references/latest-json.md` — `latest.json` 字段与客户端校验约定（改清单或更新链路时读）。
- `references/platforms.md` — 各平台产物与更新限制（改打包或平台更新行为时读）。
