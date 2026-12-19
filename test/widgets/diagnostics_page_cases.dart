import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:molia/domain/models/diagnostics.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/diagnostics_checks_page.dart';
import 'package:molia/pages/diagnostics_log_page.dart';
import 'package:molia/pages/diagnostics_page.dart';
import 'package:molia/providers/diagnostics_provider.dart';
import 'package:molia/services/diagnostics/diagnostics_bundle.dart';
import 'package:molia/services/diagnostics/diagnostics_export.dart';
import 'package:molia/services/diagnostics/diagnostics_runner.dart';
import 'package:molia/services/diagnostics/diagnostics_service.dart';
import 'package:molia/services/diagnostics/diagnostics_session_store.dart';
import 'package:molia/services/diagnostics/failure_ring_buffer.dart';
import 'package:molia/services/diagnostics/log_tail_reader.dart';
import 'package:molia/services/diagnostics/resolve_metrics.dart';
import 'package:molia/services/notification_service.dart';
import 'package:molia/widgets/diagnostics/diagnostics_attention_detail.dart';

import '../support/fake_save_as.dart';
import '../support/notification_recorder.dart';
import '../support/provider_test_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('打开页面不自动检查、不读日志，没有顶栏重复复制按钮', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    expect(find.text('还没有检查'), findsWidgets);
    expect(find.byKey(const Key('diagnosticsPrimaryAction')), findsOneWidget);
    expect(find.byType(M3EButton), findsOneWidget, reason: '页面只留一个主按钮');
    expect(
      find.byKey(const Key('diagnosticsCopyReportAction')),
      findsNothing,
      reason: '顶栏不再重复放复制按钮',
    );
    expect(find.text('本次运行'), findsNothing);
    expect(find.text('需要处理'), findsOneWidget);
    expect(find.text('日志与导出'), findsOneWidget);
    expect(harness.runner.runs, isEmpty);
    expect(harness.runner.current, isNull);
    expect(harness.logReader.reads, 0, reason: '打开页面不自动扫日志');

    // 正常 / 未检查时「需要处理」只占紧凑结果，不铺空态。
    expect(find.byKey(const Key('diagnosticsNoAttention')), findsOneWidget);
    expect(find.byKey(const Key('diagnosticsAllChecksItem')), findsOneWidget);
  });

  testWidgets('检查中显示运行态，完成后给出正常结论与紧凑结果', (tester) async {
    final check = _DeferredCheck();
    final harness = await _Harness.create(checks: [check]);
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
    await tester.pump();
    await tester.pump();
    expect(find.text('正在检查…'), findsWidgets);

    check.release();
    await _finishChecks(tester, harness);
    await tester.pumpAndSettle();
    expect(find.text('一切正常'), findsWidgets);
    expect(find.textContaining('最近检查'), findsWidgets);
    expect(find.byKey(const Key('diagnosticsNoAttention')), findsOneWidget);
  });

  testWidgets('全部跳过时摘要与需要处理都回到未检查，不给一切正常结论', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final harness = await _Harness.create(checks: [_SkippedCheck()]);
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);
    await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
    await _finishChecks(tester, harness);
    await tester.pumpAndSettle();

    expect(find.text(l10n.diagnosticsSummaryOk), findsNothing);
    expect(find.text('一切正常'), findsNothing);
    expect(find.text(l10n.diagnosticsSummaryNotChecked), findsWidgets);
    expect(find.text(l10n.diagnosticsSummaryAllSkippedHint), findsOneWidget);
    final compact = find.byKey(const Key('diagnosticsNoAttention'));
    expect(compact, findsOneWidget);
    expect(
      find.descendant(
        of: compact,
        matching: find.byIcon(Icons.info_outline_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: compact,
        matching: find.byIcon(Icons.check_circle_outline_rounded),
      ),
      findsNothing,
      reason: '全跳过不是正常结论，不显示勾选图标',
    );
  });

  testWidgets('失败优先于警告出现在摘要', (tester) async {
    final harness = await _Harness.create(
      checks: [
        _ResultCheck(
          key: DiagnosticCheckId.sourceEngine,
          group: DiagnosticCheckGroup.sources,
          status: DiagnosticCheckStatus.failed,
          failure: const HealthFailure(
            kind: FailureKind.scriptError,
            retryable: true,
          ),
        ),
        _ResultCheck(
          key: DiagnosticCheckId.databaseSchema,
          group: DiagnosticCheckGroup.storage,
          status: DiagnosticCheckStatus.warning,
          stableValue: '12/14',
        ),
      ],
    );
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
    await _finishChecks(tester, harness);
    await tester.pumpAndSettle();
    expect(find.text('1 项需要处理'), findsOneWidget);

    final warningOnly = await _Harness.create(
      checks: [
        _ResultCheck(
          key: DiagnosticCheckId.databaseSchema,
          group: DiagnosticCheckGroup.storage,
          status: DiagnosticCheckStatus.warning,
          stableValue: '12/14',
        ),
      ],
    );
    addTearDown(warningOnly.dispose);
    await _pumpPage(tester, warningOnly);
    await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
    await _finishChecks(tester, warningOnly);
    await tester.pumpAndSettle();
    expect(find.text('1 项需要注意'), findsOneWidget);
  });

  testWidgets('首屏只展示失败 / 警告；全部检查结果按五域只读列出并可看详情', (tester) async {
    final harness = await _Harness.create(
      checks: [
        _ResultCheck(
          key: DiagnosticCheckId.appVersion,
          group: DiagnosticCheckGroup.app,
          status: DiagnosticCheckStatus.ok,
          stableValue: '9.9.9',
        ),
        _ChannelCheck(),
        _ResultCheck(
          key: DiagnosticCheckId.audioBackend,
          group: DiagnosticCheckGroup.playback,
          status: DiagnosticCheckStatus.skipped,
          stableValue: 'not_desktop',
        ),
        _ResultCheck(
          key: DiagnosticCheckId.databaseSchema,
          group: DiagnosticCheckGroup.storage,
          status: DiagnosticCheckStatus.warning,
          stableValue: '12/14',
        ),
        _ResultCheck(
          key: DiagnosticCheckId.biliAccount,
          group: DiagnosticCheckGroup.sync,
          status: DiagnosticCheckStatus.failed,
          failure: const HealthFailure(kind: FailureKind.unauthorized),
        ),
      ],
    );
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
    await _finishChecks(tester, harness);
    await tester.pumpAndSettle();

    // 首屏只留失败 / 警告，正常渠道、正常 / 跳过项不在首屏铺开。
    expect(
      find.byKey(const ValueKey('diagnosticsAttentionRow-check-kw')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('diagnosticsAttentionRow-check-appVersion')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('diagnosticsAttentionRow-check-databaseSchema'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('diagnosticsAttentionRow-check-biliAccount')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('diagnosticsAllChecksItem')));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsChecksPage), findsOneWidget);
    expect(find.text('全部检查结果'), findsOneWidget);
    for (final group in const ['应用', '音源', '播放', '存储', '账号与同步']) {
      await tester.scrollUntilVisible(
        find.text(group),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(group), findsOneWidget);
    }

    // 正常渠道路径在全部结果里仍三步合并一行，可看详情。
    final channelRow = find.byKey(const ValueKey('diagnosticsCheckRow-kw'));
    await tester.scrollUntilVisible(
      channelRow,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('酷我 · 正常'), findsOneWidget);
    expect(find.textContaining('搜索：正常，10 毫秒'), findsOneWidget);
    await tester.tap(channelRow);
    await tester.pumpAndSettle();
    expect(find.text('检查详情'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('播放链接'), findsOneWidget);
    expect(find.text('播放流'), findsOneWidget);
    // 正常项详情只读，不给建议操作。
    expect(_actionRows(), findsNothing);
  });

  testWidgets('合并同渠道同原因的检查与最近问题，不重复生成行且保留次数与最近时间', (tester) async {
    final harness = await _Harness.create(
      checks: [
        _ChannelCheck(
          status: DiagnosticCheckStatus.failed,
          failure: const HealthFailure(
            kind: FailureKind.network,
            retryable: true,
          ),
        ),
      ],
    );
    addTearDown(harness.dispose);
    for (var i = 0; i < 2; i++) {
      harness.service.recordFailure(
        failure: const SourceFailure(kind: FailureKind.network, message: ''),
        channelKey: 'kw',
        channelDisplayName: '酷我',
      );
    }
    await _pumpPage(tester, harness);
    await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
    await _finishChecks(tester, harness);
    await tester.pumpAndSettle();

    final merged = find.byKey(
      const ValueKey('diagnosticsAttentionRow-check-kw'),
    );
    expect(merged, findsOneWidget);
    expect(
      find.byKey(const ValueKey('diagnosticsAttentionRow-issue-kw-network')),
      findsNothing,
      reason: '已并入失败检查的最近问题不再生成第二行',
    );
    expect(find.text('酷我 · 失败'), findsOneWidget);
    expect(find.textContaining('网络问题'), findsOneWidget);
    expect(find.textContaining('2 次'), findsOneWidget);
    expect(find.textContaining('最近'), findsWidgets);

    await tester.tap(merged);
    await tester.pumpAndSettle();
    expect(find.text('检查详情'), findsOneWidget);
    expect(find.text('问题时间次数与建议'), findsNothing);
    expect(find.text('首次'), findsOneWidget);
    expect(find.text('最近'), findsOneWidget);
    expect(find.text('可能原因与建议'), findsOneWidget);
    expect(_actionRows(), findsOneWidget);
    expect(find.byKey(const Key('diagnosticsCheckRetry')), findsNothing);
    expect(find.byKey(const Key('diagnosticsCheckCopyDetails')), findsNothing);
    expect(
      find.byKey(const ValueKey('diagnosticsDetailAction-openSources')),
      findsOneWidget,
    );
  });

  testWidgets('没有对应检查的最近问题单独列出；无问题不留大块空态', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    for (var i = 0; i < 2; i++) {
      harness.service.recordFailure(
        failure: const SourceFailure(kind: FailureKind.network, message: ''),
        channelKey: 'kw',
        channelDisplayName: '酷我',
      );
    }
    await _pumpPage(tester, harness);

    final issueRow = find.byKey(
      const ValueKey('diagnosticsAttentionRow-issue-kw-network'),
    );
    expect(issueRow, findsOneWidget);
    expect(find.text('酷我 · 网络问题'), findsOneWidget);
    expect(find.textContaining('2 次'), findsOneWidget);
    expect(find.text('还没有记录到问题'), findsNothing);

    await tester.tap(issueRow);
    await tester.pumpAndSettle();
    expect(find.text('问题详情'), findsOneWidget);
    expect(find.text('渠道'), findsOneWidget);
    expect(find.text('网络问题'), findsWidgets);
    expect(find.text('可能原因与建议'), findsOneWidget);
    expect(_actionRows(), findsOneWidget);
    expect(find.byKey(const Key('diagnosticsIssueRecheck')), findsNothing);
    expect(find.byKey(const Key('diagnosticsIssueCopyDetails')), findsNothing);
  });

  testWidgets('详情只保留一个按类型的主操作，先关弹层再跳转', (tester) async {
    final harness = await _Harness.create(restartEngine: () async => true);
    addTearDown(harness.dispose);
    final row = buildDiagnosticCheckGroups([
      DiagnosticCheckResult(
        id: DiagnosticCheckId.sourceEngine,
        group: DiagnosticCheckGroup.sources,
        status: DiagnosticCheckStatus.failed,
        at: DateTime(2026, 11, 23, 10),
        failure: const HealthFailure(
          kind: FailureKind.scriptError,
          retryable: true,
        ),
      ),
    ]).single.rows.single;
    final item = DiagnosticAttentionItem(check: row);

    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scope = ProviderTestScope();
    scope.put<DiagnosticsProvider>(harness.provider);
    scope.put<NotificationService>(harness.notifications);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: M3EButton.filled(
                  onPressed: () => showDiagnosticsAttentionDetail(
                    context,
                    provider: harness.provider,
                    item: item,
                    action: item.suggestedAction,
                    onOpenSources: () {},
                    onOpenAccount: () {},
                    onOpenSync: () {},
                    onOpenNotifications: () {},
                    onOpenLogs: () {},
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('检查详情'), findsOneWidget);
    expect(_actionRows(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('diagnosticsDetailAction-restartEngine')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(
      find.byKey(const ValueKey('diagnosticsDetailAction-restartEngine')),
    );
    await tester.pumpAndSettle();
    expect(harness.restartCalls, 1);
    expect(harness.notifications.last, '音源引擎已重启');
  });

  testWidgets('渠道项详情的主操作打开音源设置，窄屏不溢出', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final row = buildDiagnosticCheckGroups([
      DiagnosticCheckResult(
        id: DiagnosticCheckId.channelSearch,
        group: DiagnosticCheckGroup.sources,
        status: DiagnosticCheckStatus.failed,
        at: DateTime(2026, 11, 23, 10),
        latencyMs: 12,
        channelKey: 'kw',
        channelDisplayName: '酷我',
        failure: const HealthFailure(kind: FailureKind.network),
      ),
    ]).single.rows.single;
    final item = DiagnosticAttentionItem(check: row);
    var opened = false;

    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scope = ProviderTestScope();
    scope.put<DiagnosticsProvider>(harness.provider);
    scope.put<NotificationService>(harness.notifications);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: M3EButton.filled(
                  onPressed: () => showDiagnosticsAttentionDetail(
                    context,
                    provider: harness.provider,
                    item: item,
                    action: item.suggestedAction,
                    onOpenSources: () => opened = true,
                    onOpenAccount: () {},
                    onOpenSync: () {},
                    onOpenNotifications: () {},
                    onOpenLogs: () {},
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('检查详情'), findsOneWidget);
    expect(_actionRows(), findsOneWidget);
    expect(tester.takeException(), isNull);

    final action = find.byKey(
      const ValueKey('diagnosticsDetailAction-openSources'),
    );
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(opened, isTrue);
    expect(find.text('检查详情'), findsNothing);
  });

  testWidgets('日志入口只显示两行；导出打开统一弹层并覆盖预览 / 复制 / 保存 / 分享', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    // 首屏不再有独立预览 / 复制 / 保存 / 分享 / 报告问题 / 打开日志目录 / 应用信息行。
    for (final key in const [
      'diagnosticsPreviewReport',
      'diagnosticsSaveReport',
      'diagnosticsShareReport',
      'diagnosticsReportIssue',
      'diagnosticsOpenLogDirectory',
      'diagnosticsCopyReportAction',
    ]) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    expect(find.byKey(const Key('diagnosticsViewLogs')), findsOneWidget);
    expect(find.byKey(const Key('diagnosticsExportItem')), findsOneWidget);

    await tester.tap(find.byKey(const Key('diagnosticsExportItem')));
    await tester.pumpAndSettle();
    expect(find.text('导出诊断信息'), findsWidgets);
    expect(find.textContaining('Molia 9.9.9（构建 42）· linux'), findsOneWidget);
    expect(find.textContaining('diagnostics text'), findsOneWidget);
    final dialog = find.byType(M3EDialog);
    expect(
      find.descendant(of: dialog, matching: find.textContaining('不会自动上传')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('歌名和本地路径')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('64 KB')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('128 KB')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('20 MB')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('diagnosticsReportCopy')));
    await tester.pumpAndSettle();
    expect(harness.copied.last, 'diagnostics text');
    expect(harness.notifications.last, '报告已复制');
    expect(
      harness.builder.textMaxBytes,
      contains(diagnosticsReportPreviewMaxBytes),
    );
    expect(harness.builder.textMaxBytes, contains(diagnosticsCopyMaxBytes));

    await tester.tap(find.byKey(const Key('diagnosticsReportSave')));
    await tester.pumpAndSettle();
    expect(harness.saveAs.saves, hasLength(1));
    expect(harness.saveAs.saves.single.relativeDir, 'exports');
    expect(harness.notifications.last, isNotEmpty);
    expect(
      harness.builder.bytesMaxBytes,
      contains(defaultDiagnosticsBundleMaxBytes),
    );

    await tester.tap(find.byKey(const Key('diagnosticsReportShare')));
    await tester.pumpAndSettle();
    expect(harness.shared, hasLength(1));
    expect(harness.notifications.last, '报告已交给系统分享');
  });

  testWidgets('导出弹层在 360 宽不溢出，复制主按钮常驻 actions', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness, size: const Size(360, 800));

    final exportItem = find.byKey(const Key('diagnosticsExportItem'));
    await tester.scrollUntilVisible(
      exportItem,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(exportItem);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final dialog = find.byType(M3EDialog);
    final copy = find.descendant(
      of: dialog,
      matching: find.byKey(const Key('diagnosticsReportCopy')),
    );
    expect(copy, findsOneWidget);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(harness.copied.last, 'diagnostics text');
    expect(tester.takeException(), isNull);
  });

  testWidgets('在 GitHub 反馈问题先复制报告再打开模板，URL 不带报告正文', (tester) async {
    final opened = <Uri>[];
    final harness = await _Harness.create(
      openExternal: (uri) async {
        opened.add(uri);
        return true;
      },
    );
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);
    await tester.tap(find.byKey(const Key('diagnosticsExportItem')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('diagnosticsReportIssue')));
    await tester.pumpAndSettle();

    expect(harness.copied.single, 'diagnostics text');
    expect(opened.single.host, 'github.com');
    expect(opened.single.path, '/StillMisty/molia/issues/new');
    expect(opened.single.queryParameters['title'], contains('9.9.9'));
    expect(opened.single.queryParameters['title'], contains('linux'));
    expect(opened.single.queryParameters['body'], contains('What happened'));
    expect(opened.single.query, isNot(contains('diagnostics')));
    expect(harness.notifications.last, '报告已复制，已打开 GitHub 新建 issue 页面。');
  });

  testWidgets('反馈问题三态提示：复制失败不打开，打开失败给类型化提示', (tester) async {
    final opened = <Uri>[];
    final failCopy = await _Harness.create(
      copyFails: true,
      openExternal: (uri) async {
        opened.add(uri);
        return true;
      },
    );
    addTearDown(failCopy.dispose);
    await _pumpPage(tester, failCopy);
    await tester.tap(find.byKey(const Key('diagnosticsExportItem')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('diagnosticsReportIssue')));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(failCopy.notifications.last, '复制失败，请重试');

    final failOpen = await _Harness.create(
      openExternal: (uri) async {
        opened.add(uri);
        return false;
      },
    );
    addTearDown(failOpen.dispose);
    await _pumpPage(tester, failOpen);
    await tester.tap(find.byKey(const Key('diagnosticsExportItem')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('diagnosticsReportIssue')));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(failOpen.copied.single, 'diagnostics text');
    expect(failOpen.notifications.last, '报告已复制，但打不开 GitHub 页面。');
  });

  testWidgets('异常退出在摘要提醒并可查看日志；打开页面仍不自动扫日志', (tester) async {
    final harness = await _Harness.create(abnormalExit: true);
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    expect(find.textContaining('上次可能异常退出'), findsOneWidget);
    expect(harness.logReader.reads, 0);
    final openLogs = find.byKey(const Key('diagnosticsSummaryOpenLogs'));
    await tester.scrollUntilVisible(
      openLogs,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(openLogs);
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsLogPage), findsOneWidget);
    expect(harness.logReader.reads, 1);
  });

  testWidgets('日志行状态与最近时间 → 日志子页', (tester) async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await _pumpPage(tester, harness);

    final logsRow = find.byKey(const Key('diagnosticsViewLogs'));
    await tester.scrollUntilVisible(
      logsRow,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('已停止'), findsOneWidget);
    await tester.tap(logsRow);
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsLogPage), findsOneWidget);
    expect(harness.logReader.reads, 1);
  });

  testWidgets('360 / 640 宽度不出现布局溢出', (tester) async {
    for (final size in const [Size(360, 800), Size(640, 900)]) {
      final harness = await _Harness.create(
        checks: [
          _ChannelCheck(),
          _ResultCheck(
            key: DiagnosticCheckId.databaseSchema,
            group: DiagnosticCheckGroup.storage,
            status: DiagnosticCheckStatus.warning,
            stableValue: '12/14',
          ),
        ],
      );
      addTearDown(harness.dispose);
      await _pumpPage(tester, harness, size: size);
      await tester.tap(find.byKey(const Key('diagnosticsPrimaryAction')));
      await _finishChecks(tester, harness);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '宽度 ${size.width}');
    }
  });
}

