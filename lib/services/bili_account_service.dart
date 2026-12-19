/// B 站账号会话服务：扫码登录 → 凭据持久化 / 同步 → 账号资料 → 退出。
///
/// 凭据登记在 `kBiliAccountCookie`（凭证类别 + secure 盒）：
/// - 开启跨设备同步后随快照 AES-256-GCM 加密同步；
/// - 完整备份默认包含全部类别与凭证（换机状态一致，见 ADR-0016）；
/// - 只用于 B 站字幕 / 账号资料，播放 / 搜索 / 评论 / 字幕 CDN 继续匿名。
///
/// 页面只消费 [BiliAccountStatus] / [BiliAccount] / 二维码轮询结果；Cookie
/// 不进入 domain 展示面，也不写日志。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../data/settings/settings_access.dart';
import '../data/settings/settings_keys.dart';
import '../domain/models/bili_account.dart';
import '../sources/builtin/bili_client.dart';
import '../sources/builtin/bili_login.dart';
import '../sources/builtin/bili_session.dart';
import '../sources/builtin/builtin_transport.dart';
import '../utils/snapshot_source.dart';

/// B 站账号登录态的不可变快照（UI 经 `biliAccountProvider` 读）。
///
/// 只含展示面字段：Cookie 留在 [BiliSession]，不进快照、不写日志。
@immutable
class BiliAccountState {
  const BiliAccountState({
    required this.status,
    required this.isLoggedIn,
    required this.account,
    required this.sessionExpired,
    required this.lastLoginPersisted,
  });

  /// 登录态。
  final BiliAccountStatus status;

  /// 会话是否登录（与实例上的 `isLoggedIn` 同义）。
  final bool isLoggedIn;

  /// 账号资料（未登录 / 未拉取时为 null）。
  final BiliAccount? account;

  /// 资料校验发现登录已失效。
  final bool sessionExpired;

  /// 最近一次扫码登录是否成功写入设置存储。
  final bool lastLoginPersisted;
}

class BiliAccountService implements SnapshotSource<BiliAccountState> {
  BiliAccountService({
    required this._settings,
    BuiltinTransport? builtinTransport,
    BiliQrLogin? login,
    BiliSession? session,
  }) : _session = BiliSession.resolve(session) {
    // 扫码请求（含 nav 资料）必须读同一份会话：否则注入的 session 只影响
    // 设置页，而 BiliQrLogin 仍拿共享 Cookie。传输同样由组合根注入。
    _login =
        login ??
        BiliQrLogin(
          client: BiliClient(
            transport: builtinTransport ?? BuiltinTransport(),
            session: _session,
          ),
        );
  }

  final SettingsAccess _settings;
  late final BiliQrLogin _login;
  final Logger _logger = Logger('molia.bili_account');

  /// 变更信号（替代 `ChangeNotifier.notifyListeners` 的订阅面）。
  final SnapshotSignal _changes = SnapshotSignal();

  /// 凭据 / 账号资料 / 过期标记的唯一状态源：服务自身不持有 Cookie 或账号副本。
  final BiliSession _session;

  BiliAccountStatus _status = BiliAccountStatus.unknown;
  bool _lastLoginPersisted = true;

  Future<void>? _initFuture;
  String? _pendingQrKey;
  int _qrGeneration = 0;
  DateTime? _lastProfileFetch;

  /// 本地扫码登录成功或同步到达新登录态时触发（组合根接线：清 B 站取词
  /// 缓存并刷新当前歌词）。
  VoidCallback? onLoggedIn;

  BiliAccountStatus get status => _status;

  /// 账号会话（组合根可把它注入给其它 B 站消费者）。
  BiliSession get session => _session;

  /// [session] 的登录态快捷读数（组合根接线用）。
  bool get isLoggedIn => _session.isLoggedIn;

  /// 账号资料由会话持有，服务只转发（设置页读快照重建）。
  BiliAccount? get account => _session.account;

  /// 资料校验发现登录已失效（供页面显示「登录已过期」）。
  bool get sessionExpired => _session.expired;

  /// 最近一次扫码登录是否成功写入设置存储（false = 本次会话可用，重启失效）。
  bool get lastLoginPersisted => _lastLoginPersisted;

  @override
  BiliAccountState get state => BiliAccountState(
    status: _status,
    isLoggedIn: _session.isLoggedIn,
    account: _session.account,
    sessionExpired: _session.expired,
    lastLoginPersisted: _lastLoginPersisted,
  );

  @override
  Listenable get changes => _changes;

  /// 读取本地 / 同步到达的凭据；幂等。`BiliSession.ready` 会等它完成。
  Future<void> init() {
    final existing = _initFuture;
    if (existing != null) return existing;
    _session.reset();
    final future = _loadFromSettings();
    _initFuture = future;
    _session.bindReady(future);
    return future;
  }

  Future<void> _loadFromSettings() async {
    final cookie = await _readCookie();
    _applyCookie(cookie);
    _changes.notify();
  }

  /// 同步应用远端凭据后的重载入口（组合根 mount 时绑定的钩子）。
  ///
  /// 只更新本地会话与登录态并触发字幕联动；账号资料是展示面数据，不在
  /// 后台同步到达时主动拉取，等打开账号页（[refreshProfile]）再取。
  Future<void> reloadFromSettings() async {
    await init();
    final cookie = await _readCookie();
    final changed = _applyCookie(cookie);
    if (!changed) return;
    _changes.notify();
    if (cookie.isNotEmpty) onLoggedIn?.call();
  }

