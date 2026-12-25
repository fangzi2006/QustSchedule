/// 课表自动同步三方合并引擎（纯 Dart，零 Flutter 依赖）。
///
/// 职责：在教务原始课表更新后，将新课表（R）与本地基准快照（B）及用户补丁（U）
/// 按“单次课原子实例”做三方比对，处理：
///  - 无变化（UNCHANGED）
///  - 教务已收敛（CONVERGED → 自动清理冗余补丁）
///  - 不同属性自动合并（AUTO_MERGED → 互不覆盖并推进基准）
///  - 同字段冲突 / 教务删课（CONFLICT → 写入冲突收件箱，不覆盖用户视图）
///  - 隐藏+自建同名撞车（SHADOW_DUPLICATE → 给出温和去重建议）
library;

import 'package:zf_academic/zf_academic.dart';

import '../stable_hash.dart';
import 'schedule_overlay.dart';

/// 已解决非去重冲突记录的最长保留窗口，超期在同步时自动清理防 JSON 无限增长。
const Duration resolvedConflictRetention = Duration(days: 30);

/// 已解决非去重冲突记录的最多保留条数上限。
const int maxRetainedResolvedConflicts = 32;

class SyncReconcileResult {
  const SyncReconcileResult({
    required this.overlay,
    this.convergedCount = 0,
    this.autoMergedCount = 0,
    this.removedConflictCount = 0,
    this.prunedResolvedCount = 0,
    this.newConflicts = const <SyncConflictRecord>[],
  });

  final ScheduleOverlay overlay;
  final int convergedCount;
  final int autoMergedCount;
  final int removedConflictCount;
  final int prunedResolvedCount;
  final List<SyncConflictRecord> newConflicts;

  bool get hasChanges =>
      convergedCount > 0 ||
      autoMergedCount > 0 ||
      removedConflictCount > 0 ||
      prunedResolvedCount > 0 ||
      newConflicts.isNotEmpty;
}

class _AtomicOfficial {
  const _AtomicOfficial({required this.anchor, required this.snapshot});

  final OriginAnchor anchor;
  final LessonSnapshot snapshot;
}

Map<String, _AtomicOfficial> _expandOfficial(Schedule schedule, int maxWeek) {
  final map = <String, _AtomicOfficial>{};
  for (final entry in schedule.entries) {
    final uid = courseUidOf(entry, schedule.termId);
    final weeks = entry.weeks.isEmpty
        ? <int>[for (var w = 1; w <= maxWeek; w++) w]
        : entry.weeks;
    final teacher = entry.teacher?.trim() ?? '';
    final location = entry.location?.trim() ?? '';
    for (final week in weeks) {
      final anchor = OriginAnchor(
        courseUid: uid,
        week: week,
        day: entry.day,
        startPeriod: entry.startPeriod,
        endPeriod: entry.endPeriod,
      );
      map[anchor.key] = _AtomicOfficial(
        anchor: anchor,
        snapshot: LessonSnapshot(
          week: week,
          day: entry.day,
          startPeriod: entry.startPeriod,
          endPeriod: entry.endPeriod,
          name: entry.name,
          teacher: teacher,
          location: location,
        ),
      );
    }
  }
  return map;
}

/// 在同 `courseUid` 的“新增原子”索引中推断教务是移动（同周优先，其次相邻周）还是删除。
_AtomicOfficial? _inferMovedAtom({
  required OriginAnchor origin,
  required Map<String, List<_AtomicOfficial>> addedAtomsByUid,
  required Set<String> claimedKeys,
}) {
  final candidates = addedAtomsByUid[origin.courseUid];
  if (candidates == null || candidates.isEmpty) return null;
  final sameWeek = <_AtomicOfficial>[];
  final adjWeek = <_AtomicOfficial>[];
  for (final atom in candidates) {
    if (claimedKeys.contains(atom.anchor.key)) continue;
    final weekDiff = (atom.anchor.week - origin.week).abs();
    if (weekDiff == 0) {
      sameWeek.add(atom);
    } else if (weekDiff == 1) {
      adjWeek.add(atom);
    }
  }
  if (sameWeek.length == 1) return sameWeek.first;
  if (sameWeek.isEmpty && adjWeek.length == 1) return adjWeek.first;
  return null;
}

Set<String> _diffFields(LessonSnapshot a, LessonSnapshot b) {
  final fields = <String>{};
  if (a.week != b.week) fields.add('week');
  if (a.day != b.day) fields.add('day');
  if (a.startPeriod != b.startPeriod || a.endPeriod != b.endPeriod) {
    fields.add('period');
  }
  if (a.name != b.name) fields.add('name');
  if (a.teacher != b.teacher) fields.add('teacher');
  if (a.location != b.location) fields.add('location');
  return fields;
}

String _conflictId(String prefix, String key) => '${prefix}_${fnv1a32Hex(key)}';

String _aggregateSlotValues(Iterable<String> values) {
  final unique = values.toSet().toList()..sort();
  return unique.join(' / ');
}

