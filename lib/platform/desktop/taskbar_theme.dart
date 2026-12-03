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
bool systemUsesLightTaskbar() {
  if (!Platform.isWindows) return false;

  final subKey = _personalizeKey.toPcwstr();
  final valueName = 'SystemUsesLightTheme'.toPcwstr();
  final heap = win32.GetProcessHeap().value;
  final data = win32.HeapAlloc(
    heap,
    win32.HEAP_ZERO_MEMORY,
    ffi.sizeOf<win32.DWORD>(),
  ).cast<win32.DWORD>();
  final size = win32.HeapAlloc(
    heap,
    win32.HEAP_ZERO_MEMORY,
    ffi.sizeOf<win32.DWORD>(),
  ).cast<win32.DWORD>();
  try {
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
    win32.HeapFree(heap, win32.HEAP_FLAGS(0), data);
    win32.HeapFree(heap, win32.HEAP_FLAGS(0), size);
    win32.free(subKey);
    win32.free(valueName);
  }
}
