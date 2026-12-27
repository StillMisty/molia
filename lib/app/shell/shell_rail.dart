part of 'app_shell.dart';

/// 短横屏导航轨顶部品牌槽：非交互应用标志。
///
/// M3E 导轨 header 已有 `topSpace`；状态栏 inset 只在超过它时补差值，避免
/// 双重占高把短横屏的目的地挤出首屏。
class _ShortRailBrandSlot extends StatelessWidget {
  const _ShortRailBrandSlot();

  @override
  Widget build(BuildContext context) {
    final double statusInset = MediaQuery.paddingOf(context).top;
    final double topSpace = M3ETheme.of(context).navigationRailTheme.topSpace;
    final double extraTop = statusInset > topSpace ? statusInset - topSpace : 0;
    return Padding(
      padding: EdgeInsets.only(top: extraTop),
      child: const MoliaMark(key: Key('shellRailBrandMark'), size: 24),
    );
  }
}

/// 短横屏导航轨底部设置槽：系统底部 inset 补在按钮下方，避免压到手势条。
Widget _shortRailTrailing(ShellChrome chrome) => _ShortRailSettingsSlot(
  button: chrome.settingsButton(key: ShellChrome.settingsButtonKey),
);

class _ShortRailSettingsSlot extends StatelessWidget {
  const _ShortRailSettingsSlot({required this.button});

  final Widget button;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      child: button,
    );
  }
}

/// 短横屏导航轨正文：顶栏已撤掉，正文自己补顶部 SafeArea；左右安全区仍由
/// 外层 body SafeArea 处理。
Widget _shortRailPageBody(Widget child) =>
    SafeArea(top: true, bottom: false, left: false, right: false, child: child);