bool _hasCourseFieldConflict({
  required String? userValue,
  required String? baseValue,
  required Set<String> remoteValues,
  required String aggregatedRemote,
}) {
  if (userValue == null || baseValue == null) return false;
  if (aggregatedRemote == baseValue) return false;
  if (remoteValues.length == 1 && remoteValues.first == userValue) {
    return false;
  }
  final baseParts = <String>{baseValue, ...baseValue.split(' / ')};
  return remoteValues.any((v) => !baseParts.contains(v) && v != userValue);
}

/// 执行一次教务同步的三方合并。
SyncReconcileResult reconcileScheduleSync({
  required Schedule? previous,
  required Schedule fetched,
  required ScheduleOverlay overlay,
  required int maxWeek,
  DateTime? now,
}) {
  final timestamp = now ?? DateTime.now();
  final prevAtoms = previous == null
      ? const <String, _AtomicOfficial>{}
      : _expandOfficial(previous, maxWeek);
  final nextAtoms = _expandOfficial(fetched, maxWeek);

  final nextLessonPatches = <LessonPatch>[];
  final newConflicts = <SyncConflictRecord>[];
  final claimedMovedKeys = <String>{};
  var convergedCount = 0;
  var autoMergedCount = 0;

  // 0) 逐条比对整门课补丁（CoursePatch）
  final prevEntriesByUid = <String, List<ScheduleEntry>>{};
  if (previous != null) {
    for (final entry in previous.entries) {
      final uid = courseUidOf(entry, previous.termId);
      (prevEntriesByUid[uid] ??= <ScheduleEntry>[]).add(entry);
    }
  }
  final entriesByUid = <String, List<ScheduleEntry>>{};
  for (final entry in fetched.entries) {
    final uid = courseUidOf(entry, fetched.termId);
    (entriesByUid[uid] ??= <ScheduleEntry>[]).add(entry);
  }
  final nextCoursePatches = <CoursePatch>[];
  for (final cp in overlay.coursePatches) {
    final remoteList = entriesByUid[cp.courseUid];
    if (remoteList == null || remoteList.isEmpty) {
      if (cp.hidden) {
        convergedCount++;
        continue;
      }
      nextCoursePatches.add(cp);
      if (!cp.remoteDeletedAcknowledged) {
        final prevSample = prevEntriesByUid[cp.courseUid]?.firstOrNull;
        final prevWeek = prevSample != null && prevSample.weeks.isNotEmpty
            ? prevSample.weeks.first
            : 1;
        final baseDay = prevSample?.day ?? 1;
        final baseStart = prevSample?.startPeriod ?? 1;
        final baseEnd = prevSample?.endPeriod ?? 2;
        final baseName = cp.baseName ?? prevSample?.name ?? cp.name ?? '';
        final baseTeacher =
            cp.baseTeacher ?? (prevSample?.teacher?.trim() ?? '');
        final baseLocation =
            cp.baseLocation ?? (prevSample?.location?.trim() ?? '');
        final cid = _conflictId('cp_del', cp.id);
        newConflicts.add(
          SyncConflictRecord(
            id: cid,
            kind: SyncConflictKind.remoteDeleted,
            courseUid: cp.courseUid,
            patchId: cp.id,
            title: cp.name ?? (baseName.isNotEmpty ? baseName : cp.courseUid),
            summary: '教务已取消整门课程，但你曾做过修改',
            base: LessonSnapshot(
              week: prevWeek,
              day: baseDay,
              startPeriod: baseStart,
              endPeriod: baseEnd,
              name: baseName,
              teacher: baseTeacher,
              location: baseLocation,
            ),
            user: LessonSnapshot(
              week: prevWeek,
              day: baseDay,
              startPeriod: baseStart,
              endPeriod: baseEnd,
              name: cp.name ?? baseName,
              teacher: cp.teacher ?? baseTeacher,
              location: cp.location ?? baseLocation,
            ),
            detectedAt: timestamp,
          ),
        );
      }
      continue;
    }

    final sample = remoteList.first;
    final remoteNames = <String>{for (final e in remoteList) e.name};
    final remoteTeachers = <String>{
      for (final e in remoteList) e.teacher?.trim() ?? '',
    };
    final remoteLocs = <String>{
      for (final e in remoteList) e.location?.trim() ?? '',
    };
    final rName = _aggregateSlotValues(remoteNames);
    final rTeacher = _aggregateSlotValues(remoteTeachers);
    final rLoc = _aggregateSlotValues(remoteLocs);
    final rFp = fnv1a32Hex('$rName|$rTeacher|$rLoc');

    // 检查教务是否已收敛为用户修改的整门课属性（多时段课程需全部时段一致）
    final nameConverged =
        cp.name == null ||
        (remoteNames.length == 1 && remoteNames.first == cp.name);
    final teacherConverged =
        cp.teacher == null ||
        (remoteTeachers.length == 1 && remoteTeachers.first == cp.teacher);
    final locConverged =
        cp.location == null ||
        (remoteLocs.length == 1 && remoteLocs.first == cp.location);
    if (!cp.hidden &&
        (cp.note == null || cp.note!.isEmpty) &&
        nameConverged &&
        teacherConverged &&
        locConverged) {
      convergedCount++;
      continue;
    }

    // 检查全部时段是否存在同字段冲突（任意时段偏离基准且与用户修改不同均视为冲突）
    final nameConflict = _hasCourseFieldConflict(
      userValue: cp.name,
      baseValue: cp.baseName,
      remoteValues: remoteNames,
      aggregatedRemote: rName,
    );
    final teacherConflict = _hasCourseFieldConflict(
      userValue: cp.teacher,
      baseValue: cp.baseTeacher,
      remoteValues: remoteTeachers,
      aggregatedRemote: rTeacher,
    );
    final locConflict = _hasCourseFieldConflict(
      userValue: cp.location,
      baseValue: cp.baseLocation,
      remoteValues: remoteLocs,
      aggregatedRemote: rLoc,
    );

    if (!cp.hidden && (nameConflict || teacherConflict || locConflict)) {
      nextCoursePatches.add(
        cp.remoteDeletedAcknowledged
            ? cp.copyWith(remoteDeletedAcknowledged: false)
            : cp,
      );
      if (rFp == cp.acknowledgedRemoteFingerprint) continue;
      final cid = _conflictId('cp', '${cp.id}|$rFp');
      newConflicts.add(
        SyncConflictRecord(
          id: cid,
          kind: SyncConflictKind.fieldConflict,
          courseUid: cp.courseUid,
          patchId: cp.id,
          title: cp.name ?? cp.baseName ?? rName,
          summary: '教务更新了整门课信息，与你的修改冲突',
          base: LessonSnapshot(
            week: 1,
            day: sample.day,
            startPeriod: sample.startPeriod,
            endPeriod: sample.endPeriod,
            name: cp.baseName ?? rName,
            teacher: cp.baseTeacher ?? rTeacher,
            location: cp.baseLocation ?? rLoc,
          ),
          user: LessonSnapshot(
            week: 1,
            day: sample.day,
            startPeriod: sample.startPeriod,
            endPeriod: sample.endPeriod,
            name: cp.name ?? cp.baseName ?? rName,
            teacher: cp.teacher ?? cp.baseTeacher ?? rTeacher,
            location: cp.location ?? cp.baseLocation ?? rLoc,
          ),
          remote: LessonSnapshot(
            week: 1,
            day: sample.day,
            startPeriod: sample.startPeriod,
            endPeriod: sample.endPeriod,
            name: rName,
            teacher: rTeacher,
            location: rLoc,
          ),
          detectedAt: timestamp,
        ),
      );
      continue;
    }

    // 无冲突：推进基准快照
    final baseChanged =
        (cp.baseName != null && cp.baseName != rName) ||
        (cp.baseTeacher != null && cp.baseTeacher != rTeacher) ||
        (cp.baseLocation != null && cp.baseLocation != rLoc) ||
        cp.remoteDeletedAcknowledged;
    if (baseChanged) autoMergedCount++;
    nextCoursePatches.add(
      cp.copyWith(
        baseName: rName,
        baseTeacher: rTeacher,
        baseLocation: rLoc,
        remoteDeletedAcknowledged: false,
      ),
    );
  }

  // 1) 逐条比对单次课补丁（LessonPatch）
  // 仅当存在 previous 基线时才可识别「新增原子」并推断教务移动，避免 previous==null 时误匹配相邻周无关课。
  final addedAtomsByUid = <String, List<_AtomicOfficial>>{};
  if (previous != null && overlay.lessonPatches.isNotEmpty) {
    for (final entry in nextAtoms.entries) {
      if (prevAtoms.containsKey(entry.key)) continue;
      final atom = entry.value;
      (addedAtomsByUid[atom.anchor.courseUid] ??= <_AtomicOfficial>[]).add(
        atom,
      );
    }
  }
  for (final patch in overlay.lessonPatches) {
    var remote = nextAtoms[patch.origin.key];
    if (remote == null && previous != null) {
      remote = _inferMovedAtom(
        origin: patch.origin,
        addedAtomsByUid: addedAtomsByUid,
        claimedKeys: claimedMovedKeys,
      );
      if (remote != null) claimedMovedKeys.add(remote.anchor.key);
    }

    // 教务已删除该课次
    if (remote == null) {
      if (patch.hidden) {
        convergedCount++;
        continue;
      }
      nextLessonPatches.add(patch);
      if (!patch.remoteDeletedAcknowledged) {
        final cid = _conflictId('del', patch.id);
        newConflicts.add(
          SyncConflictRecord(
            id: cid,
            kind: SyncConflictKind.remoteDeleted,
            courseUid: patch.origin.courseUid,
            patchId: patch.id,
            title: patch.name ?? patch.baseSnapshot.name,
            summary: '教务已取消第 ${patch.origin.week} 周该次课程，但你曾做过修改',
            base: patch.baseSnapshot,
            user: patch.applyTo(patch.baseSnapshot),
            detectedAt: timestamp,
          ),
        );
      }
      continue;
    }

    final b = patch.baseSnapshot;
    final r = remote.snapshot;
    final u = patch.applyTo(b);

    // 教务无变化
    if (r == b) {
      nextLessonPatches.add(
        patch.remoteDeletedAcknowledged
            ? patch.copyWith(remoteDeletedAcknowledged: false)
            : patch,
      );
      continue;
    }

    // 教务已收敛为用户期望结果（如双方都调到了同一时间/地点；若用户保留了备注则不丢弃）
    if (!patch.hidden &&
        (patch.note == null || patch.note!.trim().isEmpty) &&
        r == u) {
      convergedCount++;
      continue;
    }

    final changedBU = _diffFields(b, u);
    final changedBR = _diffFields(b, r);
    final overlap = changedBU.intersection(changedBR);

    // 不同属性修改且未隐藏 → 无冲突自动合并（anchor 始终对齐教务最新位置，避免与 projection 脱钩）
    if (!patch.hidden && overlap.isEmpty) {
      nextLessonPatches.add(
        patch.copyWith(
          origin: remote.anchor,
          baseSnapshot: r,
          clearAcknowledged: true,
          remoteDeletedAcknowledged: false,
        ),
      );
      autoMergedCount++;
      continue;
    }

    // 同字段冲突（或对已隐藏课的教务变更）
    nextLessonPatches.add(
      patch.remoteDeletedAcknowledged
          ? patch.copyWith(remoteDeletedAcknowledged: false)
          : patch,
    );
    if (r.fingerprint == patch.acknowledgedRemoteFingerprint) {
      continue;
    }
    final cid = _conflictId('fld', '${patch.id}|${r.fingerprint}');
    newConflicts.add(
      SyncConflictRecord(
        id: cid,
        kind: SyncConflictKind.fieldConflict,
        courseUid: patch.origin.courseUid,
        patchId: patch.id,
        title: u.name,
        summary: '第 ${patch.origin.week} 周教务调整与你的修改冲突',
        base: b,
        user: u,
        remote: r,
        detectedAt: timestamp,
      ),
    );
  }

  // 2) 检测“隐藏原课 + 自建同名课”后教务同格排入同名课的去重建议
  final hiddenNames = <String>{};
  final hiddenCourseUids = <String>{};
  final hiddenOriginKeys = <String>{};
  for (final cp in nextCoursePatches) {
    if (cp.hidden) {
      hiddenCourseUids.add(cp.courseUid);
      if (cp.baseName != null) {
        hiddenNames.add(normalizeCourseName(cp.baseName!));
      }
    }
  }
  for (final lp in nextLessonPatches) {
    if (lp.hidden) {
      hiddenOriginKeys.add(lp.origin.key);
      hiddenNames.add(normalizeCourseName(lp.baseSnapshot.name));
    }
  }

  final matchedShadowIds = <String>{};
  if (hiddenNames.isNotEmpty && overlay.customCourses.isNotEmpty) {
    final ignoredShadowIds = <String>{
      for (final c in overlay.syncConflicts)
        if (c.resolved && c.kind == SyncConflictKind.shadowDuplicate) c.id,
    };
    final remoteEntriesWithName =
        <({ScheduleEntry entry, String uid, String normName})>[
          for (final entry in fetched.entries)
            if (!hiddenCourseUids.contains(courseUidOf(entry, fetched.termId)))
              (
                entry: entry,
                uid: courseUidOf(entry, fetched.termId),
                normName: normalizeCourseName(entry.name),
              ),
        ];
    for (final custom in overlay.customCourses) {
      final normCustom = normalizeCourseName(custom.name);
      if (!hiddenNames.contains(normCustom)) continue;
      final customWeekSet = custom.weeks.toSet();
      LessonSnapshot? matchedRemote;
      for (final item in remoteEntriesWithName) {
        final e = item.entry;
        if (e.day != custom.day ||
            e.startPeriod != custom.startPeriod ||
            e.endPeriod != custom.endPeriod ||
            item.normName != normCustom) {
          continue;
        }
        bool isLessonHidden(int week) {
          if (hiddenOriginKeys.isEmpty) return false;
          final anchor = OriginAnchor(
            courseUid: item.uid,
            week: week,
            day: e.day,
            startPeriod: e.startPeriod,
            endPeriod: e.endPeriod,
          );
          return hiddenOriginKeys.contains(anchor.key);
        }

        int? matchedWeek;
        if (e.weeks.isEmpty) {
          for (var w = 1; w <= maxWeek; w++) {
            if (customWeekSet.contains(w) && !isLessonHidden(w)) {
              matchedWeek = w;
              break;
            }
          }
        } else {
          for (final w in e.weeks) {
            if (w >= 1 &&
                w <= maxWeek &&
                customWeekSet.contains(w) &&
                !isLessonHidden(w)) {
              matchedWeek = w;
              break;
            }
          }
        }
        if (matchedWeek != null) {
          matchedRemote = LessonSnapshot(
            week: matchedWeek,
            day: e.day,
            startPeriod: e.startPeriod,
            endPeriod: e.endPeriod,
            name: e.name,
            teacher: e.teacher?.trim() ?? '',
            location: e.location?.trim() ?? '',
          );
          break;
        }
      }
      if (matchedRemote == null) continue;
      final cid = _conflictId(
        'shd',
        '${custom.id}|${matchedRemote.fingerprint}',
      );
      matchedShadowIds.add(cid);
      if (ignoredShadowIds.contains(cid)) continue;
      newConflicts.add(
        SyncConflictRecord(
          id: cid,
          kind: SyncConflictKind.shadowDuplicate,
          courseUid: custom.courseUid,
          customCourseId: custom.id,
          title: custom.name,
          summary: '教务已在该时段排入同名课程，可合并去重',
          remote: matchedRemote,
          detectedAt: timestamp,
        ),
      );
    }
  }

  // 3) 合并冲突列表并清理过期/孤儿已解决记录，防止 overlay JSON 无限增长
  final activePatchIds = <String>{
    for (final p in nextCoursePatches) p.id,
    for (final p in nextLessonPatches) p.id,
  };
  final activeCustomIds = <String>{for (final c in overlay.customCourses) c.id};
  final existingById = <String, SyncConflictRecord>{
    for (final c in overlay.syncConflicts) c.id: c,
  };
  final retainedShadowResolved = <SyncConflictRecord>[];
  final retainedPatchResolved = <SyncConflictRecord>[];
  var totalPrevResolved = 0;
  for (final c in overlay.syncConflicts) {
    if (!c.resolved) continue;
    totalPrevResolved++;
    if (c.kind == SyncConflictKind.shadowDuplicate) {
      if (c.customCourseId != null &&
          activeCustomIds.contains(c.customCourseId) &&
          matchedShadowIds.contains(c.id)) {
        retainedShadowResolved.add(c);
      }
    } else if (c.patchId != null &&
        activePatchIds.contains(c.patchId) &&
        timestamp.difference(c.detectedAt) <= resolvedConflictRetention) {
      retainedPatchResolved.add(c);
    }
  }
  if (retainedPatchResolved.length > maxRetainedResolvedConflicts) {
    retainedPatchResolved.sort((a, b) => b.detectedAt.compareTo(a.detectedAt));
    retainedPatchResolved.removeRange(
      maxRetainedResolvedConflicts,
      retainedPatchResolved.length,
    );
  }
  final mergedConflicts = <SyncConflictRecord>[
    ...retainedShadowResolved,
    ...retainedPatchResolved,
  ];
  final prunedResolvedCount =
      totalPrevResolved -
      (retainedShadowResolved.length + retainedPatchResolved.length);
  final trulyNew = <SyncConflictRecord>[];
  final retainedUnresolvedIds = <String>{};
  for (final c in newConflicts) {
    final existing = existingById[c.id];
    if (existing != null && existing.resolved) continue;
    mergedConflicts.add(c);
    retainedUnresolvedIds.add(c.id);
    if (existing == null) trulyNew.add(c);
  }
  var removedConflictCount = 0;
  for (final c in overlay.syncConflicts) {
    if (!c.resolved && !retainedUnresolvedIds.contains(c.id)) {
      removedConflictCount++;
    }
  }

  return SyncReconcileResult(
    overlay: overlay.copyWith(
      coursePatches: nextCoursePatches,
      lessonPatches: nextLessonPatches,
      syncConflicts: mergedConflicts,
    ),
    convergedCount: convergedCount,
    autoMergedCount: autoMergedCount,
    removedConflictCount: removedConflictCount,
    prunedResolvedCount: prunedResolvedCount,
    newConflicts: trulyNew,
  );
}

