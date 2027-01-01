import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../platform/abi.dart';
import 'update_installer_types.dart';

/// 更新安装策略（各平台分支见类文档）。
///
/// - **Android**：下载好的 APK 经 MethodChannel 交给系统安装器
///   （Manifest 已声明 FileProvider 与 REQUEST_INSTALL_PACKAGES）；未授予
///   「安装未知应用」时返回 [InstallOutcome.needPermission]。
/// - **Windows 安装版**（目录里有 Inno 的 `unins000.exe`）：静默运行新版
///   `setup.exe`（`/SILENT /NORESTART /CLOSEAPPLICATIONS`），安装器的 `[Run]`
///   段在完成后拉起应用；调用方收到 [InstallOutcome.restartPending] 后退出进程。
/// - **Windows 便携版 / Linux**：把压缩包解到临时目录，写一个「等主进程退出
///   → 覆盖安装目录 → 重启应用」的助手脚本并 detached 启动；
///   只支持「可写的便携安装目录」，系统包管理器安装（目录不可写）降级为
///   [InstallOutcome.notWritable] 由 UI 引导手动下载。
/// - **iOS / macOS**：不做应用内安装（平台限制），返回
///   [InstallOutcome.unsupported]。
class UpdateInstaller {
  UpdateInstaller({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('top.stillmisty.molia/updater');

  final MethodChannel _channel;
  final Logger _logger = Logger('molia.update_installer');

  /// 当前平台标识与产物架构（清单里 platform / arch 的取值）。
  Future<UpdatePlatformInfo> platformInfo() async {
    if (Platform.isAndroid) {
      // 运行时 ABI 纯 Dart 读取：不经通道问 Kotlin `Build.SUPPORTED_ABIS`，
      // 避免清单架构与进程实际 ABI 不一致（ADR-0038）。
      return UpdatePlatformInfo(
        platform: 'android',
        arch: currentAndroidArchName(),
      );
    }
    if (Platform.isIOS) {
      return UpdatePlatformInfo(platform: 'ios', arch: currentArchName());
    }
    if (Platform.isWindows) {
      return UpdatePlatformInfo(platform: 'windows', arch: currentArchName());
    }
    if (Platform.isLinux) {
      return UpdatePlatformInfo(platform: 'linux', arch: currentArchName());
    }
    if (Platform.isMacOS) {
      return UpdatePlatformInfo(platform: 'macos', arch: currentArchName());
    }
    return UpdatePlatformInfo(platform: Platform.operatingSystem, arch: 'any');
  }

  /// 是否已允许安装未知来源应用（Android）；其余平台恒为 true。
  Future<bool> canInstallPackages() async {
    if (!Platform.isAndroid) return true;
    return await _safeInvoke<bool>('canInstallPackages') ?? false;
  }

  /// 打开「安装未知应用」系统授权页（仅 Android；其余平台空操作）。
  Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    await _safeInvoke<void>('openInstallPermissionSettings');
  }

  /// 本机安装形态偏好的产物类别（清单里可能有多种分发形态）。
  ///
  /// - Android → `apk`；
  /// - Windows 安装版（Inno 的 `unins000.exe` 在应用目录）→ `exe`（安装器）；
  ///   便携版 → `zip`；
  /// - Linux → `tar.gz`。
  Future<String?> preferredArchiveKind() async {
    if (Platform.isAndroid) return 'apk';
    if (Platform.isLinux) return 'tar.gz';
    if (Platform.isWindows) {
      final appDir = File(Platform.resolvedExecutable).parent;
      final innoUninstaller = File(p.join(appDir.path, 'unins000.exe'));
      return innoUninstaller.existsSync() ? 'exe' : 'zip';
    }
    return null;
  }

  /// 安装已下载的产物并尽力重启应用。
  Future<InstallOutcome> installAndRestart({
    required String archivePath,
    required String archiveKind,
  }) async {
    if (Platform.isAndroid) return _installAndroid(archivePath);
    if (Platform.isWindows && archiveKind == 'exe') {
      return _installWindowsSetup(archivePath);
    }
    if (Platform.isWindows) {
      return _installOnDesktop(
        archivePath: archivePath,
        archiveKind: archiveKind,
        windows: true,
      );
    }
    if (Platform.isLinux) {
      return _installOnDesktop(
        archivePath: archivePath,
        archiveKind: archiveKind,
        windows: false,
      );
    }
    return InstallOutcome.unsupported;
  }

  /// Windows 安装版：静默运行新版安装器。
  ///
  /// 安装器（windows/installer/molia.iss）在 `[Run]` 段无条件拉起应用，
  /// 因此静默升级完成后会自动重启；`/CLOSEAPPLICATIONS` 让 Restart Manager
  /// 兜底关闭仍在运行的 molia。
  Future<InstallOutcome> _installWindowsSetup(String setupPath) async {
    final setup = File(setupPath);
    if (!await setup.exists()) {
      _logger.warning('安装器不存在: $setupPath');
      return InstallOutcome.failed;
    }
    try {
      await Process.start(setup.path, const <String>[
        '/SILENT',
        '/NORESTART',
        '/CLOSEAPPLICATIONS',
      ], mode: ProcessStartMode.detached);
      return InstallOutcome.restartPending;
    } catch (e) {
      _logger.warning('启动安装器失败: $e');
      return InstallOutcome.failed;
    }
  }

  Future<InstallOutcome> _installAndroid(String archivePath) async {
    final String? status;
    try {
      status = await _channel.invokeMethod<String>(
        'installApk',
        <String, Object?>{'path': archivePath},
      );
    } on PlatformException catch (e) {
      _logger.warning('调用系统安装器失败: ${e.code} ${e.message}');
      return InstallOutcome.failed;
    } on MissingPluginException catch (e) {
      _logger.warning('更新通道不可用: $e');
      return InstallOutcome.failed;
    }
    return switch (status) {
      'ok' => InstallOutcome.handedOff,
      'needPermission' => InstallOutcome.needPermission,
      _ => InstallOutcome.failed,
    };
  }

  Future<InstallOutcome> _installOnDesktop({
    required String archivePath,
    required String archiveKind,
    required bool windows,
  }) async {
    final archive = File(archivePath);
    if (!await archive.exists()) {
      _logger.warning('安装包不存在: $archivePath');
      return InstallOutcome.failed;
    }

    final exePath = Platform.resolvedExecutable;
    final installDir = File(exePath).parent;
    if (!await isDedicatedAppDirectory(
      installDirPath: installDir.path,
      executablePath: exePath,
      windows: windows,
    )) {
      _logger.warning('安装目录不是专用应用目录，降级为手动更新: ${installDir.path}');
      return InstallOutcome.notWritable;
    }
    if (!await _isWritable(installDir)) {
      _logger.info('安装目录不可写，降级为手动更新: ${installDir.path}');
      return InstallOutcome.notWritable;
    }

    final staging = await Directory.systemTemp.createTemp('molia-update-');
    try {
      if (!await _extract(
        archive: archive,
        staging: staging,
        archiveKind: archiveKind,
        windows: windows,
      )) {
        await _deleteQuietly(staging);
        return InstallOutcome.failed;
      }

      final payload = await _resolvePayloadRoot(staging);
      // 解压后即可删除压缩包：助手脚本只负责把 payload 搬到安装目录。
      await _deleteQuietly(archive);
      final logPath = await _installLogPath();

      final script = await _writeHelperScript(
        sourceDir: payload,
        installDir: installDir,
        exePath: exePath,
        windows: windows,
      );
      if (script == null) {
        await _deleteQuietly(payload);
        return InstallOutcome.failed;
      }

      await Process.start(
        windows ? 'powershell' : '/bin/sh',
        windows
            ? <String>[
                '-NoProfile',
                '-NonInteractive',
                '-ExecutionPolicy',
                'Bypass',
                '-File',
                script.path,
                '-TargetPid',
                '$pid',
                '-Source',
                payload.path,
                '-Destination',
                installDir.path,
                '-Executable',
                exePath,
                '-LogPath',
                logPath,
              ]
            : <String>[
                script.path,
                '$pid',
                payload.path,
                installDir.path,
                exePath,
                logPath,
              ],
        // 脚本必须从系统临时目录启动：进程 cwd 若落在安装目录里，替换
        // 脚本就无法删除 / 重命名正在使用的目录。
        workingDirectory: Directory.systemTemp.path,
        mode: ProcessStartMode.detached,
      );
      return InstallOutcome.restartPending;
    } catch (e) {
      _logger.warning('准备更新失败: $e');
      await _deleteQuietly(staging);
      return InstallOutcome.failed;
    }
  }

  /// 桌面便携安装目录安全校验：必须是专用应用 bundle，且不能是用户主目录 /
  /// 常见用户目录 / 系统根目录，也不能是这些目录的祖先（避免回滚递归删除用户数据）。
  ///
  /// 只认 Flutter 桌面发布 bundle 布局：可执行文件直接位于目录内，同时存在
  /// `data/` 与 `lib/`（Linux）或 `flutter_windows.dll`（Windows）。便携版解压
  /// 到 Downloads 下的独立子目录仍可用；直接解压到 Downloads / 主目录本身会被拒绝。
  @visibleForTesting
  static Future<bool> isDedicatedAppDirectory({
    required String installDirPath,
    required String executablePath,
    required bool windows,
    Map<String, String>? environment,
    String? systemTempPath,
  }) async {
    final dirPath = p.normalize(p.absolute(installDirPath));
    final exePath = p.normalize(p.absolute(executablePath));
    if (!p.equals(p.dirname(exePath), dirPath)) return false;

    final env = environment ?? Platform.environment;
    final protected = <String>{};
    void protect(String? path) {
      final value = path?.trim() ?? '';
      if (value.isNotEmpty) protected.add(p.normalize(p.absolute(value)));
    }

    final home = env['HOME'] ?? env['USERPROFILE'];
    if (home != null && home.isNotEmpty) {
      final normalizedHome = p.normalize(p.absolute(home));
      protected.add(normalizedHome);
      for (final name in const [
        'Desktop',
        'Downloads',
        'Documents',
        'Pictures',
        'Videos',
        'Music',
        'Public',
        'Templates',
        'OneDrive',
      ]) {
        protected.add(p.join(normalizedHome, name));
      }
      for (final key in const [
        'XDG_DOWNLOAD_DIR',
        'XDG_DESKTOP_DIR',
        'XDG_DOCUMENTS_DIR',
        'XDG_PICTURES_DIR',
        'XDG_VIDEOS_DIR',
        'XDG_MUSIC_DIR',
      ]) {
        protect(env[key]);
      }
    }
    protect(env['APPDATA']);
    protect(env['LOCALAPPDATA']);
    protect(systemTempPath ?? Directory.systemTemp.path);
    for (final root in const [
      '/',
      '/home',
      '/Users',
      '/usr',
      '/opt',
      '/var',
      '/etc',
      '/tmp',
      '/private',
      '/Applications',
    ]) {
      protect(root);
    }
    if (windows) {
      for (final root in const [
        'C:\\',
        r'C:\Windows',
        r'C:\Program Files',
        r'C:\Program Files (x86)',
        r'C:\Users',
      ]) {
        protect(root);
      }
    }

    for (final guarded in protected) {
      if (p.equals(dirPath, guarded) || p.isWithin(dirPath, guarded)) {
        return false;
      }
    }

    final dir = Directory(dirPath);
    if (!await dir.exists()) return false;
    if (!await File(exePath).exists()) return false;
    if (!await Directory(p.join(dirPath, 'data')).exists()) return false;
    if (windows) {
      if (!await File(p.join(dirPath, 'flutter_windows.dll')).exists()) {
        return false;
      }
    } else {
      if (!await Directory(p.join(dirPath, 'lib')).exists()) return false;
    }
    return true;
  }

  /// 安装日志：应用支持目录的 `updates/install.log`；拿不到目录时退回
  /// 系统临时目录（日志只用于排障，不能反过来阻断安装）。
  Future<String> _installLogPath() async {
    Directory dir;
    try {
      final support = await getApplicationSupportDirectory();
      dir = Directory(p.join(support.path, 'updates'));
      await dir.create(recursive: true);
    } catch (_) {
      dir = Directory(p.join(Directory.systemTemp.path, 'molia-updates'));
      try {
        await dir.create(recursive: true);
      } catch (_) {
        // 脚本里还会再尝试创建一次目录。
      }
    }
    return p.join(dir.path, 'install.log');
  }

  /// 解压到 staging；`tar` 同时支持 tar.gz 与 zip（Windows 10+ 自带 bsdtar），
  /// Linux 的 zip 走 unzip 兜底。
  Future<bool> _extract({
    required File archive,
    required Directory staging,
    required String archiveKind,
    required bool windows,
  }) async {
    final ProcessResult result;
    if (!windows && archiveKind == 'zip') {
      result = await Process.run('unzip', <String>[
        '-q',
        archive.path,
        '-d',
        staging.path,
      ]);
    } else {
      result = await Process.run('tar', <String>[
        '-xf',
        archive.path,
        '-C',
        staging.path,
      ]);
    }
    if (result.exitCode != 0) {
      _logger.warning('解压失败（${result.exitCode}）: ${result.stderr}');
      return false;
    }
    return true;
  }

  /// 发布包顶层是 `molia-<版本>-<平台>/` 单目录时下钻一层。
  Future<Directory> _resolvePayloadRoot(Directory staging) async {
    final entries = await staging.list().toList();
    if (entries.length == 1 && entries.first is Directory) {
      return entries.first as Directory;
    }
    return staging;
  }

  Future<File?> _writeHelperScript({
    required Directory sourceDir,
    required Directory installDir,
    required String exePath,
    required bool windows,
  }) async {
    try {
      final script = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'molia-update-${DateTime.now().millisecondsSinceEpoch}'
        '${windows ? '.ps1' : '.sh'}',
      );
      final content = windows ? _windowsHelperScript : _posixHelperScript;
      await script.writeAsString(content, flush: true);
      return script;
    } catch (e) {
      _logger.warning('写入更新助手脚本失败: $e');
      return null;
    }
  }

