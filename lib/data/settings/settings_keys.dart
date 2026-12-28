/// 登记键总表：键名、同步类别、默认值、存放盒的唯一声明处。
///
/// 划分原则（与 ADR-0003 §5 一致）：
/// - **跟人走** → [SyncCategory.settings]：主题 / 语言 / 导航 / 歌词显示 /
///   默认播放模式 / 统计开关 / App 标题 / 海报样式 / AI 功能开关…；
/// - **音源** → [SyncCategory.sources]：渠道顺序、停用、默认音质、
///   any-listen 连接（LX 脚本本体由 ScriptSyncAdapter 处理）；
/// - **凭证** → [SyncCategory.credentials]：AI Key / any-listen token / B 站
///   登录，随快照加密传输（加入同步即互信，见 ADR-0003 / ADR-0016）；
/// - **设备相关项不登记**：省流模式、缓存策略、桌面歌词悬浮窗开关、全局字体、
///   AI 推荐历史、播放会话、曲库数据等 —— 只有一位消费者，留在各自模块。
///
/// 「一个键一个家」：键名字面量只准出现在本文件（另有 registry 读写与
/// reload 钩子），由 test/architecture/settings_key_literals_test.dart 扫描强制。
library;

import '../../domain/models/device_sync.dart';
import 'settings_key.dart';

// 跟人走：主题 / 外观
const kThemeMode = SettingsKey<String>(
  'theme_mode',
  'system',
  category: SyncCategory.settings,
);

/// 基础配色：默认壁纸（桌面优先壁纸图取色，其次系统强调色；都不可用时回退自定义种子色）。
const kColorBase = SettingsKey<String>(
  'color_base',
  'wallpaper',
  category: SyncCategory.settings,
);
const kFollowArtworkEnabled = SettingsKey<bool>(
  'follow_artwork_enabled',
  true,
  category: SyncCategory.settings,
);
const kPureBlackEnabled = SettingsKey<bool>(
  'pure_black_enabled',
  false,
  category: SyncCategory.settings,
);
const kSeedColor = SettingsKey<int>(
  'seed_color',
  0xFF2196F3,
  category: SyncCategory.settings,
);

// 跟人走：壳 / 语言 / 歌词显示 / 播放偏好
const kAppDisplayTitle = SettingsKey<String?>(
  'app_display_title',
  null,
  category: SyncCategory.settings,
);
const kSelectedLanguage = SettingsKey<String?>(
  'selected_language',
  null,
  category: SyncCategory.settings,
);

/// 导航定制（顺序 / 隐藏 / 首页）合并成一个 JSON：桌面 shared_preferences
/// 每次 set* 都重写整个偏好文件，三键写三次；合并后一次编辑只落盘一次。
const kShellNavLayout = SettingsKey<String>(
  'shell_nav_layout_v1',
  '',
  category: SyncCategory.settings,
);

// 旧版三键：只读兜底（升级后首次启动仍能恢复用户的导航定制），不再写入。
const kShellNavOrder = SettingsKey<List<String>>('shell_nav_order', [
  'library',
  'nowPlaying',
  'favorites',
], category: SyncCategory.settings);
const kShellNavHidden = SettingsKey<List<String>>(
  'shell_nav_hidden',
  <String>[],
  category: SyncCategory.settings,
);

/// 启动首页（跟人走，随设置同步）。值 = ShellDestination.name；非法值回退默认。
const kShellHomeDestination = SettingsKey<String>(
  'shell_home_destination',
  'nowPlaying',
  category: SyncCategory.settings,
);

/// 从其它一级页进入播放页时固定先显示歌词（跟人走，默认开）。
///
/// 播放页会记住上次停留的 tab（队列 / 歌词 / 信息）；从资料、收藏进入时
/// 用户的目标通常是「看当前播放」，而不是接着上次的半成品视图。
const kShellNowPlayingLyricsOnEnter = SettingsKey<bool>(
  'shell_now_playing_lyrics_on_enter',
  true,
  category: SyncCategory.settings,
);

/// 启动时恢复到上次停留的一级页（资料 / 播放 / 收藏，跟人走，默认开）。
///
/// 跟人走的是「是否恢复」这个意愿；具体停留在哪一页属于设备本地使用事实，
/// 记录在 `kShellLastDestinationKey`。关闭后按启动页偏好进入。
const kShellRestoreLastDestination = SettingsKey<bool>(
  'shell_restore_last_destination',
  true,
  category: SyncCategory.settings,
);