LessonPatch _rebaseLessonPatchKeepUser(
  LessonPatch patch,
  SyncConflictRecord conflict,
) {
  if (conflict.kind == SyncConflictKind.remoteDeleted) {
    return patch.copyWith(remoteDeletedAcknowledged: true);
  }
  final remote = conflict.remote;
  if (remote == null) return patch;
  final nextOrigin = OriginAnchor(
    courseUid: patch.origin.courseUid,
    week: remote.week,
    day: remote.day,
    startPeriod: remote.startPeriod,
    endPeriod: remote.endPeriod,
  );
  if (patch.hidden) {
    return patch.copyWith(
      origin: nextOrigin,
      baseSnapshot: remote,
      acknowledgedRemoteFingerprint: remote.fingerprint,
    );
  }
  // 将用户冲突前的完整期望态 U 相对新基准 R 重写为增量补丁，
  // 杜绝 R 中用户未显式覆盖的字段在推进 baseSnapshot 后被静默采纳。
  final desired = patch.applyTo(patch.baseSnapshot);
  return patch.copyWith(
    origin: nextOrigin,
    targetWeek: desired.week != remote.week ? desired.week : null,
    clearTargetWeek: desired.week == remote.week,
    targetDay: desired.day != remote.day ? desired.day : null,
    clearTargetDay: desired.day == remote.day,
    targetStartPeriod: desired.startPeriod != remote.startPeriod
        ? desired.startPeriod
        : null,
    clearTargetStartPeriod: desired.startPeriod == remote.startPeriod,
    targetEndPeriod: desired.endPeriod != remote.endPeriod
        ? desired.endPeriod
        : null,
    clearTargetEndPeriod: desired.endPeriod == remote.endPeriod,
    name: desired.name != remote.name ? desired.name : null,
    clearName: desired.name == remote.name,
    teacher: desired.teacher != remote.teacher ? desired.teacher : null,
    clearTeacher: desired.teacher == remote.teacher,
    location: desired.location != remote.location ? desired.location : null,
    clearLocation: desired.location == remote.location,
    baseSnapshot: remote,
    acknowledgedRemoteFingerprint: remote.fingerprint,
  );
}

