/// 登录会话、账号身份缓存、验证码挂起、切换教务线路与调试日志控制器。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zf_academic/zf_academic.dart';

import '../credentials_repository.dart';
import '../schedule_service.dart';
import '../school.dart';
import '../session_repository.dart';
import 'preferences_controller.dart';

/// 切校登录遇到验证码时暂存的回滚事务上下文。
typedef PendingSchoolSwitch = ({
  String previousBase,
  String targetBase,
  String account,
  CookieStoreSnapshot? previousCookies,
});

/// 管理 [ScheduleService]、认证世代号、切校回滚事务、学生身份信息、验证码挂起与请求调试快照。
class AuthSessionController extends ChangeNotifier {
  AuthSessionController({
    required this._prefs,
    ScheduleService? service,
    SessionRepository? repository,
    CredentialStore? credentials,
    String? schoolBaseUrl,
  }) : _schoolBaseUrl = schoolBaseUrl ?? defaultSchool.baseUrl,
       _schoolFixed = schoolBaseUrl != null,
       service =
           service ??
           ScheduleService(
             credentials: credentials ?? SecureCredentialStore(),
             cookieStorage: repository ?? LateSessionRepository(),
           );

  final ScheduleService service;
  final PreferencesController _prefs;

  String _schoolBaseUrl;
  final bool _schoolFixed;
  String get schoolBaseUrl => _schoolBaseUrl;

  String _studentName = '';
  String get studentName => _studentName;

  String _studentId = '';
  String get studentId => _studentId;

  CaptchaState? _captcha;
  CaptchaState? get captcha => _captcha;

  String _username = '';
  String get username => _username;
  set username(String value) {
    if (_username == value) return;
    _username = value;
    _notify();
  }

  /// 登录页学号输入框预填值：优先当前账号 → 当前线路已记账号 → 本机最近一次登录账号。
  ///
  /// 仅用于登录表单初始预填，不代表当前线路已恢复登录身份，也不影响 `studentId` / 凭据键。
  String get loginPrefillUsername {
    final current = _username.trim();
    if (current.isNotEmpty) return current;
    final schoolAccount = _prefs.raw.accountOf(_schoolBaseUrl).trim();
    if (schoolAccount.isNotEmpty) return schoolAccount;
    return _prefs.raw.latestAccount;
  }

  int _authEpoch = 0;

  /// 当前认证会话世代号；登录/切校/退出递增，用于作废在途旧异步回调。
  int get authEpoch => _authEpoch;

  /// 最近一次失败且可重试的切校目标地址。
  String? _pendingSchoolSwitchUrl;
  String? get pendingSchoolSwitchUrl => _pendingSchoolSwitchUrl;
  bool get hasPendingSchoolSwitch => _pendingSchoolSwitchUrl != null;

  /// 切校登录遇到验证码时暂存的回滚上下文，待验证成功再清旧缓存，取消或失败时完整回滚。
  PendingSchoolSwitch? _captchaSchoolSwitch;
  PendingSchoolSwitch? get captchaSchoolSwitch => _captchaSchoolSwitch;

  /// 切校异步重入保护（覆盖读取安全存储密码到完成登录的整个窗口）。
  bool _schoolSwitchInFlight = false;
  bool get schoolSwitchInFlight => _schoolSwitchInFlight;
  int _schoolSwitchSeq = 0;
  int get schoolSwitchSeq => _schoolSwitchSeq;

  /// 当前挂起的自动重登验证码是否来自“已有本地课表的静默同步”。
  bool reloginCaptchaFromSilentSync = false;

  /// 本次静默同步遇验证码且用户主动取消时，抑制 _loadSchedule 二次覆写提示。
  bool silentSyncCaptchaCanceled = false;

  Completer<String?>? _captchaCompleter;
  Future<void>? _identitySync;
  bool _disposed = false;