/// 移动底栏随主纵向滚动隐藏（跟人走，默认关）。
///
/// 只影响使用底栏的窄骨架；隐藏状态是临时 UI 状态，不落盘。
const kShellHideBottomBarOnScroll = SettingsKey<bool>(
  'shell_hide_bottom_bar_on_scroll',
  false,
  category: SyncCategory.settings,
);

/// 发现页当前渠道（跟人走）：`''` = 使用内置默认渠道。
///
/// 全局唯一的渠道偏好：同时决定热榜 / 歌单与搜索（搜索 tab / Ctrl+F 都只
/// 搜当前渠道）。
const kDiscoverChannelKey = SettingsKey<String>(
  'discover_channel_key',
  '',
  category: SyncCategory.settings,
);

/// 软件内快捷键总开关（窗口聚焦时生效；默认开）。
const kShortcutsEnabled = SettingsKey<bool>(
  'shortcuts_enabled',
  true,
  category: SyncCategory.settings,
);

/// 全局快捷键总开关（系统级热键，默认关：避免与系统/其它应用抢热键）。
const kGlobalShortcutsEnabled = SettingsKey<bool>(
  'global_shortcuts_enabled',
  false,
  category: SyncCategory.settings,
);

/// 软件内快捷键的自定义绑定（JSON：动作 → 组合；空串 = 全默认）。
const kShortcutBindings = SettingsKey<String>(
  'shortcut_bindings',
  '',
  category: SyncCategory.settings,
);

/// 全局快捷键的自定义绑定（同上）。
const kGlobalShortcutBindings = SettingsKey<String>(
  'global_shortcut_bindings',
  '',
  category: SyncCategory.settings,
);
const kDefaultPlayMode = SettingsKey<String>(
  'default_play_mode',
  'listLoop',
  category: SyncCategory.settings,
);

/// 启动时恢复上次播放（曲目 / 队列 / 进度）；关闭后冷启动不进入恢复态。
const kRestoreSessionEnabled = SettingsKey<bool>(
  'restore_session_enabled',
  true,
  category: SyncCategory.settings,
);

/// 其他应用播放声音时继续播放（设置 › 播放，默认开）。
///
/// 开启后 Android 忽略音频焦点丢失、iOS / macOS 用 `mixWithOthers` 混播；
/// 关闭后恢复「焦点丢失即暂停」（具体语义见 `playback/audio_focus_guard.dart`）。
const kPlayWithOtherApps = SettingsKey<bool>(
  'play_with_other_apps',
  true,
  category: SyncCategory.settings,
);
const kPlayStatisticsEnabled = SettingsKey<bool>(
  'play_statistics_enabled',
  true,
  category: SyncCategory.settings,
);
const kLyricsDisplaySettings = SettingsKey<String?>(
  'lyrics_display_settings_v1',
  null,
  category: SyncCategory.settings,
);

// 跟人走：海报样式（歌词海报 / 统计海报 / 年度报告共用）
//
// 三键此前只存本地 prefs，换设备或重装后样式丢失，也不进完整备份；海报是
// 用户显式调过的外观偏好，与「跟随应用字体」等设备能力无关，因此按跟人走
// 登记。字体族在目标设备缺失时由渲染层回退，不影响海报生成。
const kPosterColorSourceKey = SettingsKey<String>(
  'poster_color_source',
  'appTheme',
  category: SyncCategory.settings,
);
const kPosterSeedColor = SettingsKey<int>(
  'poster_seed_color',
  0xFF2196F3,
  category: SyncCategory.settings,
);

/// 海报字体覆盖：null = 跟随应用字体；空串 = 强制系统默认；其它 = 字体族名。
const kPosterFontFamily = SettingsKey<String?>(
  'poster_font_family',
  null,
  category: SyncCategory.settings,
);

// 跟人走：AI 推歌开关与偏好（连接信息见凭证区）
const kAiDjEnabled = SettingsKey<bool>(
  'ai_dj_enabled',
  false,
  category: SyncCategory.settings,
);

/// 推荐偏好（JSON：批次大小 / 自动补歌 / 风格 / 场景 / 发送范围 / 渠道…）。
const kAiDjPreferences = SettingsKey<String>(
  'ai_dj_preferences_v1',
  '',
  category: SyncCategory.settings,
);

/// 跨重启反馈记忆（JSON：不感兴趣 / 喜欢 / 种子）。
const kAiDjFeedbackMemory = SettingsKey<String>(
  'ai_dj_feedback_memory_v1',
  '',
  category: SyncCategory.settings,
);

// 跟人走：自动换源（播放失败后的自动行为）
const kSourceSwapAutoEnabled = SettingsKey<bool>(
  'source_swap_auto_enabled',
  true,
  category: SyncCategory.settings,
);