String? _resolveKeepUserCourseField({
  required String? userValue,
  required String? baseValue,
  required String? conflictUserValue,
  required String remoteValue,
}) {
  // 用户显式覆写过的字段：只要与远端不同即保留用户期望值。
  if (userValue != null) {
    return userValue != remoteValue ? userValue : null;
  }
  // 多时段聚合字段（"A101 / B202"）绝不能用单时段基准覆写整门课，防串改其余时段。
  if (remoteValue.contains(' / ')) return null;
  final desired = baseValue ?? conflictUserValue ?? remoteValue;
  if (desired.contains(' / ')) return null;
  return desired != remoteValue ? desired : null;
}

CoursePatch _rebaseCoursePatchKeepUser(
  CoursePatch patch,
  SyncConflictRecord conflict,
) {
  if (conflict.kind == SyncConflictKind.remoteDeleted) {
    return patch.copyWith(remoteDeletedAcknowledged: true);
  }
  final remote = conflict.remote;
  if (remote == null) return patch;
  final rFp = fnv1a32Hex('${remote.name}|${remote.teacher}|${remote.location}');
  if (patch.hidden) {
    return patch.copyWith(
      baseName: remote.name,
      baseTeacher: remote.teacher,
      baseLocation: remote.location,
      acknowledgedRemoteFingerprint: rFp,
    );
  }
  final nextName = _resolveKeepUserCourseField(
    userValue: patch.name,
    baseValue: patch.baseName,
    conflictUserValue: conflict.user?.name,
    remoteValue: remote.name,
  );
  final nextTeacher = _resolveKeepUserCourseField(
    userValue: patch.teacher,
    baseValue: patch.baseTeacher,
    conflictUserValue: conflict.user?.teacher,
    remoteValue: remote.teacher,
  );
  final nextLocation = _resolveKeepUserCourseField(
    userValue: patch.location,
    baseValue: patch.baseLocation,
    conflictUserValue: conflict.user?.location,
    remoteValue: remote.location,
  );
  return patch.copyWith(
    name: nextName,
    clearName: nextName == null,
    teacher: nextTeacher,
    clearTeacher: nextTeacher == null,
    location: nextLocation,
    clearLocation: nextLocation == null,
    baseName: remote.name,
    baseTeacher: remote.teacher,
    baseLocation: remote.location,
    acknowledgedRemoteFingerprint: rFp,
  );
}

