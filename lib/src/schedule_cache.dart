/// 课表本地缓存：把最近一次成功抓到的课表落到 app 私有目录，
/// 让冷启动能"先给课表，再后台更新"，而不是每次打开都干等网络。
///
/// 为什么和 Cookie 快照（`session_repository.dart`）分开存：
///  - Cookie 是会话资产，可清可重建；课表是"已经拿到手的数据"，性质不同；
///  - 换学校时两者都要一起作废，但各自的失败面与重写频率不一样。
///
/// 缓存里额外记 `baseUrl` 与 `fetchedAt`：
///  - `baseUrl` 用于换地址后丢弃旧线路的课表；
///  - `fetchedAt` 用于"最小更新间隔"——冷启动静默刷新前先判断隔了多久。
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:zf_academic/zf_academic.dart';

import 'safe_json_file.dart';

/// 一份已缓存的课表 + 抓取时间 + 所属学校。
class CachedSchedule {
  const CachedSchedule({
    required this.baseUrl,
    required this.schedule,
    required this.fetchedAt,
  });

  final String baseUrl;
  final Schedule schedule;
  final DateTime fetchedAt;
}

/// 课表缓存的存取接口。抽象出来和 [SessionRepository] 同理：
/// 让 app 在拿到 path_provider 目录之前就能构造状态机，boot() 时换成落盘实现。
abstract class ScheduleCache {
  Future<CachedSchedule?> load();

  Future<void> save(CachedSchedule cached);

  Future<void> clear();
}

/// 文件实现：app 私有目录下单个 JSON。
class FileScheduleCache implements ScheduleCache {
  FileScheduleCache._(File file) : _store = SafeJsonFile(file);

  /// 仅测试或显式路径使用：基于给定文件创建安全课表缓存。
  FileScheduleCache.fromFile(File file) : _store = SafeJsonFile(file);

  final SafeJsonFile _store;

  static Future<FileScheduleCache> open({
    String fileName = 'zf-schedule-cache.json',
    Directory? directory,
  }) async {
    final targetDir = directory ?? await getApplicationSupportDirectory();
    return FileScheduleCache._(File('${targetDir.path}/$fileName'));
  }

  static bool _isValidPayload(Object? decoded) {
    if (decoded is! Map<String, dynamic>) return false;
    final baseUrl = decoded['baseUrl'];
    if (baseUrl is! String || baseUrl.isEmpty) return false;
    final rawSchedule = decoded['schedule'];
    if (rawSchedule is! Map<String, dynamic>) return false;
    final termId = rawSchedule['termId'];
    if (termId is! String || termId.isEmpty) return false;
    return rawSchedule['entries'] is List<dynamic>;
  }