  /// 参数：$1 主进程 PID、$2 新版本目录、$3 安装目录、$4 可执行文件、
  /// $5 日志文件。
  ///
  /// 脚本内容保持纯 ASCII：Linux 用 `/bin/sh`，不依赖应用进程存活。
  static const String _posixHelperScript = r'''#!/bin/sh
# Molia update helper: wait for the app, replace files, restart on success.
pid="$1"; src="$2"; dst="$3"; exe="$4"; log="$5"
backup="$src.molia-backup"
manifest="$src.molia-manifest"
manifest_dirs="$src.molia-manifest.dirs"

mkdir -p "$(dirname "$log")" 2>/dev/null || true
log_line() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$log" 2>/dev/null || true
}

start_exe() {
  candidate="$exe"
  if [ ! -e "$candidate" ] && [ -e "$backup/$(basename "$exe")" ]; then
    candidate="$backup/$(basename "$exe")"
  fi
  "$candidate" >/dev/null 2>&1 &
}

restore_from_backup() {
  restore_ok=1
  # Only touch files that belong to the update payload. Never delete $dst itself.
  if [ -f "$manifest" ]; then
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      if [ -e "$backup/$rel" ] || [ -L "$backup/$rel" ]; then
        mkdir -p "$dst/$(dirname "$rel")" 2>/dev/null || true
        cp -a "$backup/$rel" "$dst/$rel" 2>/dev/null || restore_ok=0
      else
        rm -f "$dst/$rel" 2>/dev/null || restore_ok=0
      fi
    done < "$manifest"
  fi
  # Remove directories introduced by the update only when empty; rmdir never
  # recurses into unrelated user data.
  if [ -f "$manifest_dirs" ]; then
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      [ -d "$backup/$rel" ] || rmdir "$dst/$rel" 2>/dev/null || true
    done < "$manifest_dirs"
  fi
  if [ "$restore_ok" -eq 1 ]; then
    rm -rf "$backup" 2>/dev/null || true
    rm -f "$manifest" "$manifest_dirs" 2>/dev/null || true
  else
    log_line "rollback incomplete; backup kept at $backup"
  fi
}

rollback() {
  log_line "update failed: $1; rolling back"
  restore_from_backup
  start_exe
}

log_line "helper started: pid=$pid"
i=0
while kill -0 "$pid" 2>/dev/null; do
  i=$((i+1))
  if [ "$i" -ge 240 ]; then
    log_line "timeout waiting for pid $pid; abort"
    exit 0
  fi
  sleep 0.5
done
sleep 0.4

src_exe="$src/$(basename "$exe")"
if [ ! -e "$src_exe" ]; then
  log_line "payload missing executable; restarting old app"
  start_exe
  exit 1
fi

rm -rf "$backup" 2>/dev/null || true
rm -f "$manifest" "$manifest_dirs" 2>/dev/null || true
mkdir -p "$backup" 2>/dev/null || {
  log_line "backup dir create failed; restarting old app"
  start_exe
  exit 1
}
if ! (cd "$src" && find . \( -type f -o -type l \) -print | sed 's#^\./##') > "$manifest" 2>/dev/null; then
  log_line "manifest failed; restarting old app"
  rm -rf "$backup" 2>/dev/null || true
  start_exe
  exit 1
fi
(cd "$src" && find . -type d -print | sed 's#^\./##' | grep -v '^$' | sort -r) > "$manifest_dirs" 2>/dev/null || true

backup_failed=0
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  if [ -e "$dst/$rel" ] || [ -L "$dst/$rel" ]; then
    mkdir -p "$backup/$(dirname "$rel")" 2>/dev/null || { backup_failed=1; break; }
    cp -a "$dst/$rel" "$backup/$rel" 2>/dev/null || { backup_failed=1; break; }
  fi
done < "$manifest"
if [ "$backup_failed" -ne 0 ]; then
  log_line "backup failed; restarting old app"
  rm -rf "$backup" 2>/dev/null || true
  rm -f "$manifest" "$manifest_dirs" 2>/dev/null || true
  start_exe
  exit 1
fi
# Mark directories that already existed so rollback keeps them.
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  if [ -d "$dst/$rel" ]; then
    mkdir -p "$backup/$rel" 2>/dev/null || true
  fi
done < "$manifest_dirs"

if ! cp -a "$src"/. "$dst"/ 2>/dev/null; then
  rollback "copy failed"
  exit 1
fi

if [ ! -x "$exe" ]; then
  rollback "executable missing or not executable after copy"
  exit 1
fi

rm -rf "$backup" "$manifest" "$manifest_dirs" 2>/dev/null || true
rm -rf "$src" 2>/dev/null || true
log_line "update completed"
start_exe
exit 0
''';