/// 决策：保留我的调整（记录教务指纹并锁定用户完整期望值，下次同指纹同步不再重复报错）。
ScheduleOverlay resolveConflictKeepUser(
  ScheduleOverlay overlay,
  String conflictId,
) {
  final conflict = overlay.syncConflicts
      .where((c) => c.id == conflictId)
      .firstOrNull;
  if (conflict == null) return overlay;

  final updatedPatches = <LessonPatch>[
    for (final p in overlay.lessonPatches)
      if (p.id == conflict.patchId)
        _rebaseLessonPatchKeepUser(p, conflict)
      else
        p,
  ];

  final updatedCoursePatches = <CoursePatch>[
    for (final cp in overlay.coursePatches)
      if (cp.id == conflict.patchId)
        _rebaseCoursePatchKeepUser(cp, conflict)
      else
        cp,
  ];

  final updatedConflicts = <SyncConflictRecord>[
    for (final c in overlay.syncConflicts)
      if (c.id == conflictId) c.copyWith(resolved: true) else c,
  ];

  return overlay.copyWith(
    coursePatches: updatedCoursePatches,
    lessonPatches: updatedPatches,
    syncConflicts: updatedConflicts,
  );
}

/// 决策：采用教务最新（移除冲突补丁并清理关联冲突记录，立即生效教务最新安排）。
ScheduleOverlay resolveConflictAcceptRemote(
  ScheduleOverlay overlay,
  String conflictId,
) {
  final conflict = overlay.syncConflicts
      .where((c) => c.id == conflictId)
      .firstOrNull;
  if (conflict == null) return overlay;

  final updatedCoursePatches = overlay.coursePatches
      .where((p) => p.id != conflict.patchId)
      .toList();
  final updatedPatches = overlay.lessonPatches
      .where((p) => p.id != conflict.patchId)
      .toList();
  final updatedConflicts = overlay.syncConflicts
      .where(
        (c) =>
            c.id != conflictId &&
            (conflict.patchId == null || c.patchId != conflict.patchId),
      )
      .toList();

  return overlay.copyWith(
    coursePatches: updatedCoursePatches,
    lessonPatches: updatedPatches,
    syncConflicts: updatedConflicts,
  );
}

