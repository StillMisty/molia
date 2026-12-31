param(
# 已由 `dart run tool/agent/cli.dart win mem` 接管（Dart + FFI）；
# 保留到 Windows 侧验证通过后删除，见 ADR-0031。
  [string]$Exe = '',
  [string]$OutDir = '',
  [int]$IdleSeconds = 5,
  [int]$PlaySeconds = 8
)

$ErrorActionPreference = 'Stop'
# 默认值按脚本位置与 %TEMP% 推导，不依赖任何用户名或固定构建目录。
if (-not $Exe) {
  $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
  $Exe = Join-Path $repoRoot 'build\windows\x64\runner\Release\molia.exe'
}
if (-not $OutDir) { $OutDir = Join-Path $env:TEMP 'molia-perf' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class MoliaMemWin32 {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

function Get-PrivateWorkingSet([int]$ProcId) {
  try {
    $perf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process `
      -Filter "IDProcess = $ProcId" -ErrorAction Stop | Select-Object -First 1
    if ($null -ne $perf -and $null -ne $perf.WorkingSetPrivate) {
      return [double]$perf.WorkingSetPrivate
    }
  } catch { }
  return $null
}

$rows = New-Object System.Collections.Generic.List[object]
function Sample([string]$State) {
  $p = Get-Process molia -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($null -eq $p) {
    $rows.Add([pscustomobject]@{ state = $State; ws_mb = $null; private_mb = $null; commit_mb = $null })
    return
  }
  $p.Refresh()
  $private = Get-PrivateWorkingSet $p.Id
  $row = [pscustomobject]@{
    state = $State
    ws_mb = [math]::Round($p.WorkingSet64 / 1MB, 1)
    private_mb = if ($null -ne $private) { [math]::Round($private / 1MB, 1) } else { $null }
    commit_mb = [math]::Round($p.PrivateMemorySize64 / 1MB, 1)
    handle = $p.MainWindowHandle
  }
  $rows.Add($row)
  Write-Host ("[mem] {0,-16} memory={1}MB commit={2}MB" -f $State, $row.private_mb, $row.commit_mb)
}

Get-Process molia -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 300

# 默认落到收藏页、滚动位置清零，保证「浏览」场景从同一屏开始。
$prefsPath = Join-Path $env:APPDATA 'top.stillmisty\molia\shared_preferences.json'
if (Test-Path $prefsPath) {
  $prefs = Get-Content -Raw -Encoding UTF8 $prefsPath | ConvertFrom-Json
  $prefs.'flutter.favorites_scroll_offsets' = '{"favorites":0.0,"history":0.0,"downloads":0.0}'
  $prefs.'flutter.shell_nav_layout_v1' = '{"order":["library","nowPlaying","favorites"],"hidden":[],"home":"favorites"}'
  $json = $prefs | ConvertTo-Json -Depth 20 -Compress
  [System.IO.File]::WriteAllText(
    $prefsPath, $json, (New-Object System.Text.UTF8Encoding($false))
  )
}

$stdout = Join-Path $OutDir 'memory-release.log'
$stderr = Join-Path $OutDir 'memory-release.err.log'
Remove-Item -Force $stdout, $stderr -ErrorAction SilentlyContinue
$p = Start-Process -FilePath $Exe `
  -WorkingDirectory (Split-Path $Exe) `
  -RedirectStandardOutput $stdout `
  -RedirectStandardError $stderr `
  -PassThru

$deadline = (Get-Date).AddSeconds(20)
$handle = [IntPtr]::Zero
while ((Get-Date) -lt $deadline) {
  $proc = Get-Process -Id $p.Id -ErrorAction SilentlyContinue
  if ($null -eq $proc) { break }
  $proc.Refresh()
  if ($proc.MainWindowHandle -ne 0) { $handle = $proc.MainWindowHandle; break }
  Start-Sleep -Milliseconds 50
}
if ($handle -eq [IntPtr]::Zero) { throw '窗口未出现' }

Start-Sleep -Seconds $IdleSeconds
Sample 'idle'

[MoliaMemWin32]::SetForegroundWindow($handle) | Out-Null
$wshell = New-Object -ComObject WScript.Shell
$wshell.AppActivate($p.Id) | Out-Null
Start-Sleep -Milliseconds 500
[MoliaMemWin32]::SetForegroundWindow($handle) | Out-Null
$rect = New-Object MoliaMemWin32+RECT
[MoliaMemWin32]::GetWindowRect($handle, [ref]$rect) | Out-Null
$cx = [int](($rect.Left + $rect.Right) / 2)
$cy = [int](($rect.Top + $rect.Bottom) / 2)
[MoliaMemWin32]::SetCursorPos($cx, $cy) | Out-Null
for ($i = 0; $i -lt 80; $i++) {
  [MoliaMemWin32]::mouse_event(0x0800, 0, 0, -120, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 25
}
Start-Sleep -Seconds 2
Sample 'browse'

# 媒体键：播放 / 暂停（VK_MEDIA_PLAY_PAUSE）。
[MoliaMemWin32]::keybd_event(0xB3, 0, 0, [UIntPtr]::Zero)
[MoliaMemWin32]::keybd_event(0xB3, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Seconds $PlaySeconds
Sample 'playing'

# 关闭到托盘：不能用 Process.CloseMainWindow()（它发 WM_CLOSE）。
# nativeapi 把 WM_CLOSE 视为不可取消的系统关闭，会直接销毁窗口；自定义标题栏
# 关闭键 / Alt+F4 走的是 WM_SYSCOMMAND + SC_CLOSE，应用才有机会拦截并隐藏。
# 这里发 SC_CLOSE，等价用户点顶栏关闭键。
$proc = Get-Process molia -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -ne $proc) {
  $proc.Refresh()
  [MoliaMemWin32]::PostMessage(
    $proc.MainWindowHandle, 0x0112, [IntPtr]0xF060, [IntPtr]::Zero
  ) | Out-Null
}
Start-Sleep -Seconds 3
Sample 'tray+3s'
# 2s 延迟 trim + 10s 暂停 trim 都落定后再采一次；播放中则只反映 2s 补 trim。
Start-Sleep -Seconds 12
Sample 'tray+15s'

# 单实例唤起：再次启动 exe 会把已有实例的窗口显示出来。
Start-Process -FilePath $Exe -WorkingDirectory (Split-Path $Exe) | Out-Null
Start-Sleep -Seconds 3
Sample 'restored'

Get-Process molia -ErrorAction SilentlyContinue | Stop-Process -Force

$json = Join-Path $OutDir 'memory.jsonl'
$rows | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content -Encoding utf8 $json
Write-Host "[mem] 结果：$json"