  /// 参数由 Dart 侧以命名参数传入（-TargetPid / -Source / -Destination /
  /// -Executable / -LogPath）。PowerShell 5.1 按 ANSI 读取无 BOM 脚本，
  /// 所以内容必须保持纯 ASCII。
  static const String _windowsHelperScript = r'''param(
    [Parameter(Mandatory=$true)][int]$TargetPid,
    [Parameter(Mandatory=$true)][string]$Source,
    [Parameter(Mandatory=$true)][string]$Destination,
    [Parameter(Mandatory=$true)][string]$Executable,
    [Parameter(Mandatory=$true)][string]$LogPath
)

$ErrorActionPreference = 'Stop'
$backup = "$Source.molia-backup"
$manifest = @()

function Write-Log {
    param([string]$Message)
    try {
        $dir = Split-Path -Parent $LogPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
        Add-Content -LiteralPath $LogPath -Value $line -ErrorAction Stop
    } catch {
    }
}

function Start-App {
    $candidate = $Executable
    if (-not (Test-Path -LiteralPath $candidate)) {
        $backupExe = Join-Path $backup (Split-Path -Leaf $Executable)
        if (Test-Path -LiteralPath $backupExe) {
            $candidate = $backupExe
        }
    }
    try {
        Start-Process -FilePath $candidate -WorkingDirectory (Split-Path -Parent $candidate) -ErrorAction Stop | Out-Null
    } catch {
        Write-Log "restart failed: $($_.Exception.Message)"
    }
}

function Remove-Path-Quiet {
    param([string]$Path)
    try {
        if (Test-Path -LiteralPath $Path) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        }
    } catch {
        Write-Log "remove failed: $Path - $($_.Exception.Message)"
    }
}

function Restore-Backup {
    $restoreOk = $true
    foreach ($item in $manifest) {
        $target = Join-Path $Destination $item.Relative
        $saved = Join-Path $backup $item.Relative
        try {
            if (Test-Path -LiteralPath $saved) {
                if ($item.IsDirectory) {
                    if (-not (Test-Path -LiteralPath $target)) {
                        New-Item -ItemType Directory -Path $target -Force -ErrorAction Stop | Out-Null
                    }
                } else {
                    $parent = Split-Path -Parent $target
                    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                        New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
                    }
                    Copy-Item -LiteralPath $saved -Destination $target -Force -ErrorAction Stop
                }
            } elseif (-not $item.IsDirectory) {
                Remove-Item -LiteralPath $target -Force -ErrorAction Stop
            }
        } catch {
            $restoreOk = $false
            Write-Log "restore failed: $target - $($_.Exception.Message)"
        }
    }
    # Remove only empty directories introduced by the update; never recurse.
    foreach ($item in ($manifest | Where-Object { $_.IsDirectory } | Sort-Object { $_.Relative.Length } -Descending)) {
        $saved = Join-Path $backup $item.Relative
        if (-not (Test-Path -LiteralPath $saved)) {
            $target = Join-Path $Destination $item.Relative
            Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
        }
    }
    if ($restoreOk) {
        Remove-Path-Quiet $backup
    } else {
        Write-Log "rollback incomplete; backup kept at $backup"
    }
}

function Invoke-Rollback {
    param([string]$Reason)
    Write-Log "update failed: $Reason; rolling back"
    try {
        Restore-Backup
        Write-Log "rollback completed"
    } catch {
        Write-Log "rollback failed: $($_.Exception.Message)"
    }
    Start-App
}

Write-Log "helper started: pid=$TargetPid source=$Source destination=$Destination"

$deadline = (Get-Date).AddSeconds(120)
while ($true) {
    $running = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue
    if ($null -eq $running) {
        break
    }
    if ((Get-Date) -ge $deadline) {
        Write-Log "timeout waiting for pid $TargetPid; abort"
        exit 0
    }
    Start-Sleep -Milliseconds 500
}
Start-Sleep -Milliseconds 400

$sourceExe = Join-Path $Source (Split-Path -Leaf $Executable)
if (-not (Test-Path -LiteralPath $sourceExe)) {
    Write-Log "payload missing executable; restarting old app"
    Start-App
    exit 1
}

# Backup failure must abort before touching the install directory.
if (Test-Path -LiteralPath $backup) {
    try {
        Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop
    } catch {
        Write-Log "remove old backup failed: $($_.Exception.Message); restarting old app"
        Start-App
        exit 1
    }
}
try {
    $sourceRoot = (Resolve-Path -LiteralPath $Source).Path
    $manifest = @(Get-ChildItem -LiteralPath $Source -Force -Recurse | ForEach-Object {
        $rel = $_.FullName.Substring($sourceRoot.Length).TrimStart([char[]]@('\', '/'))
        [pscustomobject]@{ Relative = $rel; IsDirectory = $_.PSIsContainer }
    })
    New-Item -ItemType Directory -Path $backup -Force -ErrorAction Stop | Out-Null
    foreach ($item in $manifest) {
        $target = Join-Path $Destination $item.Relative
        if (Test-Path -LiteralPath $target) {
            $saved = Join-Path $backup $item.Relative
            if ($item.IsDirectory) {
                New-Item -ItemType Directory -Path $saved -Force -ErrorAction Stop | Out-Null
            } else {
                $parent = Split-Path -Parent $saved
                if ($parent) {
                    New-Item -ItemType Directory -Path $parent -Force -ErrorAction Stop | Out-Null
                }
                Copy-Item -LiteralPath $target -Destination $saved -Force -ErrorAction Stop
            }
        }
    }
} catch {
    Write-Log "backup failed: $($_.Exception.Message); restarting old app"
    Remove-Path-Quiet $backup
    Start-App
    exit 1
}

try {
    Get-ChildItem -LiteralPath $Source -Force | Copy-Item -Destination $Destination -Recurse -Force -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $Executable)) {
        throw "executable missing after copy: $Executable"
    }
} catch {
    Invoke-Rollback $_.Exception.Message
    exit 1
}

Remove-Path-Quiet $backup
Remove-Path-Quiet $Source
Write-Log "update completed"
Start-App
exit 0
''';

  /// 测试可见：POSIX 更新助手脚本原文。
  @visibleForTesting
  static String get posixHelperScript => _posixHelperScript;

  Future<bool> _isWritable(Directory dir) async {
    final probe = File(
      '${dir.path}${Platform.pathSeparator}.molia-update-probe',
    );
    try {
      await probe.writeAsString('1', flush: true);
      await probe.delete();
      return true;
    } catch (_) {
      await _deleteQuietly(probe);
      return false;
    }
  }

  Future<void> _deleteQuietly(FileSystemEntity entity) async {
    try {
      if (await entity.exists()) await entity.delete(recursive: true);
    } catch (_) {
      // 残留清理失败不影响主流程。
    }
  }

  Future<T?> _safeInvoke<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } catch (e) {
      _logger.fine('更新通道调用 $method 失败: $e');
      return null;
    }
  }
}