/// 决策（教务删课冲突）：将原修改转为独立自建课保留，并清理原补丁及关联冲突记录。
ScheduleOverlay resolveConflictConvertToCustom(
  ScheduleOverlay overlay,
  String conflictId, {
  required String newCustomId,
}) {
  final conflict = overlay.syncConflicts
      .where((c) => c.id == conflictId)
      .firstOrNull;
  if (conflict == null || conflict.user == null) return overlay;
  final u = conflict.user!;

  final custom = CustomCourse(
    id: newCustomId,
    name: u.name,
    teacher: u.teacher,
    location: u.location,
    day: u.day,
    startPeriod: u.startPeriod,
    endPeriod: u.endPeriod,
    weeks: <int>[u.week],
    followDayOverride: true,
  );

  return overlay.copyWith(
    customCourses: <CustomCourse>[...overlay.customCourses, custom],
    coursePatches: overlay.coursePatches
        .where((p) => p.id != conflict.patchId)
        .toList(),
    lessonPatches: overlay.lessonPatches
        .where((p) => p.id != conflict.patchId)
        .toList(),
    syncConflicts: overlay.syncConflicts
        .where(
          (c) =>
              c.id != conflictId &&
              (conflict.patchId == null || c.patchId != conflict.patchId),
        )
        .toList(),
  );
}

