import 'package:flutter_test/flutter_test.dart';
import 'package:molia/app/shell/shell_page_layer_presentation.dart';
import 'package:molia/app/shell/shell_presentation.dart';
import 'package:molia/domain/models/shell_destination.dart';

/// `ShellPresentation` 的接口级用例：不挂载 `MyApp`、不 pump 壳层帧。
///
/// 覆盖 ADR-0039 的判定矩阵——目的地回退 / 恢复、顶栏播放条可见性、展开
/// 守卫、返回层级与页面淡入淡出纯函数。行为若在这些用例里变了，说明改到了
/// 壳层的决策语义，而不是渲染细节。
void main() {
  const nowPlaying = ShellDestination.nowPlaying;
  const favorites = ShellDestination.favorites;
  const library = ShellDestination.library;

  ShellPresentation build({
    ShellDestination selected = favorites,
    List<ShellDestination>? visible,
  }) => ShellPresentation(
    initialDestination: selected,
    visibleDestinations: visible ?? ShellDestination.values,
  );

  group('目的地解析', () {
    test('选中项被隐藏时回退首个可见项，恢复后回到原选中项', () {
      final presentation = build(selected: favorites);
      expect(presentation.state.effectiveDestination, favorites);
      expect(presentation.state.selectedIndex, 1);

      // 隐藏收藏（同步应用远端导航设置）：有效项回退到首个可见项，
      // 存储的选中项不能被改写——否则恢复后回不来。
      expect(presentation.syncVisibility([nowPlaying, library]), isTrue);
      expect(presentation.state.effectiveDestination, nowPlaying);
      expect(presentation.state.selectedDestination, favorites);
      expect(presentation.state.previousDestination, favorites);
      expect(presentation.state.selectedIndex, 0);

      // 同一份可见集合重复同步不算变化（不触发壳层的 morph 对齐）。
      expect(presentation.syncVisibility([nowPlaying, library]), isFalse);

      // 重新可见：原选中项天然恢复。
      expect(
        presentation.syncVisibility([nowPlaying, favorites, library]),
        isTrue,
      );
      expect(presentation.state.effectiveDestination, favorites);
      expect(presentation.state.selectedIndex, 1);
    });

    test('切页只接受可见且不同的目的地，并记录上一页', () {
      final presentation = build(selected: favorites);
      expect(presentation.select(library), isTrue);
      expect(presentation.state.effectiveDestination, library);
      expect(presentation.state.previousDestination, favorites);

      // 重复选中当前页不是切页（壳层据此走重复点击 / 展开语义）。
      expect(presentation.select(library), isFalse);
      expect(presentation.state.previousDestination, favorites);

      presentation.syncVisibility([nowPlaying, favorites]);
      expect(presentation.state.effectiveDestination, nowPlaying);
      // 隐藏目的地不参与导航，也不能改写上一页。
      expect(presentation.select(library), isFalse);
      expect(presentation.state.previousDestination, favorites);
      expect(presentation.state.isVisible(library), isFalse);
    });

    test('空可见集合按存储选中项兜底', () {
      final presentation = build(selected: favorites);
      presentation.syncVisibility(const []);
      expect(presentation.state.effectiveDestination, favorites);
      expect(presentation.state.selectedIndex, -1);
    });
  });

  group('顶栏播放条', () {
    test('(播放页/其它) × (可收起/不可) × (展开/收起) 矩阵', () {
      final cases =
          <
            ({
              String name,
              ShellDestination destination,
              bool miniCapable,
              bool expanded,
              bool showsPlayerBar,
            })
          >[
            (
              name: '其它页 + 无收起态 + 收起',
              destination: favorites,
              miniCapable: false,
              expanded: false,
              showsPlayerBar: true,
            ),
            (
              name: '其它页 + 无收起态 + 展开',
              destination: favorites,
              miniCapable: false,
              expanded: true,
              showsPlayerBar: true,
            ),
            (
              name: '其它页 + 可收起 + 收起',
              destination: library,
              miniCapable: true,
              expanded: false,
              showsPlayerBar: true,
            ),
            (
              name: '其它页 + 可收起 + 展开',
              destination: library,
              miniCapable: true,
              expanded: true,
              showsPlayerBar: true,
            ),
            (
              name: '播放页 + 可收起 + 收起（唯一迷你播放器）',
              destination: nowPlaying,
              miniCapable: true,
              expanded: false,
              showsPlayerBar: true,
            ),
            (
              name: '播放页 + 可收起 + 展开（让位品牌位）',
              destination: nowPlaying,
              miniCapable: true,
              expanded: true,
              showsPlayerBar: false,
            ),
            (
              name: '播放页 + 无收起态 + 收起（桌面 / 宽版式）',
              destination: nowPlaying,
              miniCapable: false,
              expanded: false,
              showsPlayerBar: false,
            ),
            (
              name: '播放页 + 无收起态 + 展开',
              destination: nowPlaying,
              miniCapable: false,
              expanded: true,
              showsPlayerBar: false,
            ),
          ];

      for (final testCase in cases) {
        final presentation = build(selected: testCase.destination);
        presentation
          ..setMiniCapable(testCase.miniCapable)
          ..setExpanded(testCase.expanded);
        expect(
          presentation.state.showsPlayerBar,
          testCase.showsPlayerBar,
          reason: testCase.name,
        );
      }
    });
  });

  group('展开守卫', () {
    test('播放页 + 可收起即接受请求（共享封面飞行中不锁按钮）', () {
      final presentation = build(selected: nowPlaying);
      presentation.setMiniCapable(true);
      expect(
        presentation.state.expansionVerdict,
        ShellExpansionVerdict.accepted,
      );

      presentation.setFlightInProgress(true);
      expect(
        presentation.state.expansionVerdict,
        ShellExpansionVerdict.accepted,
        reason: '飞行中的反向切换由壳层取消旧飞行并重起，不能靠守卫忽略点击',
      );
      expect(presentation.state.flightInProgress, isTrue);
      presentation.setFlightInProgress(false);
      expect(
        presentation.state.expansionVerdict,
        ShellExpansionVerdict.accepted,
      );
    });

    test('不在播放页优先于布局能力与飞行', () {
      final presentation = build(selected: favorites);
      presentation
        ..setMiniCapable(true)
        ..setFlightInProgress(true);
      expect(
        presentation.state.expansionVerdict,
        ShellExpansionVerdict.notOnPlayerPage,
      );
    });

    test('没有收起态时拒绝（桌面 / 宽版式）', () {
      final presentation = build(selected: nowPlaying);
      expect(
        presentation.state.expansionVerdict,
        ShellExpansionVerdict.layoutCannotCollapse,
      );
    });

    test('只有展开态 / 布局能力变化才通知，飞行状态不触发重建', () {
      final presentation = build(selected: nowPlaying);
      var notifications = 0;
      presentation.changes.addListener(() => notifications++);

      presentation.setExpanded(true);
      presentation.setExpanded(true);
      expect(notifications, 1, reason: '相同展开态不重复通知');
      presentation.setMiniCapable(true);
      expect(notifications, 2);
      presentation.setFlightInProgress(true);
      presentation.setFlightInProgress(false);
      expect(notifications, 2, reason: '飞行状态不参与渲染，不应 setState');
    });
  });

  group('返回层级', () {
    test('正常播放页 / 其它页 / 无收起态都不拦返回', () {
      // 正常播放页（歌词在下方）是播放 tab 的终态：返回交给系统退出。
      final normal = build(selected: nowPlaying);
      normal
        ..setMiniCapable(true)
        ..setExpanded(true);
      expect(normal.state.interceptsBack, isFalse);
      expect(normal.handleBack(pageClaimsBack: false), ShellBackIntent.exit);

      // 其它一级页即使残留展开态（异常顺序）也不拦：平级页返回即退出。
      final otherPage = build(selected: favorites);
      otherPage.setExpanded(true);
      expect(otherPage.state.interceptsBack, isFalse);
      expect(otherPage.handleBack(pageClaimsBack: false), ShellBackIntent.exit);

      // 桌面 / 宽版式没有歌词整页状态：残留的未展开态不能吞掉返回。
      final noCollapse = build(selected: nowPlaying);
      expect(noCollapse.state.interceptsBack, isFalse);
      expect(
        noCollapse.handleBack(pageClaimsBack: false),
        ShellBackIntent.exit,
      );
    });

    test('歌词整页先恢复完整播放页，页面级占用优先', () {
      final presentation = build(selected: nowPlaying);
      presentation.setMiniCapable(true);
      expect(presentation.state.interceptsBack, isTrue);
      expect(
        presentation.handleBack(pageClaimsBack: false),
        ShellBackIntent.restorePlayer,
      );

      // 页面级临时状态（多选 / 搜索 / 排序 / 弹层）接管时壳层让位。
      expect(
        presentation.handleBack(pageClaimsBack: true),
        ShellBackIntent.exit,
      );
    });
  });

  group('共享轴 X 页面呈现纯函数', () {
    test('稳态与隐藏页：不位移、只有选中页可见', () {
      expect(
        shellPageLayerPresentation(
          role: ShellPageLayerRole.current,
          progress: 0.5,
          travelSign: -1,
        ),
        (opacity: 1.0, offsetX: 0.0),
      );
      expect(
        shellPageLayerPresentation(
          role: ShellPageLayerRole.hidden,
          progress: 0.5,
          travelSign: -1,
        ),
        (opacity: 0.0, offsetX: 0.0),
      );
    });

    test('出发 / 目标页同向轻移视差，两端淡入淡出且不缩放', () {
      final startOut = shellPageLayerPresentation(
        role: ShellPageLayerRole.outgoing,
        progress: 0,
        travelSign: -1,
      );
      final startIn = shellPageLayerPresentation(
        role: ShellPageLayerRole.incoming,
        progress: 0,
        travelSign: -1,
      );
      expect(startOut, (opacity: 1.0, offsetX: 0.0));
      expect(startIn.opacity, 0.0);
      expect(startIn.offsetX, greaterThan(0), reason: '目标页从相反一侧入场');

      final midOut = shellPageLayerPresentation(
        role: ShellPageLayerRole.outgoing,
        progress: 0.4,
        travelSign: -1,
      );
      final midIn = shellPageLayerPresentation(
        role: ShellPageLayerRole.incoming,
        progress: 0.6,
        travelSign: -1,
      );
      expect(midOut.offsetX, lessThan(0), reason: '出发页沿运动方向左移');
      expect(
        midIn.offsetX,
        inExclusiveRange(0, startIn.offsetX),
        reason: '目标页从右侧同向（向左）靠近落点',
      );
      expect(midOut.opacity, inExclusiveRange(0.0, 1.0));
      expect(midIn.opacity, inExclusiveRange(0.0, 1.0));

      final endOut = shellPageLayerPresentation(
        role: ShellPageLayerRole.outgoing,
        progress: 1,
        travelSign: -1,
      );
      final endIn = shellPageLayerPresentation(
        role: ShellPageLayerRole.incoming,
        progress: 1,
        travelSign: -1,
      );
      expect(endOut, (opacity: 0.0, offsetX: -shellSharedAxisOffset));
      expect(endIn, (opacity: 1.0, offsetX: 0.0));
    });

    test('RTL 镜像方向；减弱动效只淡化不位移', () {
      final rtlNext = shellPageLayerPresentation(
        role: ShellPageLayerRole.outgoing,
        progress: 0.5,
        travelSign: 1,
      );
      expect(rtlNext.offsetX, greaterThan(0));

      final reduced = shellPageLayerPresentation(
        role: ShellPageLayerRole.incoming,
        progress: 0.5,
        travelSign: -1,
        reduceMotion: true,
      );
      expect(reduced.offsetX, 0.0);
      expect(reduced.opacity, 0.5);
    });
  });
}