  /// 校验 / 刷新账号资料；null 资料视为登录失效并清掉同步凭据。
  Future<void> refreshProfile({bool force = false}) async {
    await init();
    if (_status != BiliAccountStatus.loggedIn) return;
    final cookie = _session.cookieHeader;
    if (cookie == null || cookie.isEmpty) return;
    final now = DateTime.now();
    final last = _lastProfileFetch;
    if (!force &&
        last != null &&
        now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _lastProfileFetch = now;
    try {
      final profile = await _login.fetchProfile();
      if (_session.cookieHeader != cookie) return;
      if (profile == null) {
        _logger.info('B 站登录已失效，清除账号凭据');
        await _clearCookie();
        _session
          ..clear()
          ..markExpired();
        _status = BiliAccountStatus.loggedOut;
        _changes.notify();
        return;
      }
      final current = _session.account;
      final merged = BiliAccount(
        userId: profile.userId.isNotEmpty
            ? profile.userId
            : (current?.userId ?? ''),
        userName: profile.userName ?? current?.userName,
      );
      _session.updateAccount(merged);
      _changes.notify();
    } catch (e) {
      // 网络失败不判失效：保留登录态，下次打开账号页再试。
      _logger.warning('B 站账号资料获取失败: ${e.runtimeType}');
    }
  }

  /// 生成二维码；返回只含 URL 的会话，轮询 key 留在服务里。
  Future<BiliQrLoginSession> startQrLogin() async {
    await init();
    _qrGeneration++;
    _pendingQrKey = null;
    final code = await _login.generate();
    _pendingQrKey = code.key;
    return BiliQrLoginSession(url: code.url);
  }

  /// 轮询当前二维码。页面按 2s 节拍调用；网络失败返回 retryable，不丢 key。
  Future<BiliQrPollResult> pollQrLogin() async {
    final key = _pendingQrKey;
    if (key == null) {
      return const BiliQrPollResult(
        status: BiliQrPollStatus.failed,
        retryable: true,
      );
    }
    final generation = _qrGeneration;
    try {
      final outcome = await _login.poll(key);
      if (generation != _qrGeneration) {
        return const BiliQrPollResult(
          status: BiliQrPollStatus.failed,
          retryable: true,
        );
      }
      switch (outcome.status) {
        case BiliQrPollStatus.confirmed:
          final credentials = outcome.credentials;
          _pendingQrKey = null;
          if (credentials == null) {
            return const BiliQrPollResult(status: BiliQrPollStatus.failed);
          }
          _applyCookie(credentials.cookieHeader);
          final persisted = await _persistCookie(credentials.cookieHeader);
          _lastLoginPersisted = persisted;
          _changes.notify();
          onLoggedIn?.call();
          unawaited(refreshProfile(force: true));
          return BiliQrPollResult(
            status: BiliQrPollStatus.confirmed,
            account: _session.account,
            persisted: persisted,
          );
        case BiliQrPollStatus.expired:
        case BiliQrPollStatus.failed:
          _pendingQrKey = null;
          return BiliQrPollResult(
            status: outcome.status,
            retryable: outcome.retryable,
          );
        case BiliQrPollStatus.waiting:
        case BiliQrPollStatus.scanned:
          return BiliQrPollResult(status: outcome.status);
      }
    } catch (e) {
      // 网络 / 风控失败：保留 key，页面可原地重试。
      _logger.warning('B 站扫码轮询失败: ${e.runtimeType}');
      return const BiliQrPollResult(
        status: BiliQrPollStatus.failed,
        retryable: true,
      );
    }
  }

  /// 页面关闭 / 重新生成二维码时丢弃当前轮询 key。
  void cancelQrLogin() {
    _qrGeneration++;
    _pendingQrKey = null;
  }

  /// 退出登录：清空同步凭据（会传播到其它设备）并清内存态。
  ///
  /// 删除失败时保持登录态并向上抛，由页面提示重试，避免「界面退了、磁盘上
  /// 还留着凭据」的假退出。
  Future<void> logout() async {
    await init();
    await _settings.clear(kBiliAccountCookie);
    _qrGeneration++;
    _pendingQrKey = null;
    _session.clear();
    _status = BiliAccountStatus.loggedOut;
    _lastLoginPersisted = true;
    _lastProfileFetch = null;
    _changes.notify();
  }

  Future<String> _readCookie() async {
    try {
      final raw = await _settings
          .read(kBiliAccountCookie)
          .timeout(const Duration(seconds: 5));
      return raw.trim();
    } catch (_) {
      return '';
    }
  }

  Future<bool> _persistCookie(String cookie) async {
    try {
      await _settings.write(kBiliAccountCookie, cookie);
      return true;
    } catch (e) {
      _logger.warning('B 站登录信息保存失败: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> _clearCookie() async {
    try {
      await _settings.clear(kBiliAccountCookie);
    } catch (e) {
      _logger.warning('B 站登录信息清除失败: ${e.runtimeType}');
    }
  }

  /// 应用 Cookie；返回登录态是否发生变化。
  bool _applyCookie(String cookie) {
    final trimmed = cookie.trim();
    final previous = _session.cookieHeader;
    if (trimmed.isEmpty) {
      final changed =
          _status != BiliAccountStatus.loggedOut || previous != null;
      _session.clear();
      _status = BiliAccountStatus.loggedOut;
      _lastProfileFetch = null;
      return changed;
    }
    final same = previous == trimmed && _status == BiliAccountStatus.loggedIn;
    if (same) return false;
    final account = BiliAccount(
      userId: biliCookieValue(trimmed, 'DedeUserID') ?? '',
    );
    _session.apply(cookieHeader: trimmed, account: account);
    _status = BiliAccountStatus.loggedIn;
    _lastLoginPersisted = true;
    _lastProfileFetch = null;
    return true;
  }
}