// 跟人走：资料库（加入收藏 / 列表的位置）

/// 新曲目加入收藏 / 自建列表时放的位置：`top` = 列表开头（默认），
/// `bottom` = 列表末尾。
const kLibraryAddPosition = SettingsKey<String>(
  'library_add_position',
  'top',
  category: SyncCategory.settings,
);

// 音源：LX 质量 / 顺序 / 停用与 any-listen 连接
const kLxDefaultQuality = SettingsKey<String>(
  'lx_default_quality',
  '320k',
  category: SyncCategory.sources,
);
const kLxSourceOrder = SettingsKey<List<String>>(
  'lx_source_order',
  <String>[],
  category: SyncCategory.sources,
);
const kLxChannelDisabled = SettingsKey<List<String>>(
  'lx_channel_disabled',
  <String>[],
  category: SyncCategory.sources,
);
const kAnyListenServerUrl = SettingsKey<String>(
  'any_listen_server_url',
  '',
  category: SyncCategory.sources,
);
const kAnyListenEnabled = SettingsKey<bool>(
  'any_listen_enabled',
  false,
  category: SyncCategory.sources,
);

// 凭证：随快照加密传输
const kAnyListenToken = SettingsKey<String>(
  'any_listen_token',
  '',
  category: SyncCategory.credentials,
);

/// B 站账号 Cookie：仅用于字幕 / 账号资料，绝不进入播放、搜索、评论请求。
///
/// 凭证类别 → 开启跨设备同步后随快照加密同步；完整备份默认导出全部凭证，
/// 退出登录的清空也会同步到其它设备。
const kBiliAccountCookie = SettingsKey<String>(
  'bili_account_cookie_v1',
  '',
  category: SyncCategory.credentials,
  store: SettingsValueStore.secure,
);
const kAiDjBaseUrl = SettingsKey<String>(
  'ai_dj_base_url',
  '',
  category: SyncCategory.credentials,
  store: SettingsValueStore.secure,
);
const kAiDjApiKey = SettingsKey<String>(
  'ai_dj_api_key',
  '',
  category: SyncCategory.credentials,
  store: SettingsValueStore.secure,
);
const kAiDjModel = SettingsKey<String>(
  'ai_dj_model',
  '',
  category: SyncCategory.credentials,
  store: SettingsValueStore.secure,
);
const kAiDjConsent = SettingsKey<bool>(
  'ai_dj_consent_v1',
  false,
  category: SyncCategory.credentials,
);

// 凭证：听歌同步（开启 / 同意标记是设备本地决策，不登记、不随同步）
const kListenBrainzToken = SettingsKey<String>(
  'listenbrainz_token_v1',
  '',
  category: SyncCategory.credentials,
  store: SettingsValueStore.secure,
);
const kLastFmSessionKey = SettingsKey<String>(
  'lastfm_session_key_v1',
  '',
  category: SyncCategory.credentials,
  store: SettingsValueStore.secure,
);

/// 全表（顺序即同步收集顺序）：组合根据此构造注册表，扫描测试据此核对键序。
const List<SettingsKey<Object?>> kAllSettingsKeys = [
  kThemeMode,
  kColorBase,
  kFollowArtworkEnabled,
  kPureBlackEnabled,
  kSeedColor,
  kAppDisplayTitle,
  kSelectedLanguage,
  kShellNavLayout,
  kShellNavOrder,
  kShellNavHidden,
  kShellHomeDestination,
  kShellNowPlayingLyricsOnEnter,
  kShellRestoreLastDestination,
  kShellHideBottomBarOnScroll,
  kDiscoverChannelKey,
  kShortcutsEnabled,
  kGlobalShortcutsEnabled,
  kShortcutBindings,
  kGlobalShortcutBindings,
  kDefaultPlayMode,
  kRestoreSessionEnabled,
  kPlayWithOtherApps,
  kPlayStatisticsEnabled,
  kLyricsDisplaySettings,
  kPosterColorSourceKey,
  kPosterSeedColor,
  kPosterFontFamily,
  kAiDjEnabled,
  kAiDjPreferences,
  kAiDjFeedbackMemory,
  kSourceSwapAutoEnabled,
  kLibraryAddPosition,
  kLxDefaultQuality,
  kLxSourceOrder,
  kLxChannelDisabled,
  kAnyListenServerUrl,
  kAnyListenEnabled,
  kAnyListenToken,
  kBiliAccountCookie,
  kAiDjBaseUrl,
  kAiDjApiKey,
  kAiDjModel,
  kAiDjConsent,
  kListenBrainzToken,
  kLastFmSessionKey,
];