  Future<void>? get identitySyncForTest => _identitySync;

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  /// 中断当前进行中的登录、验证码与切校上下文，递增 [authEpoch] 防止新旧会话回调互串。
  int resetAuthFlight({bool resetSchoolSwitch = true}) {
    _authEpoch++;
    reloginCaptchaFromSilentSync = false;
    silentSyncCaptchaCanceled = false;
    final completer = _captchaCompleter;
    _captchaCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    _captcha = null;
    if (resetSchoolSwitch) {
      _schoolSwitchSeq++;
      _schoolSwitchInFlight = false;
      _pendingSchoolSwitchUrl = null;
      _captchaSchoolSwitch = null;
    }
    _notify();
    return _authEpoch;
  }

  /// 开始一次切校事务，返回事务序号（重入时返回 null）。
  int? beginSchoolSwitch() {
    if (_schoolSwitchInFlight) return null;
    _schoolSwitchInFlight = true;
    return ++_schoolSwitchSeq;
  }

  /// 结束切校事务（仅当序号仍为当前事务时释放重入锁）。
  void endSchoolSwitch(int token) {
    if (token == _schoolSwitchSeq) {
      _schoolSwitchInFlight = false;
    }
  }

  void setPendingSchoolSwitchUrl(String? url) {
    if (_pendingSchoolSwitchUrl == url) return;
    _pendingSchoolSwitchUrl = url;
    _notify();
  }

  void setCaptchaSchoolSwitch(PendingSchoolSwitch? pending) {
    _captchaSchoolSwitch = pending;
  }

  PendingSchoolSwitch? takeCaptchaSchoolSwitch() {
    final current = _captchaSchoolSwitch;
    _captchaSchoolSwitch = null;
    return current;
  }

  void clearReloginCaptchaFlags() {
    reloginCaptchaFromSilentSync = false;
    silentSyncCaptchaCanceled = false;
  }

