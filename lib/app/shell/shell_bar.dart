part of 'app_shell.dart';

/// 顶栏头部：左侧当前曲目封面（无封面回退音符图标），旁边歌名 + 作者。
///
/// 点击整条头部：不在播放页 → 进入并展开；已在播放页收起态 → 就地展开
/// （共享封面飞行由壳层统一发起）。播放页展开（或飞行中）时交叉淡出为
/// 应用图标 + 自定义应用名，不响应点击。
class _ShellBarHeader extends ConsumerWidget {
  const _ShellBarHeader({
    super.key,
    required this.morph,
    required this.reveal,
    required this.onOpenPlayer,
  });

  final PlayerMorphController morph;

  /// 曲目信息区入场进度（与播放/下一首按钮共用一根弹簧，见 [_BarHeaderReveal]）。
  final _BarHeaderReveal reveal;

  /// 进入播放页。点击区域覆盖封面 + 歌名整条：封面 40×40 仍达不到 48dp
  /// 的独立触控目标，也不符合迷你条「点哪都进播放页」的惯例。
  final VoidCallback onOpenPlayer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 无曲目标题时信息区本来就回退应用名，不做入场动画（避免同文案
    // 位移淡入与标题淡出叠影）。
    final hasTrackTitle = ref.watch(
      playbackProvider.select((provider) {
        final track = provider.snapshot.current;
        return track != null && track.title.isNotEmpty;
      }),
    );
    return ListenableBuilder(
      listenable: morph.changes,
      builder: (context, _) {
        final showTrack = !morph.state.barHeaderHidden;
        // 封面与歌名+作者两行文本等高（titleMedium 24 + labelSmall 16）。
        // 点击语义与 12dp 间距由摘要模块收口，这里只给封面槽叠加品牌标志。
        return NowPlayingSummary(
          onTap: showTrack ? onOpenPlayer : null,
          cover: SizedBox(
            width: ShellChrome.miniBarCoverSize,
            height: ShellChrome.miniBarCoverSize,
            child: Stack(
              fit: StackFit.expand,
              children: [
                NowPlayingCover.current(
                  size: ShellChrome.miniBarCoverSize,
                  flightKey: morph.barCoverKey,
                  hidden: !showTrack,
                ),
                AnimatedOpacity(
                  // 切歌信息出现时品牌标志瞬时让位（零时长不跑曲线）；回退时
                  // 短淡入，减弱动效下两端都硬切。
                  duration: effectDurationOf(
                    context,
                    showTrack ? Duration.zero : M3EMotion.short3,
                  ),
                  curve: M3EMotion.emphasizedDecelerate,
                  opacity: showTrack ? 0 : 1,
                  child: ColorFiltered(
                    // 同 MoliaMark：Image.color 在 Impeller 下会引入
                    // 1px 边缘杂线（见已知坑 19），用 ColorFiltered 着色。
                    colorFilter: ColorFilter.mode(
                      Theme.of(context).colorScheme.onSurface,
                      BlendMode.srcIn,
                    ),
                    child: Image.asset(
                      'assets/icons/adaptive_icon_monochrome.png',
                    ),
                  ),
                ),
              ],
            ),
          ),
          info: hasTrackTitle
              ? _BarHeaderTransition(reveal: reveal, showTrack: showTrack)
              : const NowPlayingAppTitle(),
        );
      },
    );
  }
}

/// 顶栏曲目信息区（歌名/作者 + 播放/下一首按钮）的共享入场进度。
///
/// 一根 expressive spatial 弹簧（800 / 0.6，轻微过冲，`snapToEnd` 落定精确
/// 吸附）从 0（隐藏）到 1（展示）；消费面把进度 clamp 到 0..1 后派生
/// 位移 / 缩放与透明度（effects 不过冲）。文本与按钮是两个兄弟子树，
/// 弹簧由壳层 State 持有后分别消费；快速连切靠 motor 中途重定向续接。
///
/// 订阅面直接是弹簧本身（逐帧高频通道，不进展示快照）：本类只做
/// `Listenable` 转发，不继承 `ChangeNotifier`。
class _BarHeaderReveal implements Listenable {
  _BarHeaderReveal({required TickerProvider vsync, required bool revealed})
    : _motion = SingleMotionController(
        motion: SpringMotion(M3EMotion.expressiveSpatialFast.toDescription()),
        vsync: vsync,
        initialValue: revealed ? 1 : 0,
      );

  final SingleMotionController _motion;

  /// 原始弹簧进度（可能短暂过冲 1；消费面自行 clamp）。
  double get progress => _motion.value;

  void setRevealed(bool value) => _motion.animateTo(value ? 1 : 0);

