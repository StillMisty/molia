/// 任务栏明暗主题的平台适配器（Windows，ADR-0038）。
///
/// 任务栏浮层背景跟随 `SystemUsesLightTheme`，不是应用主题的
/// `AppsUseLightTheme`。这里只读一次注册表；非 Windows / 读取失败按深色
/// 任务栏处理（Windows 11 默认任务栏是深色，亮字形在两种背景下都可辨认）。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:win32/win32.dart' as win32;

const String _personalizeKey =
    r'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize';

/// 系统任务栏当前是否使用浅色背景。
///
/// 读取失败（注册表项缺失、权限、原生调用异常）一律返回 false（按深色任务栏
/// 处理），不向调用方抛错。
bool systemUsesLightTaskbar() {
  if (!Platform.isWindows) return false;

  win32.HANDLE? heap;
  win32.PCWSTR? subKey;
  win32.PCWSTR? valueName;
  ffi.Pointer<win32.DWORD>? data;
  ffi.Pointer<win32.DWORD>? size;
  try {
    subKey = _personalizeKey.toPcwstr();
    valueName = 'SystemUsesLightTheme'.toPcwstr();
    heap = win32.GetProcessHeap().value;
    data = win32.HeapAlloc(
      heap,
      win32.HEAP_ZERO_MEMORY,
      ffi.sizeOf<win32.DWORD>(),
    ).cast<win32.DWORD>();
    size = win32.HeapAlloc(
      heap,
      win32.HEAP_ZERO_MEMORY,
      ffi.sizeOf<win32.DWORD>(),
    ).cast<win32.DWORD>();
    size.value = ffi.sizeOf<win32.DWORD>();
    final result = win32.RegGetValue(
      win32.HKEY_CURRENT_USER,
      subKey,
      valueName,
      win32.RRF_RT_REG_DWORD,
      ffi.nullptr,
      data.cast(),
      size,
    );
    return result == win32.ERROR_SUCCESS && data.value != 0;
  } catch (_) {
    return false;
  } finally {
    if (heap != null) {
      if (data != null) win32.HeapFree(heap, win32.HEAP_FLAGS(0), data);
      if (size != null) win32.HeapFree(heap, win32.HEAP_FLAGS(0), size);
    }
    if (subKey != null) win32.free(subKey);
    if (valueName != null) win32.free(valueName);
  }
}