  /// 改密账号解析顺序：`service.sessionInfo.username` → `username` → `accountHint` → `studentId`。
  String resolveAccountForPasswordChange() {
    for (final candidate in <String?>[
      service.sessionInfo?.username,
      _username,
      service.accountHint,
      _studentId,
    ]) {
      final trimmed = candidate?.trim() ?? '';
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }

  void setCaptcha(CaptchaState? state) {
    if (_captcha == state) return;
    _captcha = state;
    _notify();
  }

  void setIdentity({String? studentName, String? studentId}) {
    var changed = false;
    if (studentName != null && _studentName != studentName) {
      _studentName = studentName;
      changed = true;
    }
    if (studentId != null && _studentId != studentId) {
      _studentId = studentId;
      changed = true;
    }
    if (changed) _notify();
  }

  String accountKey({String? username}) =>
      buildAccountKey(_schoolBaseUrl, username ?? _username);

  void rebindRepository(SessionRepository repository) {
    service.rebindCookieStorage(repository);
  }

  void restoreSavedSchoolIfNeeded() {
    if (!_schoolFixed) {
      final savedSchool = _prefs.raw.currentSchool;
      if (savedSchool.isNotEmpty) _schoolBaseUrl = savedSchool;
    }
    service.switchSchool(_schoolBaseUrl);
  }

  void switchSchoolTarget(String baseUrl) {
    _schoolBaseUrl = baseUrl;
    service.switchSchool(baseUrl);
    _notify();
  }

  void resetIdentityFields() {
    _username = '';
    _studentId = '';
    _studentName = '';
    _notify();
  }

  /// 冷启动恢复「上次在这个学校登录的账号与姓名」（不联网）。
  void restoreAccount() {
    final savedAccount = _prefs.raw.accountOf(_schoolBaseUrl);
    final savedName = _prefs.raw.studentNameOf(_schoolBaseUrl);
    var changed = false;
    if (_username.isEmpty && savedAccount.isNotEmpty) {
      _username = savedAccount;
      service.accountHint = savedAccount;
      changed = true;
    }
    if (_studentId.isEmpty && savedAccount.isNotEmpty) {
      _studentId = savedAccount;
      changed = true;
    }
    if (_studentName.isEmpty && savedName.isNotEmpty) {
      _studentName = savedName;
      changed = true;
    }
    if (changed) _notify();
  }

  /// 记住这台设备在这所学校的身份（学号与姓名），供下次冷启动使用。
  Future<void> rememberIdentity({
    required String studentId,
    String studentName = '',
  }) async {
    final id = studentId.trim();
    final name = studentName.trim();
    if (id.isEmpty && name.isEmpty) return;
    final epoch = _authEpoch;
    final schoolAtStart = _schoolBaseUrl;
    if (id.isNotEmpty) {
      _username = id;
      service.accountHint = id;
      _studentId = id;
    }
    if (name.isNotEmpty) {
      _studentName = name;
    }
    await _prefs.raw.setIdentityOf(
      schoolAtStart,
      studentId: id,
      studentName: name,
    );
    if (_disposed || epoch != _authEpoch) return;
    _notify();
    _prefs.notifyPrefs();
  }

  /// 静默同步身份信息（姓名 / 学号），不阻塞课表更新与主界面（含 epoch/disposed 保护）。
  Future<void> syncIdentityQuietly() {
    if (_disposed) return Future<void>.value();
    final epoch = _authEpoch;
    final schoolAtStart = _schoolBaseUrl;
    late final Future<void> tracked;
    tracked =
        _runSyncIdentityQuietly(
          epoch: epoch,
          schoolAtStart: schoolAtStart,
        ).whenComplete(() {
          if (identical(_identitySync, tracked)) {
            _identitySync = null;
          }
        });
    _identitySync = tracked;
    return tracked;
  }

  Future<void> _runSyncIdentityQuietly({
    required int epoch,
    required String schoolAtStart,
  }) async {
    if (_disposed || epoch != _authEpoch) return;
    if (_studentId.isNotEmpty && _studentName.isNotEmpty) return;

    try {
      var info = service.sessionInfo;
      if (info == null || info.studentName.isEmpty || info.studentId.isEmpty) {
        await service.ensureIdentity();
        if (_disposed ||
            epoch != _authEpoch ||
            !sameSchool(schoolAtStart, _schoolBaseUrl)) {
          return;
        }
        info = service.sessionInfo;
      }
      var updated = false;
      if (info != null) {
        if (info.studentName.isNotEmpty && _studentName != info.studentName) {
          _studentName = info.studentName;
          updated = true;
        }
        if (info.studentId.isNotEmpty && _studentId != info.studentId) {
          _studentId = info.studentId;
          updated = true;
        }
      }
      if (_studentName.isEmpty && _studentId.isEmpty && _username.isNotEmpty) {
        _studentId = _username;
        updated = true;
      }
      if (updated ||
          (_studentName.isNotEmpty &&
              _prefs.raw.studentNameOf(_schoolBaseUrl).isEmpty)) {
        await rememberIdentity(
          studentId: _studentId.isNotEmpty ? _studentId : _username,
          studentName: _studentName,
        );
      }
    } catch (_) {
      // 身份拉取失败不影响课表展示，静默吞掉
    }
  }

  void rollbackSchool(
    String baseUrl, {
    String? account,
    CookieStoreSnapshot? cookies,
  }) {
    if (!sameSchool(_schoolBaseUrl, baseUrl)) {
      _schoolBaseUrl = baseUrl;
      service.switchSchool(baseUrl);
      unawaited(_prefs.raw.setCurrentSchool(baseUrl));
      _prefs.notifyPrefs();
    }
    final restoredAccount = (account ?? _username).trim();
    if (restoredAccount.isNotEmpty) {
      _username = restoredAccount;
      service.accountHint = restoredAccount;
    }
    if (cookies != null &&
        cookies.cookies.isNotEmpty &&
        sameSchool(cookies.baseUrl, baseUrl)) {
      unawaited(service.cookieStorage.save(cookies));
    }
    _notify();
  }

  /// 自动回登遇到验证码时挂起等待用户输入。
  Future<String?> handleCaptcha(
    CaptchaState state, {
    required VoidCallback onNeedCaptcha,
  }) async {
    final previous = _captchaCompleter;
    if (previous != null && !previous.isCompleted) {
      previous.complete(null);
    }
    final completer = Completer<String?>();
    _captcha = state;
    _captchaCompleter = completer;
    _notify();
    onNeedCaptcha();
    return completer.future;
  }

  bool get hasPendingReloginCaptcha =>
      _captchaCompleter != null && !_captchaCompleter!.isCompleted;

  void completePendingCaptcha(String code) {
    final completer = _captchaCompleter;
    _captchaCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(code);
    }
  }