  @override
  Future<CachedSchedule?> load() async {
    try {
      final res = await _store.readJson(isValid: _isValidPayload);
      final decoded = res.data;
      if (decoded is! Map<String, dynamic>) {
        if (res.hadUnrecoverableCorruption) {
          await clear();
        }
        return null;
      }
      final baseUrl = decoded['baseUrl'] as String;
      final schedule = _scheduleFromJson(decoded['schedule']);
      if (schedule == null) {
        await clear();
        return null;
      }
      final fetchedAt = DateTime.tryParse(
        decoded['fetchedAt'] as String? ?? '',
      );
      return CachedSchedule(
        baseUrl: baseUrl,
        schedule: schedule,
        fetchedAt: fetchedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(CachedSchedule cached) async {
    try {
      await _store.writeJson(
        () => <String, Object?>{
          'baseUrl': cached.baseUrl,
          'fetchedAt': cached.fetchedAt.toIso8601String(),
          'schedule': _scheduleToJson(cached.schedule),
        },
      );
    } catch (_) {
      // 写缓存失败不影响主流程（下次打开无非再抓一次）。
    }
  }

  @override
  Future<void> clear() async {
    await _store.clear();
  }

  // -------------------------------------------------------------------------
  // Schedule ↔ JSON（zf_academic 的模型没有自带 toJson，序列化收敛在这里）
  // -------------------------------------------------------------------------

  static Map<String, Object?> _scheduleToJson(
    Schedule schedule,
  ) => <String, Object?>{
    'termId': schedule.termId,
    'maxWeeks': schedule.maxWeeks,
    'entries': <Object?>[
      for (final entry in schedule.entries)
        <String, Object?>{
          'id': entry.id,
          'name': entry.name,
          'teacher': entry.teacher,
          'location': entry.location,
          'day': entry.day,
          'startPeriod': entry.startPeriod,
          'endPeriod': entry.endPeriod,
          'weeks': entry.weeks,
          if (entry.courseKey != null) 'courseKey': entry.courseKey,
          if (entry.courseCode != null) 'courseCode': entry.courseCode,
          if (entry.classSectionId != null)
            'classSectionId': entry.classSectionId,
          if (entry.campus != null) 'campus': entry.campus,
          if (entry.room != null) 'room': entry.room,
          if (entry.rawWeeks != null) 'rawWeeks': entry.rawWeeks,
          if (entry.teacherId != null) 'teacherId': entry.teacherId,
          if (entry.courseNature != null) 'courseNature': entry.courseNature,
          if (entry.examMethod != null) 'examMethod': entry.examMethod,
          if (entry.details != null)
            'details': <Object?>[
              for (final detail in entry.details!)
                <String, Object?>{
                  'id': detail.id,
                  'label': detail.label,
                  'value': detail.value,
                },
            ],
        },
    ],
    'remarks': <Object?>[
      for (final remark in schedule.remarks)
        <String, Object?>{
          'practical': remark.practical,
          'content': remark.content,
          'courseName': remark.courseName,
          'teacher': remark.teacher,
          'weeks': remark.weeks,
          'location': remark.location,
        },
    ],
  };

  static Schedule? _scheduleFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final termId = (raw['termId'] as String?) ?? '';
    if (termId.isEmpty) return null;
    final maxWeeks = (raw['maxWeeks'] as num?)?.toInt() ?? 0;
    final rawEntries = raw['entries'];
    if (rawEntries is! List<dynamic>) return null;

    final entries = <ScheduleEntry>[];
    for (final item in rawEntries) {
      if (item is! Map<String, dynamic>) continue;
      final id = (item['id'] as String?) ?? '';
      final name = (item['name'] as String?) ?? '';
      if (id.isEmpty || name.isEmpty) continue;
      final day = (item['day'] as num?)?.toInt();
      final startPeriod = (item['startPeriod'] as num?)?.toInt();
      final endPeriod = (item['endPeriod'] as num?)?.toInt();
      if (day == null || startPeriod == null || endPeriod == null) continue;

      final rawWeeks = item['weeks'];
      final weeks = rawWeeks is List<dynamic>
          ? rawWeeks
                .whereType<num>()
                .map((value) => value.toInt())
                .where((value) => value >= 1)
                .toList()
          : const <int>[];

      List<ScheduleDetail>? details;
      final rawDetails = item['details'];
      if (rawDetails is List<dynamic>) {
        final parsed = <ScheduleDetail>[
          for (final detail in rawDetails)
            if (detail is Map<String, dynamic>)
              ScheduleDetail(
                id: (detail['id'] as String?) ?? '',
                label: (detail['label'] as String?) ?? '',
                value: (detail['value'] as String?) ?? '',
              ),
        ];
        details = parsed.where((detail) => detail.id.isNotEmpty).toList();
        if (details.isEmpty) details = null;
      }

      entries.add(
        ScheduleEntry(
          id: id,
          name: name,
          teacher: _nullIfEmpty(item['teacher']),
          location: _nullIfEmpty(item['location']),
          day: day,
          startPeriod: startPeriod,
          endPeriod: endPeriod,
          weeks: weeks,
          details: details,
          courseKey: _nullIfEmpty(item['courseKey']),
          courseCode: _nullIfEmpty(item['courseCode']),
          classSectionId: _nullIfEmpty(item['classSectionId']),
          campus: _nullIfEmpty(item['campus']),
          room: _nullIfEmpty(item['room']),
          rawWeeks: _nullIfEmpty(item['rawWeeks']),
          teacherId: _nullIfEmpty(item['teacherId']),
          courseNature: _nullIfEmpty(item['courseNature']),
          examMethod: _nullIfEmpty(item['examMethod']),
        ),
      );
    }

    final remarks = <ScheduleRemark>[];
    final rawRemarks = raw['remarks'];
    if (rawRemarks is List<dynamic>) {
      for (final item in rawRemarks) {
        if (item is! Map<String, dynamic>) continue;
        final content = (item['content'] as String?) ?? '';
        final courseName = _nullIfEmpty(item['courseName']);
        // 内容和课名都空 → 脏数据，跳过。
        if (content.isEmpty && courseName == null) continue;
        remarks.add(
          ScheduleRemark(
            practical: item['practical'] == true,
            content: content,
            courseName: courseName,
            teacher: _nullIfEmpty(item['teacher']),
            weeks: _nullIfEmpty(item['weeks']),
            location: _nullIfEmpty(item['location']),
          ),
        );
      }
    }

    return Schedule(
      termId: termId,
      entries: entries,
      remarks: remarks,
      maxWeeks: maxWeeks,
    );
  }

  static String? _nullIfEmpty(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 将 [Schedule] 序列化为缓存 JSON 字典（供单学期与多学期缓存共用）。
  static Map<String, Object?> scheduleToJson(Schedule schedule) =>
      _scheduleToJson(schedule);

  /// 从缓存 JSON 字典反序列化为 [Schedule]（供单学期与多学期缓存共用）。
  static Schedule? scheduleFromJson(Object? raw) => _scheduleFromJson(raw);

  /// 仅测试用：把课表序列化成缓存 JSON 的形状（验证往返时不必落盘）。
  static Map<String, Object?> encodeForTest(Schedule schedule) =>
      _scheduleToJson(schedule);

  /// 仅测试用：把缓存 JSON 反序列化成课表。
  static Schedule? decodeForTest(Object? raw) => _scheduleFromJson(raw);
}

/// 占位实现：目录还没就绪前的空转（load=无缓存，save/clear=丢弃）。
class LateScheduleCache implements ScheduleCache {
  @override
  Future<CachedSchedule?> load() async => null;

  @override
  Future<void> save(CachedSchedule cached) async {}

  @override
  Future<void> clear() async {}
}
