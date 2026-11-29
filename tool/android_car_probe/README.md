# Molia Android Auto 探针

模拟 Android Auto 的**最小 MediaBrowser 客户端**：绑定 Molia 的
`dev.wyrin.flutter_media_session.FlutterMediaSessionService`，依次请求
`root` / `queue` / `favorites` / `recent` / `playlists` 的子项，验证：

- 应用被 force-stop 后，媒体浏览器能在**无 Activity** 的情况下冷启动 Dart 侧；
- 四个媒体库根与曲目 id / 标题正确；
- 可选地选中一首（`--play <mediaId>`）验证起播。

不随应用打包，只用于模拟器 / 真机验证。

```bash
dart run tool/agent/cli.dart car probe
dart run tool/agent/cli.dart car probe --play favorite:mock:seed-2
```

探针日志以 `CarProbe` 标签输出；命令会把 `root -> ...` 等行打印到终端，
看到 `DONE` 即请求全部完成。
