import 'equality.dart';

/// 曲目来源：内置平台 / LX 脚本 / any-listen / 本地文件。
enum TrackOrigin { builtin, lx, anyListen, localFile }

/// 曲目唯一标识：`sourceKey`（kw / kg / 脚本 key / any_listen）+ 平台内 id。
///
/// `uri` 与 `SourceTrack.id` 的 `'$sourceKey:$id'` 约定保持一致：
/// 持久化数据（历史记录里的 `sourceKey:id`）使用同一形态。
class TrackId {
  /// 音源 key：内置平台（kw/kg/tx/wy/mg/qs/bili）、脚本自定义 key、any_listen 或 local（本地下载副本）。
  final String sourceKey;

  /// 平台内唯一 id（raw 中的 songmid/hash/songId/id/mid...）。
  final String id;

  const TrackId(this.sourceKey, this.id);

  String get uri => '$sourceKey:$id';

  @override
  bool operator ==(Object other) =>
      other is TrackId && other.sourceKey == sourceKey && other.id == id;

  @override
  int get hashCode => Object.hash(sourceKey, id);

  @override
  String toString() => uri;
}

/// 艺术家（最简形态：内置/脚本搜索大多只有一个整串名称）。
class Artist {
  final String name;
  final String? id;

  const Artist({required this.name, this.id});

  @override
  bool operator ==(Object other) =>
      other is Artist && other.name == name && other.id == id;

  @override
  int get hashCode => Object.hash(name, id);

  @override
  String toString() => name;
}

/// 封面：主图 + 尺寸降级链（避免 UI 到处取 images[0]/images[1]）。
class Artwork {
  final Uri uri;
  final List<Uri> fallbacks;

  const Artwork({required this.uri, this.fallbacks = const []});

  @override
  bool operator ==(Object other) =>
      other is Artwork &&
      other.uri == uri &&
      deepEquals(other.fallbacks, fallbacks);

  @override
  int get hashCode => Object.hash(uri, deepHash(fallbacks));

  @override
  String toString() => uri.toString();
}

/// LX 音质从高到低的顺序（与 lx-music 保持一致）。
///
/// 放在领域层：音源取链（`pickQualityFor`）与 UI 展示（歌曲信息页按档位
/// 排序）共用同一份顺序，避免两端各写一份后漂移。
const List<String> kLxQualityOrder = [
  'flac24bit',
  'flac',
  'wav',
  'ape',
  '320k',
  '192k',
  '128k',
];

/// 音质条目（type 如 128k/320k/flac，size 展示用，hash 供部分平台取链）。
class AudioQuality {
  final String type;
  final String? size;
  final String? hash;

  /// 可选容器后缀（B 站 `m4a`）；缺省由音质推断。
  final String? container;

  const AudioQuality({
    required this.type,
    this.size,
    this.hash,
    this.container,
  });

  @override
  bool operator ==(Object other) =>
      other is AudioQuality &&
      other.type == type &&
      other.size == size &&
      other.hash == hash &&
      other.container == container;

  @override
  int get hashCode => Object.hash(type, size, hash, container);

  @override
  String toString() => type;
}

/// 领域层统一曲目模型（不可变）。
///
/// 约定：
/// - [payload] 语义同 `SourceTrack.raw`，承载原音源数据；
///   **必须原样回传给脚本 `musicUrl / lyric / pic`（不得改写、不得重建）**，
///   UI 与 providers 禁止读取该字段（见 docs/architecture.md §1/§2）。
/// - 所有字段不可变；相等性按值比较（payload 深比较 + 引用短路），
///   供 `Selector` / 快照去重可靠使用。
class Track {
  final TrackId id;
  final String title;
  final List<Artist> artists;
  final String? album;
  final Duration? duration;
  final Artwork? artwork;
  final TrackOrigin origin;
  final List<AudioQuality> qualities;

  /// 原音源数据（`SourceTrack.raw` 的等价形态）：只在 data 层与音源引擎之间传递。
  /// 必须原样回传，UI 禁读。
  final Map<String, Object?> payload;

  /// 平台网页地址（分享 / 打开用）；由 `track_mapper` 在 data 层从 payload
  /// 派生，UI 只读这个字段，不直接读取 payload。脚本源 / 本地曲目为 null。
  final String? platformPageUrl;