/// 决策（隐藏+自建去重建议）：合并去重（删除重复自建课，保留教务课）或忽略建议。
ScheduleOverlay resolveShadowDuplicate(
  ScheduleOverlay overlay,
  String conflictId, {
  required bool removeCustomCourse,
}) {
  final conflict = overlay.syncConflicts
      .where((c) => c.id == conflictId)
      .firstOrNull;
  if (conflict == null) return overlay;

  return overlay.copyWith(
    customCourses: removeCustomCourse
        ? overlay.customCourses
              .where((c) => c.id != conflict.customCourseId)
              .toList()
        : overlay.customCourses,
    syncConflicts: removeCustomCourse
        ? overlay.syncConflicts
              .where(
                (c) =>
                    c.id != conflictId &&
                    (conflict.customCourseId == null ||
                        c.customCourseId != conflict.customCourseId),
              )
              .toList()
        : <SyncConflictRecord>[
            for (final c in overlay.syncConflicts)
              if (c.id == conflictId) c.copyWith(resolved: true) else c,
          ],
  );
}

// ---------------------------------------------------------------------------
// 教务同步变动摘要（面向提示气泡：只含科目与变动维度，不含具体值）
// ---------------------------------------------------------------------------

/// 课表同步后的精简变动摘要，供右上角气泡展示。
class ScheduleSyncSummary {
  const ScheduleSyncSummary({
    required this.title,
    this.details = const <String>[],
    this.totalChanges = 0,
    this.isConflict = false,
  });

  final String title;
  final List<String> details;
  final int totalChanges;
  final bool isConflict;

  Duration get suggestedDuration => isConflict
      ? const Duration(seconds: 4)
      : (totalChanges <= 2 && details.length <= 2)
      ? const Duration(milliseconds: 3500)
      : const Duration(milliseconds: 4500);
}

const int _kMaxSummaryLines = 3;

String _sortedJoin(Iterable<String> items) =>
    (items.toList()..sort()).join('\x00');

String _weeksKey(List<int> weeks) =>
    weeks.isEmpty ? '' : (weeks.toSet().toList()..sort()).join(',');

String? _describeCourseEntriesDiff(
  List<ScheduleEntry> prev,
  List<ScheduleEntry> next,
) {
  String fullSig(ScheduleEntry e) =>
      '${e.day}|${e.startPeriod}|${e.endPeriod}|${_weeksKey(e.weeks)}|'
      '${e.location?.trim() ?? ''}|${e.teacher?.trim() ?? ''}|${e.name.trim()}';
  if (_sortedJoin(prev.map(fullSig)) == _sortedJoin(next.map(fullSig))) {
    return null;
  }

  bool diffBy(String Function(ScheduleEntry) keyOf, {bool asSet = false}) {
    final a = asSet ? prev.map(keyOf).toSet() : prev.map(keyOf);
    final b = asSet ? next.map(keyOf).toSet() : next.map(keyOf);
    return _sortedJoin(a) != _sortedJoin(b);
  }

  String slotKey(ScheduleEntry e) => '${e.day}|${e.startPeriod}|${e.endPeriod}';
  String slotWeekKey(ScheduleEntry e) => '${slotKey(e)}|${_weeksKey(e.weeks)}';

  final nameChanged = diffBy((e) => e.name.trim(), asSet: true);
  final timeChanged = diffBy(slotKey);
  final weeksChanged = timeChanged
      ? _weeksKey(<int>[for (final e in prev) ...e.weeks]) !=
            _weeksKey(<int>[for (final e in next) ...e.weeks])
      : diffBy(slotWeekKey);
  final slotFixed = !timeChanged && !weeksChanged;
  final locChanged = slotFixed
      ? diffBy((e) => '${slotWeekKey(e)}|${e.location?.trim() ?? ''}')
      : diffBy((e) => e.location?.trim() ?? '', asSet: true);
  final teacherChanged = slotFixed
      ? diffBy((e) => '${slotWeekKey(e)}|${e.teacher?.trim() ?? ''}')
      : diffBy((e) => e.teacher?.trim() ?? '', asSet: true);

  final dims = <String>[
    if (nameChanged) '名称',
    if (timeChanged) '时间',
    if (weeksChanged) '周次',
    if (locChanged) '地点',
    if (teacherChanged) '教师',
  ];
  final name = next.first.name.trim().isNotEmpty
      ? next.first.name.trim()
      : prev.first.name.trim();
  return dims.isEmpty ? '$name · 课程信息变动' : '$name · ${dims.join('、')}变动';
}