  @override
  void addListener(VoidCallback listener) => _motion.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _motion.removeListener(listener);

  void dispose() => _motion.dispose();
}

/// 顶栏文本区转场：歌名 + 作者作为一块整体入场（不错峰），应用名出场
/// 先行走短时长淡出（fade-through 先后节奏，消除两段文字长时间叠影）。
///
/// 入场方向（曲目信息）：expressive spatial 弹簧驱动 −6dp → 0 位移，
/// 透明度从同一根弹簧进度 clamp 0..1（spatial 与 effects 同帧耦合）。
/// 出场方向（应用名）：`short2` + `emphasizedAccelerate` 先走淡出
/// （effects 保持时长+曲线，不走弹簧）；减弱动效时直接跳变。
class _BarHeaderTransition extends StatelessWidget {
  const _BarHeaderTransition({required this.reveal, required this.showTrack});

  final _BarHeaderReveal reveal;

  /// true = 展示曲目信息（应用名出场中）。
  final bool showTrack;

  /// 入场横向位移幅度（dp）：4–8dp 区间，避免与封面飞行的零速度交接打架。
  static const double _offsetX = 6;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: reveal,
      builder: (context, _) {
        final t = reveal.progress.clamp(0.0, 1.0);
        // passthrough：两层文字都接收标题槽的紧宽度约束，长歌名 / 应用名
        // 在过渡期间也按可用宽省略，不把顶部 Row 撑出横向溢出。
        return Stack(
          alignment: Alignment.centerLeft,
          fit: StackFit.passthrough,
          children: [
            Transform.translate(
              offset: Offset(-_offsetX * (1 - t), 0),
              child: Opacity(
                opacity: t,
                child: const NowPlayingTrackText.bar(),
              ),
            ),
            AnimatedOpacity(
              // 出场先走（short2），入场稍慢（short3）：两段文字不错峰叠影。
              duration: effectDurationOf(
                context,
                showTrack ? M3EMotion.short2 : M3EMotion.short3,
              ),
              curve: showTrack
                  ? M3EMotion.emphasizedAccelerate
                  : M3EMotion.emphasizedDecelerate,
              opacity: showTrack ? 0 : 1,
              child: const NowPlayingAppTitle(),
            ),
          ],
        );
      },
    );
  }
}

/// 顶栏播放条的「播放/暂停」按钮：图标随播放态切换；无曲目（含冷启动
/// 恢复态）时禁用，与「下一首」同一契约。启用谓词 / 图标 / 标签 / 触感与
/// 命令都在共享传输模块，`select` 只订阅 hasTrack / 播放态，不触发整个
/// Shell 重建。
///
/// 顶栏唯一的高亮按钮（tonal）：一屏只留一个视觉重点，其余图标无底色。
/// 入场与歌名/作者共用同一根弹簧：0.92→1 缩放 pop + 透明度同步。
class _BarPlayPauseButton extends StatelessWidget {
  const _BarPlayPauseButton({super.key, required this.reveal});

  final _BarHeaderReveal reveal;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: reveal,
      builder: (context, _) => _BarRevealTransition(
        progress: reveal.progress,
        child: const PlaybackPlayPauseButton(
          variant: M3EIconButtonVariant.tonal,
        ),
      ),
    );
  }
}

/// 顶栏播放条的「下一首」按钮：无曲目（含冷启动恢复态）时禁用，
/// 避免空操作误导；订阅与命令收在共享传输模块，不触发整个 Shell 重建。
///
/// 无底色标准样式：顶栏唯一高亮留给旁边的播放/暂停。
/// 入场与播放/暂停按钮同一根弹簧（与歌名/作者同源）。
class _BarNextButton extends StatelessWidget {
  const _BarNextButton({super.key, required this.reveal});

  final _BarHeaderReveal reveal;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: reveal,
      builder: (context, _) => _BarRevealTransition(
        progress: reveal.progress,
        child: const PlaybackNextButton(),
      ),
    );
  }
}

/// 顶栏按钮的入场表现：缩放 0.92→1（幅度 ≤8%）+ 透明度同源 clamp 0..1。
/// 完全隐藏时不参与命中测试（flight 期间按钮已挂载但不可见）。
class _BarRevealTransition extends StatelessWidget {
  const _BarRevealTransition({required this.progress, required this.child});

  /// 原始弹簧进度（可能短暂过冲）。
  final double progress;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = progress.clamp(0.0, 1.0);
    return IgnorePointer(
      ignoring: t <= 0,
      child: Opacity(
        opacity: t,
        child: Transform.scale(scale: 0.92 + 0.08 * t, child: child),
      ),
    );
  }
}