  /// 平台内专辑 id（专辑页入口用）；同样由 `track_mapper` 派生。
  final String? platformAlbumId;

  const Track({
    required this.id,
    required this.title,
    this.artists = const [],
    this.album,
    this.duration,
    this.artwork,
    required this.origin,
    this.qualities = const [],
    this.payload = const {},
    this.platformPageUrl,
    this.platformAlbumId,
  });

  /// 歌手标签：多歌手按 `, ` 连接的**唯一展示 / 持久化词表**（过滤空名，
  /// 全空返回空串）。脚本回传面（`SourceTrack.artist`）另有 `/` 约定，
  /// 不走这里；全空的 UI 兜底文案由调用方按 l10n 提供，不进领域层。
  String get artistLabel => [
    for (final artist in artists)
      if (artist.name.isNotEmpty) artist.name,
  ].join(', ');

  /// 首位有效歌手名（没有歌手 / 全空返回空串）。
  String get primaryArtistName {
    for (final artist in artists) {
      if (artist.name.isNotEmpty) return artist.name;
    }
    return '';
  }

  /// 队列结构相等：只忽略明确列出的展示元数据字段。
  ///
  /// 展示字段：`title` / `artists` / `album` / `duration` / `artwork` /
  /// `platformPageUrl` / `platformAlbumId`。其余字段（`id` / `origin` /
  /// `qualities` / `payload` 以及**未来新增字段**）默认按结构字段比较：这里
  /// 用双向「结构字段 + 对方展示字段」重拼后整对象比较，任何未列入展示清单
  /// 的新字段一旦非默认值就会导致不相等（保守地立即落盘，不会被静默延迟）。
  ///
  /// `duration` 归展示字段：它只影响展示与恢复态 seek 夹取；恢复态夹取读
  /// 的是恢复会话自身的 duration，不会被 live 快照的 duration 更新延迟，
  /// 下一次恢复装载前展示字段变化仍会按防抖窗口落盘。
  bool sameQueueStructureAs(Track other) {
    if (identical(this, other) || this == other) return true;
    return _withDisplayFieldsFrom(other) == other &&
        other._withDisplayFieldsFrom(this) == this;
  }

  /// 保留本对象全部结构字段、只替换展示字段（直接构造，避免 copyWith 无法
  /// 把可空展示字段置回 null）。
  Track _withDisplayFieldsFrom(Track display) => Track(
    id: id,
    title: display.title,
    artists: display.artists,
    album: display.album,
    duration: display.duration,
    artwork: display.artwork,
    origin: origin,
    qualities: qualities,
    payload: payload,
    platformPageUrl: display.platformPageUrl,
    platformAlbumId: display.platformAlbumId,
  );

  /// 常规 copyWith（注意：无法把可空字段显式置回 null，领域内暂不需要该用法）。
  Track copyWith({
    TrackId? id,
    String? title,
    List<Artist>? artists,
    String? album,
    Duration? duration,
    Artwork? artwork,
    TrackOrigin? origin,
    List<AudioQuality>? qualities,
    Map<String, Object?>? payload,
    String? platformPageUrl,
    String? platformAlbumId,
  }) {
    return Track(
      id: id ?? this.id,
      title: title ?? this.title,
      artists: artists ?? this.artists,
      album: album ?? this.album,
      duration: duration ?? this.duration,
      artwork: artwork ?? this.artwork,
      origin: origin ?? this.origin,
      qualities: qualities ?? this.qualities,
      payload: payload ?? this.payload,
      platformPageUrl: platformPageUrl ?? this.platformPageUrl,
      platformAlbumId: platformAlbumId ?? this.platformAlbumId,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Track &&
          other.id == id &&
          other.title == title &&
          deepEquals(other.artists, artists) &&
          other.album == album &&
          other.duration == duration &&
          other.artwork == artwork &&
          other.origin == origin &&
          deepEquals(other.qualities, qualities) &&
          deepEquals(other.payload, payload) &&
          other.platformPageUrl == platformPageUrl &&
          other.platformAlbumId == platformAlbumId);

  @override
  int get hashCode => Object.hash(
    id,
    title,
    deepHash(artists),
    album,
    duration,
    artwork,
    origin,
    deepHash(qualities),
    deepHash(payload),
    platformPageUrl,
    platformAlbumId,
  );

  @override
  String toString() => 'Track($id, $title)';
}
