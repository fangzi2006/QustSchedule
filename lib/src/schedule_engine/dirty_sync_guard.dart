/// 脏同步熔断器（纯 Dart，零 Flutter 依赖）。
///
/// 防止教务选课期临时清空、维护返回空数组或残缺数据时覆盖本地课表、
/// 进而误判为“教务全量删课”。
library;

import 'package:zf_academic/zf_academic.dart';

enum DirtySyncVerdict {
  /// 正常放行。
  allow,

  /// 同校同学期原本有课，新拉取却为空表。
  blockEmpty,

  /// 同校同学期课程数骤降超过阈值，疑似接口残缺。
  blockSharpDrop,
}

class DirtySyncDecision {
  const DirtySyncDecision({
    required this.verdict,
    required this.previousCount,
    required this.fetchedCount,
    this.reason = '',
  });

  final DirtySyncVerdict verdict;
  final int previousCount;
  final int fetchedCount;
  final String reason;

  bool get allowed => verdict == DirtySyncVerdict.allow;
}

/// 评估新拉取的教务课表是否允许覆盖本地缓存与参与三方合并。
///
/// - 首次拉取（`previous == null`）或跨学期切换（`termId` 不同）一律放行；
/// - 同学期原本 `>= 3` 条却返回空表 → [DirtySyncVerdict.blockEmpty]；
/// - 同学期原本 `>= 6` 条且新拉取不足原数量 30% → [DirtySyncVerdict.blockSharpDrop]。
DirtySyncDecision evaluateDirtySync({
  required Schedule? previous,
  required Schedule fetched,
}) {
  if (previous == null || previous.termId != fetched.termId) {
    return DirtySyncDecision(
      verdict: DirtySyncVerdict.allow,
      previousCount: previous?.entries.length ?? 0,
      fetchedCount: fetched.entries.length,
    );
  }
  final prevCount = previous.entries.length;
  final nextCount = fetched.entries.length;

  if (prevCount >= 3 && nextCount == 0) {
    return DirtySyncDecision(
      verdict: DirtySyncVerdict.blockEmpty,
      previousCount: prevCount,
      fetchedCount: nextCount,
      reason: '教务返回空课表（原 $prevCount 条），已保护本地课表不被清空',
    );
  }
  if (prevCount >= 6 && nextCount * 10 < prevCount * 3) {
    return DirtySyncDecision(
      verdict: DirtySyncVerdict.blockSharpDrop,
      previousCount: prevCount,
      fetchedCount: nextCount,
      reason: '课程数量异常骤减（$prevCount → $nextCount 条），疑似教务维护中',
    );
  }
  return DirtySyncDecision(
    verdict: DirtySyncVerdict.allow,
    previousCount: prevCount,
    fetchedCount: nextCount,
  );
}