  void cancelCaptcha({required VoidCallback onCanceled}) {
    final completer = _captchaCompleter;
    _captchaCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    _captcha = null;
    _notify();
    onCanceled();
  }

  /// 换一张验证码（带 epoch/disposed 保护，返回 true 表示成功更新当前验证码）。
  Future<bool> refreshCaptcha() async {
    if (_disposed) return false;
    final epoch = _authEpoch;
    final state = await service.refreshCaptcha();
    if (_disposed || epoch != _authEpoch) return false;
    _captcha = state;
    _notify();
    return true;
  }

  Future<void> signOutReset() async {
    final completer = _captchaCompleter;
    _captchaCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    _captcha = null;
    await service.signOut(forgetCredentials: true);
    if (_disposed) return;
    await _prefs.raw.clearIdentityOf(_schoolBaseUrl);
    if (_disposed) return;
    resetIdentityFields();
    _captcha = null;
  }

  void hydrateForTest({
    required String termId,
    required String currentScheduleTermId,
    required String studentName,
    required String studentId,
  }) {
    final bool identityChanged =
        currentScheduleTermId != termId ||
        _studentName != studentName ||
        _studentId != studentId;
    _studentName = studentName;
    _studentId = studentId;
    _notify();
    if (identityChanged) _prefs.notifyPrefs();
  }

  // ---------------------------------------------------------------------------
  // 调试信息
  // ---------------------------------------------------------------------------

  List<RequestLog> get requestLog => service.requestLog;
  String? get rawScheduleBody => service.lastScheduleRawBody;
  List<Map<String, dynamic>> get rawScheduleRows => service.lastScheduleRows;
  List<Map<String, dynamic>> get rawScheduleRemarkRows =>
      service.lastScheduleRemarkRows;
  String? get rawTermsBody => service.lastTermsRawBody;
  String? get rawExamsBody => service.lastExamsRawBody;
  List<Map<String, dynamic>> get rawExamsRows => service.lastExamsRows;
  String? get rawGradesBody => service.lastGradesRawBody;
  List<Map<String, dynamic>> get rawGradesRows => service.lastGradesRows;

  bool get breakerOpen => service.breakerOpen;
  List<DateTime> get autoLoginFailures => service.autoLoginFailuresForDebug;
  int get sessionVersion => service.sessionVersionForDebug;
  int get reloginEpoch => service.reloginEpochForDebug;

  List<Map<String, Object?>> get cookieMeta => service.cookieRecordsForDebug
      .map(
        (c) => <String, Object?>{
          'name': c.name,
          'domain': c.domain,
          'path': c.path,
          'hostOnly': c.hostOnly,
          'secure': c.secure,
          'httpOnly': c.httpOnly,
          'expiresAt': ?c.expiresAt,
        },
      )
      .toList(growable: false);

  Future<ZfProbeReport> probeSchool() => service.probeSchool();

  Future<SessionState> checkSessionForDebug() => service.checkSessionForDebug();

  Future<void> clearCookiesForDebug() => service.clearSessionCookiesForDebug();

  void resetBreakerForDebug() => service.resetBreaker();

  List<String> get cookieNames {
    final header = service.cookieHeaderForDebug;
    if (header.isEmpty) return const <String>[];
    return header
        .split(';')
        .map((part) => part.split('=').first.trim())
        .where((name) => name.isNotEmpty)
        .toList();
  }

  @override
  void dispose() {
    _disposed = true;
    final completer = _captchaCompleter;
    _captchaCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    _captcha = null;
    service.dispose();
    super.dispose();
  }
}
