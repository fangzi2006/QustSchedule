/// 多学期课表本地离线缓存（供「其他学期课表」独立页按 `termId` 分桶持久化）。
///
/// 独立于主周课表的 `zf-schedule-cache.json`，绝不干扰冷启动主课表、调课覆盖层、
/// 提醒排程与桌面小组件；按 `baseUrl` 校验学校归属，切校或退出登录时清空。
///
/// 读盘优化：[FileTermScheduleCache] 维护文件级原始 `terms` 映射缓存，
/// 同会话内多次切换不同已缓存学期最多仅触发 1 次磁盘读与 `jsonDecode`，
/// 且仅按需反序列化目标学期，避免把未访问的历史学期一次性反序列化进内存。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:zf_academic/zf_academic.dart';

import 'safe_json_file.dart';
import 'schedule_cache.dart';
import 'school.dart';

/// 单学期已缓存的课表与抓取时间。
class CachedTermSchedule {
  const CachedTermSchedule({
    required this.baseUrl,
    required this.schedule,
    required this.fetchedAt,
  });

  final String baseUrl;
  final Schedule schedule;
  final DateTime fetchedAt;
}

/// 按学期分桶的多学期课表缓存契约。
abstract class TermScheduleCache {
  Future<CachedTermSchedule?> load(String termId, {required String baseUrl});

  Future<void> save(CachedTermSchedule cached);

  Future<void> clear();
}

/// 文件实现：`zf-term-schedules-cache.json`（基于 `TermJsonFileStore` 原子更新 + 读穿缓存）。
class FileTermScheduleCache implements TermScheduleCache {
  FileTermScheduleCache._(File file) : this.fromFile(file);

  FileTermScheduleCache.fromFile(File file)
    : _store = TermJsonFileStore(
        file,
        scopeField: 'baseUrl',
        scopeMatcher: sameSchool,
      );

  final TermJsonFileStore _store;

  @visibleForTesting
  int get debugDiskReadCount => _store.debugDiskReadCount;

  static Future<FileTermScheduleCache> open({
    String fileName = 'zf-term-schedules-cache.json',
    Directory? directory,
  }) async {
    final targetDir = directory ?? await getApplicationSupportDirectory();
    return FileTermScheduleCache._(File('${targetDir.path}/$fileName'));
  }

  @override
  Future<CachedTermSchedule?> load(
    String termId, {
    required String baseUrl,
  }) async {
    if (termId.isEmpty) return null;
    try {
      final hit = await _store.loadRaw(termId, scope: baseUrl);
      final rawTerm = hit.raw;
      if (rawTerm == null) return null;
      final schedule = FileScheduleCache.scheduleFromJson(rawTerm['schedule']);
      if (schedule == null) return null;
      final fetchedAt =
          DateTime.tryParse((rawTerm['fetchedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      return CachedTermSchedule(
        baseUrl: hit.scope,
        schedule: schedule,
        fetchedAt: fetchedAt,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(CachedTermSchedule cached) async {
    final termId = cached.schedule.termId;
    if (termId.isEmpty) return;
    final entryMap = <String, dynamic>{
      'fetchedAt': cached.fetchedAt.toIso8601String(),
      'schedule': FileScheduleCache.scheduleToJson(cached.schedule),
    };
    await _store.updateRawTerm(termId, (_) => entryMap, scope: cached.baseUrl);
  }

  @override
  Future<void> clear() => _store.clear();
}

/// 占位实现：目录尚未初始化前空转。
class LateTermScheduleCache implements TermScheduleCache {
  @override
  Future<CachedTermSchedule?> load(
    String termId, {
    required String baseUrl,
  }) async => null;

  @override
  Future<void> save(CachedTermSchedule cached) async {}

  @override
  Future<void> clear() async {}
}

/// 内存实现：单元测试用。
class InMemoryTermScheduleCache implements TermScheduleCache {
  final Map<String, CachedTermSchedule> _data = <String, CachedTermSchedule>{};

  @override
  Future<CachedTermSchedule?> load(
    String termId, {
    required String baseUrl,
  }) async {
    final hit = _data[termId];
    if (hit == null || !sameSchool(hit.baseUrl, baseUrl)) return null;
    return hit;
  }

  @override
  Future<void> save(CachedTermSchedule cached) async {
    _data[cached.schedule.termId] = cached;
  }

  @override
  Future<void> clear() async => _data.clear();
}