List<String> _diffRemarks(
  List<ScheduleRemark> prev,
  List<ScheduleRemark> next,
) {
  String sig(ScheduleRemark r) =>
      '${r.practical}|${r.content.trim()}|${r.courseName?.trim() ?? ''}|'
      '${r.teacher?.trim() ?? ''}|${r.weeks?.trim() ?? ''}|'
      '${r.location?.trim() ?? ''}';
  if (_sortedJoin(prev.map(sig)) == _sortedJoin(next.map(sig))) {
    return const <String>[];
  }
  String keyOf(ScheduleRemark r) {
    final name = r.courseName?.trim() ?? '';
    return '${r.practical}|${name.isNotEmpty ? 'n:$name' : 'c:${r.content.trim()}'}';
  }

  String labelOf(ScheduleRemark r) {
    final name = r.courseName?.trim() ?? '';
    if (name.isNotEmpty) return name;
    final c = r.content.trim();
    return c.length <= 14 ? c : '${c.substring(0, 14)}…';
  }

  final prevMap = <String, List<ScheduleRemark>>{};
  for (final r in prev) {
    (prevMap[keyOf(r)] ??= <ScheduleRemark>[]).add(r);
  }
  final nextMap = <String, List<ScheduleRemark>>{};
  for (final r in next) {
    (nextMap[keyOf(r)] ??= <ScheduleRemark>[]).add(r);
  }

  return <String>[
    for (final e in nextMap.entries)
      if (!prevMap.containsKey(e.key))
        '${labelOf(e.value.first)} · '
            '${e.value.first.practical ? '新增实践课' : '新增其他课程'}'
      else if (_sortedJoin(prevMap[e.key]!.map(sig)) !=
          _sortedJoin(e.value.map(sig)))
        '${labelOf(e.value.first)} · 信息变动',
    for (final e in prevMap.entries)
      if (!nextMap.containsKey(e.key)) '${labelOf(e.value.first)} · 已取消',
  ];
}

/// 对比新旧课表与三方合并结果，生成精简变动摘要；无变动或不应对比时返回 `null`。
ScheduleSyncSummary? summarizeScheduleSyncChanges({
  required Schedule? previous,
  required Schedule fetched,
  SyncReconcileResult? reconcile,
}) {
  final conflictCount = reconcile?.newConflicts.length ?? 0;
  final autoSyncCount =
      (reconcile?.convergedCount ?? 0) + (reconcile?.autoMergedCount ?? 0);

  final changes = <String>[];
  if (previous != null && previous.termId == fetched.termId) {
    final prevByUid = <String, List<ScheduleEntry>>{};
    for (final e in previous.entries) {
      (prevByUid[courseUidOf(e, previous.termId)] ??= <ScheduleEntry>[]).add(e);
    }
    final nextByUid = <String, List<ScheduleEntry>>{};
    for (final e in fetched.entries) {
      (nextByUid[courseUidOf(e, fetched.termId)] ??= <ScheduleEntry>[]).add(e);
    }
    for (final e in nextByUid.entries) {
      final prev = prevByUid[e.key];
      if (prev == null) {
        changes.add('${e.value.first.name.trim()} · 新增课程');
      } else {
        final diff = _describeCourseEntriesDiff(prev, e.value);
        if (diff != null) changes.add(diff);
      }
    }
    for (final e in prevByUid.entries) {
      if (!nextByUid.containsKey(e.key)) {
        changes.add('${e.value.first.name.trim()} · 已取消');
      }
    }
    changes.addAll(_diffRemarks(previous.remarks, fetched.remarks));
  }

  final total = changes.length;
  if (conflictCount > 0) {
    final extra = total > conflictCount ? total - conflictCount : 0;
    return ScheduleSyncSummary(
      title: '教务有 $conflictCount 项变动与你的修改冲突',
      details: <String>[extra > 0 ? '另有 $extra 项课表已更新，点右上角菜单查看' : '点右上角菜单查看'],
      totalChanges: total > conflictCount ? total : conflictCount,
      isConflict: true,
    );
  }
  if (total == 0) {
    return autoSyncCount > 0
        ? ScheduleSyncSummary(
            title: '课表已更新',
            details: <String>['已自动同步你的 $autoSyncCount 项修改'],
            totalChanges: autoSyncCount,
          )
        : null;
  }

  final details = <String>[
    ...changes.take(_kMaxSummaryLines),
    if (total > _kMaxSummaryLines) '…等共 $total 项',
    if (autoSyncCount > 0) '已自动同步你的 $autoSyncCount 项修改',
  ];
  return ScheduleSyncSummary(
    title: total == 1 ? '课表有更新' : '课表有 $total 项变动',
    details: List<String>.unmodifiable(details),
    totalChanges: total,
  );
}
