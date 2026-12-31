import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';

/// 平台播放量的本地化展示：小数值原样，万级以上按当前语言紧凑写法展示
/// （边界含 >=，单位与小数位由 locale 决定）。
String discoverPlayCountLabel(AppLocalizations l10n, int count) {
  final raw = count >= 10000
      ? NumberFormat.compact(locale: l10n.localeName).format(count)
      : '$count';
  return l10n.discoverPlayCount(raw);
}