Finder _actionRows() => find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith(
        'diagnosticsDetailAction-',
      ),
);

Future<void> _pumpPage(
  WidgetTester tester,
  _Harness harness, {
  Size size = const Size(1100, 1400),
}) async {
  // 同一测试里换 provider 时先卸载旧页面，避免 State 继续读旧 provider。
  await tester.pumpWidget(const SizedBox.shrink());
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final scope = ProviderTestScope();
  scope.put<DiagnosticsProvider>(harness.provider);
  scope.put<NotificationService>(harness.notifications);
  await tester.pumpWidget(
    scope.wrap(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [Locale('zh')],
        home: const DiagnosticsPage(),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _finishChecks(WidgetTester tester, _Harness harness) async {
  await tester.runAsync(() => harness.runner.idle);
  await tester.pump();
  await tester.pump();
}

class _Harness {
  _Harness({
    required this.service,
    required this.runner,
    required this.provider,
    required this.saveAs,
    required this.builder,
    required this.logReader,
    required this.copied,
    required this.shared,
    required this.notifications,
    required this.restartEvents,
  });

  final DiagnosticsService service;
  final DiagnosticsRunner runner;
  final DiagnosticsProvider provider;
  final FakeSaveAs saveAs;
  final _FakeBuilder builder;
  final _FakeLogReader logReader;
  final List<String> copied;
  final List<String> shared;
  final RecordingNotificationService notifications;
  final List<void> restartEvents;

  int get restartCalls => restartEvents.length;

  static Future<_Harness> create({
    List<DiagnosticCheck> checks = const [],
    Future<bool> Function(Uri uri)? openExternal,
    bool copyFails = false,
    bool abnormalExit = false,
    Future<bool> Function()? restartEngine,
  }) async {
    DiagnosticSessionTracker? tracker;
    if (abnormalExit) {
      // 模拟上一进程停在前台未正常关闭。
      await DiagnosticSessionTracker(
        now: () => DateTime(2026, 11, 23, 10),
        version: () async => '9.9.8',
      ).start();
      tracker = DiagnosticSessionTracker(
        now: () => DateTime(2026, 11, 23, 11),
        version: () async => '9.9.9',
      );
      await tracker.start();
    }
    final service = DiagnosticsService(
      failures: FailureRingBuffer(),
      metrics: ResolveMetrics(),
      session: tracker,
    );
    final runner = DiagnosticsRunner(checks: checks);
    service.attachRunner(runner);
    final copied = <String>[];
    final shared = <String>[];
    final saveAs = FakeSaveAs();
    final builder = _FakeBuilder();
    final logReader = _FakeLogReader();
    final restartEventLog = <void>[];
    final provider = DiagnosticsProvider(
      service: service,
      builder: builder,
      saveAs: saveAs,
      appInfo: () async => const DiagnosticsAppInfo(
        version: '9.9.9',
        buildNumber: '42',
        platform: 'linux',
      ),
      logReader: logReader,
      copyText: (text) async {
        if (copyFails) throw StateError('copy failed');
        copied.add(text);
      },
      shareFile: (path) async => shared.add(path),
      writeTempFile: (name, bytes) async => '/tmp/$name',
      deleteTempFile: (_) async {},
      openExternal: openExternal,
      restartEngine: restartEngine == null
          ? null
          : () async {
              restartEventLog.add(null);
              return restartEngine();
            },
    );
    return _Harness(
      service: service,
      runner: runner,
      provider: provider,
      saveAs: saveAs,
      builder: builder,
      logReader: logReader,
      copied: copied,
      shared: shared,
      notifications: RecordingNotificationService(),
      restartEvents: restartEventLog,
    );
  }

  Future<void> dispose() async {
    provider.dispose();
    await service.dispose();
  }
}

class _FakeBuilder implements DiagnosticsBundleBuilder {
  final List<int> textMaxBytes = [];
  final List<int> bytesMaxBytes = [];

  @override
  Future<Uint8List> buildBytes({
    double? screenWidth,
    double? screenHeight,
    double? devicePixelRatio,
    int maxBytes = defaultDiagnosticsBundleMaxBytes,
  }) async {
    bytesMaxBytes.add(maxBytes);
    return Uint8List.fromList(utf8.encode('diagnostics text'));
  }

  @override
  Future<String> buildText({
    double? screenWidth,
    double? screenHeight,
    double? devicePixelRatio,
    int maxBytes = defaultDiagnosticsBundleMaxBytes,
  }) async {
    textMaxBytes.add(maxBytes);
    return 'diagnostics text';
  }

  @override
  String suggestedFileName([DateTime? at]) => 'molia_diagnostics_test.txt';
}

class _DeferredCheck implements DiagnosticCheck {
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  DiagnosticCheckId get key => DiagnosticCheckId.appVersion;

  @override
  DiagnosticCheckGroup get group => DiagnosticCheckGroup.app;

  @override
  bool get requiresNetwork => false;

  @override
  Future<void> run(DiagnosticCheckContext context) async {
    await _gate.future;
    context.addResult(
      DiagnosticCheckResult(
        id: key,
        group: group,
        status: DiagnosticCheckStatus.ok,
        at: context.now(),
        stableValue: '9.9.9',
      ),
    );
  }
}

class _ResultCheck implements DiagnosticCheck {
  _ResultCheck({
    required this.key,
    required this.group,
    required this.status,
    this.stableValue,
    this.failure,
  });

  @override
  final DiagnosticCheckId key;

  @override
  final DiagnosticCheckGroup group;

  final DiagnosticCheckStatus status;
  final String? stableValue;
  final HealthFailure? failure;

  @override
  bool get requiresNetwork => false;

  @override
  Future<void> run(DiagnosticCheckContext context) async {
    context.addResult(
      DiagnosticCheckResult(
        id: key,
        group: group,
        status: status,
        at: context.now(),
        stableValue: stableValue,
        failure: failure,
      ),
    );
  }
}

class _ChannelCheck implements DiagnosticCheck {
  _ChannelCheck({this.status = DiagnosticCheckStatus.ok, this.failure});

  final DiagnosticCheckStatus status;
  final HealthFailure? failure;

  @override
  DiagnosticCheckId get key => DiagnosticCheckId.channelSearch;

  @override
  DiagnosticCheckGroup get group => DiagnosticCheckGroup.sources;

  @override
  bool get requiresNetwork => false;

  @override
  Future<void> run(DiagnosticCheckContext context) async {
    final at = context.now();
    for (final (id, latency) in const [
      (DiagnosticCheckId.channelSearch, 10),
      (DiagnosticCheckId.channelResolve, 20),
      (DiagnosticCheckId.channelStream, 30),
    ]) {
      final failed =
          status != DiagnosticCheckStatus.ok &&
          id == DiagnosticCheckId.channelSearch;
      context.addResult(
        DiagnosticCheckResult(
          id: id,
          group: group,
          status: failed ? status : DiagnosticCheckStatus.ok,
          at: at,
          latencyMs: latency,
          channelKey: 'kw',
          channelDisplayName: '酷我',
          failure: failed ? failure : null,
        ),
      );
    }
  }
}

class _FakeLogReader extends LogTailReader {
  _FakeLogReader()
    : super(directory: () async => Directory('/tmp/molia-diagnostics-test'));

  int reads = 0;

  @override
  Future<List<DiagnosticLogEntry>> read() async {
    reads++;
    return const [];
  }
}

class _SkippedCheck implements DiagnosticCheck {
  @override
  DiagnosticCheckId get key => DiagnosticCheckId.databaseSchema;

  @override
  DiagnosticCheckGroup get group => DiagnosticCheckGroup.storage;

  @override
  bool get requiresNetwork => false;

  @override
  Future<void> run(DiagnosticCheckContext context) async {
    context.addResult(
      DiagnosticCheckResult(
        id: key,
        group: group,
        status: DiagnosticCheckStatus.skipped,
        at: context.now(),
        stableValue: 'unknown',
      ),
    );
  }
}
