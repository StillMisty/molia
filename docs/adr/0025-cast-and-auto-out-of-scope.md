# ADR-0025：投屏与 Android Auto 保持在范围外

- 状态：已采纳（Android Auto 媒体库部分见文末 2026-11-29 后续修订）
- 日期：2026-11-14
- 相关：`lib/domain/models/cast.dart`、`lib/domain/ports/cast_ports.dart`、
  `lib/services/cast/`、`test/services/misc_services_test.dart`、`docs/architecture.md` §8

## 背景

投屏（AirPlay / DLNA / Chromecast）与 Android Auto 是播放器常见能力。本仓库做过
一轮预研，只落了接口与纯逻辑：`CastSourcePolicy`、`CastSessionController`、
`LocalMediaServer`、`CarBrowseTreeBuilder`。这些代码没有生产入口，也没有真实设备
验证；不能把「接口 / 纯模型已测」读成「真实设备可用」。本 ADR 固定当前边界。

## 决策

**生产入口保持缺席。** Chromecast 后置，CarPlay 明确不做，Android Auto 在单会话
方案验证前继续延后。

### AirPlay

- 未在 iOS / macOS 真机上手动选择 AirPlay 路由验证。
- 不新增「在 AirPlay 播放」入口：系统音频会话是否已经承接路由尚未确认，不能先
  承诺行为。
- 不需要新增协议代码；若后续确认系统路由已生效，只加一条上下文说明入口，不复制
  系统路由选择器。

### DLNA

- 只实现接口与纯逻辑：`CastSourcePolicy`、`CastSessionController`、
  `LocalMediaServer`、`CarBrowseTreeBuilder`。
- `LocalMediaServer` 已在 loopback 上验证令牌、Range、路径穿越拒绝与关闭；
  **没有**真实 DLNA 渲染器参与。
- SSDP 发现与 AVTransport 请求尚未实现，也没有真实局域网验证。
- 平台链接只允许无请求头、剩余有效期 ≥ 10 分钟的地址；B 站等带 `Referer` / UA
  的链接按策略拒绝。

### Android Auto

- `CarBrowseTreeBuilder` 的树形、稳定 id 与队列下标映射已在 Dart 侧测试。
- 单会话约束未解决：当前媒体会话由 media-session 插件持有，尚未证明能把浏览树挂到
  同一个会话；**没有**新增第二个 Media3 会话，也没有原生 `MediaLibraryService`。
- 在单会话方案验证前不进入车机 UI，Android Auto 继续延后。

### Chromecast / CarPlay

- Chromecast：需要 Google Cast SDK 与 sender identity，后置。
- CarPlay：需要 Apple entitlement，当前分发方式无法获得，明确不在范围。

## 后果

- `lib/services/cast/` 只作为预研代码存在，不接设置页、播放页或媒体会话；
  Android Auto / 投屏能力不得写进用户可见文案。
- 恢复工作的前提是先拿到真实设备 / 真实渲染器与单会话方案证据；只有纯逻辑测试
  通过不构成恢复条件。
- 若要新增 Chromecast 或 CarPlay，需要重新评估依赖、entitlement 与发布流程，
  并另开 ADR。

## 后续（2026-11-29：Android Auto 媒体库接线）

`flutter_media_session` 3.3.0 补上了当初缺的单会话方案：插件的 Media3
`FlutterMediaSessionService` 已是 `MediaLibraryService`，`setMediaLibrary` 把浏览
树挂到**同一个**媒体会话上，不需要第二个 Media3 会话或新的原生浏览服务。
「单会话约束未解决」不再是阻塞项，Android Auto 媒体库因此恢复进范围：

- **Dart**：`CarMediaLibraryController`（`lib/services/cast/car_media_library.dart`）
  把 `CarBrowseTreeBuilder` 的队列 / 收藏 / 最近播放 / 歌单树按需映射为
  `MediaLibraryItem`；`LocalAudioHandler` 只转发 `playFromMediaId` /
  `playFromSearch`，播放仍走 `LibraryProvider` / `PlaybackProvider`。
- **Android**：manifest 增加 `com.google.android.gms.car.application` +
  `@xml/automotive_app_desc`（`<uses name="media" />`），让车机把应用识别为媒体
  应用；service 仍由插件合并，应用不声明第二套。
- **冷启动与恢复**：manifest 打开 `background_engine`，`MainActivity` 继承
  `FlutterMediaSessionActivity`，车机可在应用未运行时启动 Dart 媒体库；Dart
  侧 `wasStartedInBackground()` 为 true 时只挂监听 / 浏览树、不激活会话，
  等收到 playback 请求再激活。`setResumptionItem` 在曲目变化与暂停 / 停止时
  保存条目与进度，系统恢复卡片 / 蓝牙 / 车机连接会以 `playFromMediaId`
  （`isResumption` + `startPosition`）续播。
- **验证**：Dart 侧单测覆盖后台启动不激活、恢复请求先 seek 再 play、恢复条目
  随曲目 / 暂停更新与停止清空；API 37 模拟器用临时 MediaBrowser 客户端验证了
  无 Activity 冷启动、四个浏览根、选择曲目起播与恢复条目持久化（详见
  `docs/platform_media_checklist.md`）。该客户端已固化为
  `tool/android_car_probe/`，入口 `dart run tool/agent/cli.dart car probe`；真实
  车机 / Desktop Head Unit 仍未验证。
- **范围不变**：Chromecast 仍后置，CarPlay 仍不做；`lib/services/cast/` 的投屏
  代码仍只作预研，没有生产入口。
