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

class SyncReconcileResult {
  const SyncReconcileResult({
    required this.overlay,
    this.convergedCount = 0,
    this.autoMergedCount = 0,
    this.removedConflictCount = 0,
    this.newConflicts = const <SyncConflictRecord>[],
  });

  final ScheduleOverlay overlay;
  final int convergedCount;
  final int autoMergedCount;
  final int removedConflictCount;
  final List<SyncConflictRecord> newConflicts;

  bool get hasChanges =>
      convergedCount > 0 ||
      autoMergedCount > 0 ||
      removedConflictCount > 0 ||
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

/// 在同 `courseUid` 的“新增原子”中推断教务是移动（同周优先，其次相邻周）还是删除。
_AtomicOfficial? _inferMovedAtom({
  required OriginAnchor origin,
  required Map<String, _AtomicOfficial> prevAtoms,
  required Map<String, _AtomicOfficial> nextAtoms,
  required Set<String> claimedKeys,
}) {
  final sameWeek = <_AtomicOfficial>[];
  final adjWeek = <_AtomicOfficial>[];
  for (final entry in nextAtoms.entries) {
    if (prevAtoms.containsKey(entry.key) || claimedKeys.contains(entry.key)) {
      continue;
    }
    final atom = entry.value;
    if (atom.anchor.courseUid != origin.courseUid) continue;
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
      continue;
    }
    final sample = remoteList.first;
    final rName = sample.name;
    final rTeacher = sample.teacher?.trim() ?? '';
    final rLoc = sample.location?.trim() ?? '';
    final allNamesMatch = remoteList.every((e) => e.name == rName);
    final allTeachersMatch = remoteList.every(
      (e) => (e.teacher?.trim() ?? '') == rTeacher,
    );
    final allLocsMatch = remoteList.every(
      (e) => (e.location?.trim() ?? '') == rLoc,
    );
    final rFp = fnv1a32Hex('$rName|$rTeacher|$rLoc');

    // 检查教务是否已收敛为用户修改的整门课属性（多时段课程需全部时段一致）
    final nameConverged =
        cp.name == null || (allNamesMatch && cp.name == rName);
    final teacherConverged =
        cp.teacher == null || (allTeachersMatch && cp.teacher == rTeacher);
    final locConverged =
        cp.location == null || (allLocsMatch && cp.location == rLoc);
    if (!cp.hidden &&
        (cp.note == null || cp.note!.isEmpty) &&
        nameConverged &&
        teacherConverged &&
        locConverged) {
      convergedCount++;
      continue;
    }

    // 检查是否存在同字段冲突
    final nameConflict =
        cp.name != null &&
        cp.baseName != null &&
        rName != cp.baseName &&
        rName != cp.name;
    final teacherConflict =
        cp.teacher != null &&
        cp.baseTeacher != null &&
        rTeacher != cp.baseTeacher &&
        rTeacher != cp.teacher;
    final locConflict =
        cp.location != null &&
        cp.baseLocation != null &&
        rLoc != cp.baseLocation &&
        rLoc != cp.location;

    if (!cp.hidden && (nameConflict || teacherConflict || locConflict)) {
      nextCoursePatches.add(cp);
      if (rFp == cp.acknowledgedRemoteFingerprint) continue;
      final cid = _conflictId('cp', '${cp.id}|$rFp');
      newConflicts.add(
        SyncConflictRecord(
          id: cid,
          kind: SyncConflictKind.fieldConflict,
          courseUid: cp.courseUid,
          patchId: cp.id,
          title: cp.name ?? rName,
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
            name: cp.name ?? rName,
            teacher: cp.teacher ?? rTeacher,
            location: cp.location ?? rLoc,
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
        (cp.baseLocation != null && cp.baseLocation != rLoc);
    if (baseChanged) autoMergedCount++;
    nextCoursePatches.add(
      cp.copyWith(baseName: rName, baseTeacher: rTeacher, baseLocation: rLoc),
    );
  }

  // 1) 逐条比对单次课补丁（LessonPatch）
  for (final patch in overlay.lessonPatches) {
    var remote = nextAtoms[patch.origin.key];
    if (remote == null) {
      remote = _inferMovedAtom(
        origin: patch.origin,
        prevAtoms: prevAtoms,
        nextAtoms: nextAtoms,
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
      nextLessonPatches.add(patch);
      continue;
    }

    // 教务已收敛为用户期望结果（如双方都调到了同一时间/地点）
    if (!patch.hidden && r == u) {
      convergedCount++;
      continue;
    }

    final changedBU = _diffFields(b, u);
    final changedBR = _diffFields(b, r);
    final overlap = changedBU.intersection(changedBR);

    // 不同属性修改且未隐藏 → 无冲突自动合并
    if (!patch.hidden && overlap.isEmpty) {
      final userChangedTime =
          changedBU.contains('week') ||
          changedBU.contains('day') ||
          changedBU.contains('period');
      nextLessonPatches.add(
        patch.copyWith(
          origin: userChangedTime ? patch.origin : remote.anchor,
          baseSnapshot: r,
          clearAcknowledged: true,
        ),
      );
      autoMergedCount++;
      continue;
    }

    // 同字段冲突（或对已隐藏课的教务变更）
    nextLessonPatches.add(patch);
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
  for (final cp in overlay.coursePatches) {
    if (cp.hidden && cp.baseName != null) {
      hiddenNames.add(normalizeCourseName(cp.baseName!));
    }
  }
  for (final lp in nextLessonPatches) {
    if (lp.hidden) {
      hiddenNames.add(normalizeCourseName(lp.baseSnapshot.name));
    }
  }

  if (hiddenNames.isNotEmpty && overlay.customCourses.isNotEmpty) {
    final ignoredShadowIds = <String>{
      for (final c in overlay.syncConflicts)
        if (c.resolved && c.kind == SyncConflictKind.shadowDuplicate) c.id,
    };
    for (final custom in overlay.customCourses) {
      final normCustom = normalizeCourseName(custom.name);
      if (!hiddenNames.contains(normCustom)) continue;
      LessonSnapshot? matchedRemote;
      for (final atom in nextAtoms.values) {
        final s = atom.snapshot;
        if (s.day == custom.day &&
            s.startPeriod == custom.startPeriod &&
            s.endPeriod == custom.endPeriod &&
            custom.weeks.contains(s.week) &&
            normalizeCourseName(s.name) == normCustom) {
          matchedRemote = s;
          break;
        }
      }
      if (matchedRemote == null) continue;
      final cid = _conflictId(
        'shd',
        '${custom.id}|${matchedRemote.fingerprint}',
      );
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

  // 3) 合并冲突列表：保留历史已决议记录，用最新活跃冲突替换未决议记录
  final existingById = <String, SyncConflictRecord>{
    for (final c in overlay.syncConflicts) c.id: c,
  };
  final mergedConflicts = <SyncConflictRecord>[
    for (final c in overlay.syncConflicts)
      if (c.resolved) c,
  ];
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
    newConflicts: trulyNew,
  );
}

/// 决策：保留我的调整（记录教务指纹，下次同指纹同步不再重复报错）。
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
        conflict.kind == SyncConflictKind.remoteDeleted
            ? p.copyWith(remoteDeletedAcknowledged: true)
            : p.copyWith(
                origin: conflict.remote == null
                    ? p.origin
                    : OriginAnchor(
                        courseUid: p.origin.courseUid,
                        week: conflict.remote!.week,
                        day: conflict.remote!.day,
                        startPeriod: conflict.remote!.startPeriod,
                        endPeriod: conflict.remote!.endPeriod,
                      ),
                baseSnapshot: conflict.remote ?? p.baseSnapshot,
                acknowledgedRemoteFingerprint: conflict.remote?.fingerprint,
              )
      else
        p,
  ];

  final updatedCoursePatches = <CoursePatch>[
    for (final cp in overlay.coursePatches)
      if (cp.id == conflict.patchId && conflict.remote != null)
        cp.copyWith(
          baseName: conflict.remote!.name,
          baseTeacher: conflict.remote!.teacher,
          baseLocation: conflict.remote!.location,
          acknowledgedRemoteFingerprint: fnv1a32Hex(
            '${conflict.remote!.name}|${conflict.remote!.teacher}|${conflict.remote!.location}',
          ),
        )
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

/// 决策：采用教务最新（移除冲突补丁，立即生效教务最新安排）。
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

/// 决策（教务删课冲突）：将原单次修改转为独立自建课保留，并清理原补丁。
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
    lessonPatches: overlay.lessonPatches
        .where((p) => p.id != conflict.patchId)
        .toList(),
    syncConflicts: <SyncConflictRecord>[
      for (final c in overlay.syncConflicts)
        if (c.id == conflictId) c.copyWith(resolved: true) else c,
    ],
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
    syncConflicts: <SyncConflictRecord>[
      for (final c in overlay.syncConflicts)
        if (c.id == conflictId) c.copyWith(resolved: true) else c,
    ],
  );
}
