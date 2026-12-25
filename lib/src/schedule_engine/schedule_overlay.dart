/// 课表用户变更层数据模型（纯 Dart，零 Flutter 依赖）。
///
/// 按 `(accountKey, termId)` 隔离持久化，与教务只读原始课表物理分离：
///  - [CustomCourse]：用户自建课程 / 个人日程；
///  - [DayOverrideRule]：放假停课（单日或连续区间）与整天调课；
///  - [CoursePatch]：整门课属性覆盖或隐藏；
///  - [LessonPatch]：单次课调时间/改属性/隐藏（携带三方合并基准快照）；
///  - [SyncConflictRecord]：自动同步发现的数据冲突记录。
library;

import 'package:zf_academic/zf_academic.dart';

import '../stable_hash.dart';

const int scheduleOverlaySchemaVersion = 1;

final RegExp _multiWhitespaceRe = RegExp(r'\s+');

/// 课程名归一化（去空白、小写），用于跨周次/同名兜底匹配。
String normalizeCourseName(String name) =>
    name.trim().replaceAll(_multiWhitespaceRe, ' ').toLowerCase();

/// 为教务课程生成跨周次裂变稳定的课程级标识。
///
/// 优先级：`classSectionId (jxb_id)` > `courseKey` > `courseCode` > 归一化课名哈希。
String courseUidOf(ScheduleEntry entry, String termId) {
  final stable =
      entry.classSectionId ??
      entry.courseKey ??
      entry.courseCode ??
      'name_${fnv1a32Hex(normalizeCourseName(entry.name))}';
  return 'zf:$termId:$stable';
}

/// 拆分或提取地点短名（优先用结构化 `room`，兜底剥离 `location` 校区前缀）。
String effectiveRoomOf(ScheduleEntry entry) {
  final room = entry.room?.trim() ?? '';
  if (room.isNotEmpty) return room;
  return entry.location?.trim() ?? '';
}

/// 单次教务课的原始槽位锚点。
class OriginAnchor {
  const OriginAnchor({
    required this.courseUid,
    required this.week,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
  });

  final String courseUid;
  final int week;
  final int day;
  final int startPeriod;
  final int endPeriod;

  String get key => '$courseUid|w$week|d$day|p$startPeriod-$endPeriod';

  Map<String, Object?> toJson() => <String, Object?>{
    'courseUid': courseUid,
    'week': week,
    'day': day,
    'startPeriod': startPeriod,
    'endPeriod': endPeriod,
  };

  static OriginAnchor? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final courseUid = (raw['courseUid'] as String?) ?? '';
    final week = (raw['week'] as num?)?.toInt();
    final day = (raw['day'] as num?)?.toInt();
    final start = (raw['startPeriod'] as num?)?.toInt();
    final end = (raw['endPeriod'] as num?)?.toInt();
    if (courseUid.isEmpty ||
        week == null ||
        day == null ||
        start == null ||
        end == null) {
      return null;
    }
    return OriginAnchor(
      courseUid: courseUid,
      week: week,
      day: day,
      startPeriod: start,
      endPeriod: end,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OriginAnchor &&
          other.courseUid == courseUid &&
          other.week == week &&
          other.day == day &&
          other.startPeriod == startPeriod &&
          other.endPeriod == endPeriod;

  @override
  int get hashCode => Object.hash(courseUid, week, day, startPeriod, endPeriod);
}

/// 轻量课程快照：记录三方合并所需的全部可编辑核心属性。
class LessonSnapshot {
  const LessonSnapshot({
    required this.week,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.name,
    this.teacher = '',
    this.location = '',
  });

  final int week;
  final int day;
  final int startPeriod;
  final int endPeriod;
  final String name;
  final String teacher;
  final String location;

  /// 用于「已决议冲突防重报」的稳定指纹。
  String get fingerprint =>
      fnv1a32Hex('$week|$day|$startPeriod-$endPeriod|$name|$teacher|$location');

  Map<String, Object?> toJson() => <String, Object?>{
    'week': week,
    'day': day,
    'startPeriod': startPeriod,
    'endPeriod': endPeriod,
    'name': name,
    'teacher': teacher,
    'location': location,
  };

  static LessonSnapshot? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final week = (raw['week'] as num?)?.toInt();
    final day = (raw['day'] as num?)?.toInt();
    final start = (raw['startPeriod'] as num?)?.toInt();
    final end = (raw['endPeriod'] as num?)?.toInt();
    final name = (raw['name'] as String?) ?? '';
    if (week == null || day == null || start == null || end == null) {
      return null;
    }
    return LessonSnapshot(
      week: week,
      day: day,
      startPeriod: start,
      endPeriod: end,
      name: name,
      teacher: (raw['teacher'] as String?) ?? '',
      location: (raw['location'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LessonSnapshot &&
          other.week == week &&
          other.day == day &&
          other.startPeriod == startPeriod &&
          other.endPeriod == endPeriod &&
          other.name == name &&
          other.teacher == teacher &&
          other.location == location;

  @override
  int get hashCode =>
      Object.hash(week, day, startPeriod, endPeriod, name, teacher, location);
}

/// 按天规则类型：只保留用户直觉秒懂的两种动作。
enum DayOverrideMode {
  /// 整天调课：将 [startDateIso] 的课移到 [targetDateIso]（目标日原有课共存叠卡）。
  moveDate('move_date'),

  /// 放假停课：[startDateIso]..[endDateIso]（含两端）全部停课。
  holiday('holiday');

  const DayOverrideMode(this.wire);
  final String wire;

  static DayOverrideMode parse(String? raw) =>
      raw == holiday.wire ? holiday : moveDate;
}

/// 一条放假或整天调课规则（使用明确 ISO 日期 `YYYY-MM-DD`，无跨年歧义）。
class DayOverrideRule {
  const DayOverrideRule({
    required this.id,
    required this.mode,
    required this.startDateIso,
    this.endDateIso,
    this.targetDateIso,
    this.note = '',
  });

  final String id;
  final DayOverrideMode mode;

  /// `moveDate` 为原上课日；`holiday` 为放假起始日。
  final String startDateIso;

  /// `holiday` 结束日（含，空则表示单日放假）。
  final String? endDateIso;

  /// `moveDate` 目标上课日。
  final String? targetDateIso;
  final String note;

  String get effectiveEndDateIso => endDateIso ?? startDateIso;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'mode': mode.wire,
    'startDateIso': startDateIso,
    if (endDateIso != null) 'endDateIso': endDateIso,
    if (targetDateIso != null) 'targetDateIso': targetDateIso,
    if (note.isNotEmpty) 'note': note,
  };

  static DayOverrideRule? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String?) ?? '';
    final startDateIso = (raw['startDateIso'] as String?) ?? '';
    if (id.isEmpty || startDateIso.isEmpty) return null;
    final mode = DayOverrideMode.parse(raw['mode'] as String?);
    final targetDateIso = raw['targetDateIso'] as String?;
    if (mode == DayOverrideMode.moveDate &&
        (targetDateIso == null || targetDateIso.isEmpty)) {
      return null;
    }
    return DayOverrideRule(
      id: id,
      mode: mode,
      startDateIso: startDateIso,
      endDateIso: raw['endDateIso'] as String?,
      targetDateIso: targetDateIso,
      note: (raw['note'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DayOverrideRule &&
          other.id == id &&
          other.mode == mode &&
          other.startDateIso == startDateIso &&
          other.endDateIso == endDateIso &&
          other.targetDateIso == targetDateIso &&
          other.note == note;

  @override
  int get hashCode =>
      Object.hash(id, mode, startDateIso, endDateIso, targetDateIso, note);
}

/// 用户自建课程或个人日程。
class CustomCourse {
  const CustomCourse({
    required this.id,
    required this.name,
    this.teacher = '',
    this.location = '',
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.weeks,
    this.followDayOverride = true,
    this.note = '',
    this.colorIndex,
  });

  final String id;
  final String name;
  final String teacher;
  final String location;
  final int day;
  final int startPeriod;
  final int endPeriod;
  final List<int> weeks;

  /// `true` = 补录课程（跟随放假/整天调课）；`false` = 个人日程（固定日期免疫调休）。
  final bool followDayOverride;
  final String note;
  final int? colorIndex;

  String get courseUid => 'custom:$id';

  CustomCourse copyWith({
    String? name,
    String? teacher,
    String? location,
    int? day,
    int? startPeriod,
    int? endPeriod,
    List<int>? weeks,
    bool? followDayOverride,
    String? note,
    int? colorIndex,
  }) => CustomCourse(
    id: id,
    name: name ?? this.name,
    teacher: teacher ?? this.teacher,
    location: location ?? this.location,
    day: day ?? this.day,
    startPeriod: startPeriod ?? this.startPeriod,
    endPeriod: endPeriod ?? this.endPeriod,
    weeks: weeks ?? this.weeks,
    followDayOverride: followDayOverride ?? this.followDayOverride,
    note: note ?? this.note,
    colorIndex: colorIndex ?? this.colorIndex,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'teacher': teacher,
    'location': location,
    'day': day,
    'startPeriod': startPeriod,
    'endPeriod': endPeriod,
    'weeks': weeks,
    'followDayOverride': followDayOverride,
    if (note.isNotEmpty) 'note': note,
    if (colorIndex != null) 'colorIndex': colorIndex,
  };

  static CustomCourse? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String?) ?? '';
    final name = (raw['name'] as String?) ?? '';
    final day = (raw['day'] as num?)?.toInt();
    final start = (raw['startPeriod'] as num?)?.toInt();
    final end = (raw['endPeriod'] as num?)?.toInt();
    if (id.isEmpty ||
        name.isEmpty ||
        day == null ||
        start == null ||
        end == null) {
      return null;
    }
    final rawWeeks = raw['weeks'];
    final weeks = rawWeeks is List<dynamic>
        ? (rawWeeks
              .whereType<num>()
              .map((v) => v.toInt())
              .where((v) => v >= 1)
              .toSet()
              .toList()
            ..sort())
        : const <int>[];
    return CustomCourse(
      id: id,
      name: name,
      teacher: (raw['teacher'] as String?) ?? '',
      location: (raw['location'] as String?) ?? '',
      day: day,
      startPeriod: start,
      endPeriod: end,
      weeks: weeks,
      followDayOverride: raw['followDayOverride'] != false,
      note: (raw['note'] as String?) ?? '',
      colorIndex: (raw['colorIndex'] as num?)?.toInt(),
    );
  }
}

/// 整门教务课修改补丁（仅记录被修改的增量字段，`null` 表示透传教务最新值）。
class CoursePatch {
  const CoursePatch({
    required this.id,
    required this.courseUid,
    this.name,
    this.teacher,
    this.location,
    this.hidden = false,
    this.note,
    this.baseName,
    this.baseTeacher,
    this.baseLocation,
    this.acknowledgedRemoteFingerprint,
    this.remoteDeletedAcknowledged = false,
  });

  final String id;
  final String courseUid;
  final String? name;
  final String? teacher;
  final String? location;
  final bool hidden;
  final String? note;

  final String? baseName;
  final String? baseTeacher;
  final String? baseLocation;
  final String? acknowledgedRemoteFingerprint;

  /// 用户已确认「教务已删整门课但保留我的调整」时置 `true`。
  final bool remoteDeletedAcknowledged;

  bool get isEmpty =>
      name == null &&
      teacher == null &&
      location == null &&
      !hidden &&
      (note == null || note!.isEmpty);

  CoursePatch copyWith({
    String? name,
    bool clearName = false,
    String? teacher,
    bool clearTeacher = false,
    String? location,
    bool clearLocation = false,
    bool? hidden,
    String? note,
    String? baseName,
    String? baseTeacher,
    String? baseLocation,
    String? acknowledgedRemoteFingerprint,
    bool clearAcknowledged = false,
    bool? remoteDeletedAcknowledged,
  }) => CoursePatch(
    id: id,
    courseUid: courseUid,
    name: clearName ? null : (name ?? this.name),
    teacher: clearTeacher ? null : (teacher ?? this.teacher),
    location: clearLocation ? null : (location ?? this.location),
    hidden: hidden ?? this.hidden,
    note: note ?? this.note,
    baseName: baseName ?? this.baseName,
    baseTeacher: baseTeacher ?? this.baseTeacher,
    baseLocation: baseLocation ?? this.baseLocation,
    acknowledgedRemoteFingerprint: clearAcknowledged
        ? null
        : (acknowledgedRemoteFingerprint ?? this.acknowledgedRemoteFingerprint),
    remoteDeletedAcknowledged:
        remoteDeletedAcknowledged ?? this.remoteDeletedAcknowledged,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'courseUid': courseUid,
    if (name != null) 'name': name,
    if (teacher != null) 'teacher': teacher,
    if (location != null) 'location': location,
    if (hidden) 'hidden': true,
    if (note != null && note!.isNotEmpty) 'note': note,
    if (baseName != null) 'baseName': baseName,
    if (baseTeacher != null) 'baseTeacher': baseTeacher,
    if (baseLocation != null) 'baseLocation': baseLocation,
    if (acknowledgedRemoteFingerprint != null)
      'acknowledgedRemoteFingerprint': acknowledgedRemoteFingerprint,
    if (remoteDeletedAcknowledged) 'remoteDeletedAcknowledged': true,
  };

  static CoursePatch? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String?) ?? '';
    final courseUid = (raw['courseUid'] as String?) ?? '';
    if (id.isEmpty || courseUid.isEmpty) return null;
    return CoursePatch(
      id: id,
      courseUid: courseUid,
      name: raw['name'] as String?,
      teacher: raw['teacher'] as String?,
      location: raw['location'] as String?,
      hidden: raw['hidden'] == true,
      note: raw['note'] as String?,
      baseName: raw['baseName'] as String?,
      baseTeacher: raw['baseTeacher'] as String?,
      baseLocation: raw['baseLocation'] as String?,
      acknowledgedRemoteFingerprint:
          raw['acknowledgedRemoteFingerprint'] as String?,
      remoteDeletedAcknowledged: raw['remoteDeletedAcknowledged'] == true,
    );
  }
}

/// 单次教务课修改补丁（调时间/改地点/改老师/单次隐藏），自带三方合并基准快照。
class LessonPatch {
  const LessonPatch({
    required this.id,
    required this.origin,
    this.targetWeek,
    this.targetDay,
    this.targetStartPeriod,
    this.targetEndPeriod,
    this.name,
    this.teacher,
    this.location,
    this.hidden = false,
    this.note,
    required this.baseSnapshot,
    this.acknowledgedRemoteFingerprint,
    this.remoteDeletedAcknowledged = false,
  });

  final String id;
  final OriginAnchor origin;
  final int? targetWeek;
  final int? targetDay;
  final int? targetStartPeriod;
  final int? targetEndPeriod;
  final String? name;
  final String? teacher;
  final String? location;
  final bool hidden;
  final String? note;

  /// 操作瞬间教务该课次的原始快照（三方合并基准 B）。
  final LessonSnapshot baseSnapshot;

  /// 用户决策「保留我的调整」后记录的教务快照指纹，防下次同步重复报警。
  final String? acknowledgedRemoteFingerprint;

  /// 用户已确认「教务已删课但保留我的调整」时置 `true`。
  final bool remoteDeletedAcknowledged;

  bool get hasDateChange => targetWeek != null || targetDay != null;

  bool get hasTimeChange =>
      hasDateChange || targetStartPeriod != null || targetEndPeriod != null;

  bool get isEmpty =>
      !hasTimeChange &&
      name == null &&
      teacher == null &&
      location == null &&
      !hidden &&
      (note == null || note!.isEmpty);

  /// 将本补丁应用到基准快照，得到用户期望的完整目标快照 U。
  LessonSnapshot applyTo(LessonSnapshot base) => LessonSnapshot(
    week: targetWeek ?? base.week,
    day: targetDay ?? base.day,
    startPeriod: targetStartPeriod ?? base.startPeriod,
    endPeriod: targetEndPeriod ?? base.endPeriod,
    name: name ?? base.name,
    teacher: teacher ?? base.teacher,
    location: location ?? base.location,
  );

  LessonPatch copyWith({
    OriginAnchor? origin,
    int? targetWeek,
    bool clearTargetWeek = false,
    int? targetDay,
    bool clearTargetDay = false,
    int? targetStartPeriod,
    bool clearTargetStartPeriod = false,
    int? targetEndPeriod,
    bool clearTargetEndPeriod = false,
    String? name,
    bool clearName = false,
    String? teacher,
    bool clearTeacher = false,
    String? location,
    bool clearLocation = false,
    bool? hidden,
    String? note,
    LessonSnapshot? baseSnapshot,
    String? acknowledgedRemoteFingerprint,
    bool clearAcknowledged = false,
    bool? remoteDeletedAcknowledged,
  }) => LessonPatch(
    id: id,
    origin: origin ?? this.origin,
    targetWeek: clearTargetWeek ? null : (targetWeek ?? this.targetWeek),
    targetDay: clearTargetDay ? null : (targetDay ?? this.targetDay),
    targetStartPeriod: clearTargetStartPeriod
        ? null
        : (targetStartPeriod ?? this.targetStartPeriod),
    targetEndPeriod: clearTargetEndPeriod
        ? null
        : (targetEndPeriod ?? this.targetEndPeriod),
    name: clearName ? null : (name ?? this.name),
    teacher: clearTeacher ? null : (teacher ?? this.teacher),
    location: clearLocation ? null : (location ?? this.location),
    hidden: hidden ?? this.hidden,
    note: note ?? this.note,
    baseSnapshot: baseSnapshot ?? this.baseSnapshot,
    acknowledgedRemoteFingerprint: clearAcknowledged
        ? null
        : (acknowledgedRemoteFingerprint ?? this.acknowledgedRemoteFingerprint),
    remoteDeletedAcknowledged:
        remoteDeletedAcknowledged ?? this.remoteDeletedAcknowledged,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'origin': origin.toJson(),
    if (targetWeek != null) 'targetWeek': targetWeek,
    if (targetDay != null) 'targetDay': targetDay,
    if (targetStartPeriod != null) 'targetStartPeriod': targetStartPeriod,
    if (targetEndPeriod != null) 'targetEndPeriod': targetEndPeriod,
    if (name != null) 'name': name,
    if (teacher != null) 'teacher': teacher,
    if (location != null) 'location': location,
    if (hidden) 'hidden': true,
    if (note != null && note!.isNotEmpty) 'note': note,
    'baseSnapshot': baseSnapshot.toJson(),
    if (acknowledgedRemoteFingerprint != null)
      'acknowledgedRemoteFingerprint': acknowledgedRemoteFingerprint,
    if (remoteDeletedAcknowledged) 'remoteDeletedAcknowledged': true,
  };

  static LessonPatch? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String?) ?? '';
    final origin = OriginAnchor.fromJson(raw['origin']);
    final base = LessonSnapshot.fromJson(raw['baseSnapshot']);
    if (id.isEmpty || origin == null || base == null) return null;
    return LessonPatch(
      id: id,
      origin: origin,
      targetWeek: (raw['targetWeek'] as num?)?.toInt(),
      targetDay: (raw['targetDay'] as num?)?.toInt(),
      targetStartPeriod: (raw['targetStartPeriod'] as num?)?.toInt(),
      targetEndPeriod: (raw['targetEndPeriod'] as num?)?.toInt(),
      name: raw['name'] as String?,
      teacher: raw['teacher'] as String?,
      location: raw['location'] as String?,
      hidden: raw['hidden'] == true,
      note: raw['note'] as String?,
      baseSnapshot: base,
      acknowledgedRemoteFingerprint:
          raw['acknowledgedRemoteFingerprint'] as String?,
      remoteDeletedAcknowledged: raw['remoteDeletedAcknowledged'] == true,
    );
  }
}

enum SyncConflictKind {
  /// 教务与用户修改了同一字段且结果不同。
  fieldConflict('field_conflict'),

  /// 用户曾修改过该课次，但教务已取消/删除。
  remoteDeleted('remote_deleted'),

  /// 用户隐藏原课并自建了同名课，教务后在同格排入了同名课（去重建议）。
  shadowDuplicate('shadow_duplicate');

  const SyncConflictKind(this.wire);
  final String wire;

  static SyncConflictKind parse(String? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return fieldConflict;
  }
}

/// 一条待用户决策的数据同步冲突记录。
class SyncConflictRecord {
  const SyncConflictRecord({
    required this.id,
    required this.kind,
    required this.courseUid,
    this.patchId,
    this.customCourseId,
    required this.title,
    required this.summary,
    this.base,
    this.user,
    this.remote,
    required this.detectedAt,
    this.resolved = false,
  });

  final String id;
  final SyncConflictKind kind;
  final String courseUid;
  final String? patchId;
  final String? customCourseId;
  final String title;
  final String summary;
  final LessonSnapshot? base;
  final LessonSnapshot? user;
  final LessonSnapshot? remote;
  final DateTime detectedAt;
  final bool resolved;

  SyncConflictRecord copyWith({bool? resolved}) => SyncConflictRecord(
    id: id,
    kind: kind,
    courseUid: courseUid,
    patchId: patchId,
    customCourseId: customCourseId,
    title: title,
    summary: summary,
    base: base,
    user: user,
    remote: remote,
    detectedAt: detectedAt,
    resolved: resolved ?? this.resolved,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.wire,
    'courseUid': courseUid,
    if (patchId != null) 'patchId': patchId,
    if (customCourseId != null) 'customCourseId': customCourseId,
    'title': title,
    'summary': summary,
    if (base != null) 'base': base!.toJson(),
    if (user != null) 'user': user!.toJson(),
    if (remote != null) 'remote': remote!.toJson(),
    'detectedAt': detectedAt.toIso8601String(),
    if (resolved) 'resolved': true,
  };

  static SyncConflictRecord? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String?) ?? '';
    final courseUid = (raw['courseUid'] as String?) ?? '';
    if (id.isEmpty || courseUid.isEmpty) return null;
    return SyncConflictRecord(
      id: id,
      kind: SyncConflictKind.parse(raw['kind'] as String?),
      courseUid: courseUid,
      patchId: raw['patchId'] as String?,
      customCourseId: raw['customCourseId'] as String?,
      title: (raw['title'] as String?) ?? '',
      summary: (raw['summary'] as String?) ?? '',
      base: LessonSnapshot.fromJson(raw['base']),
      user: LessonSnapshot.fromJson(raw['user']),
      remote: LessonSnapshot.fromJson(raw['remote']),
      detectedAt:
          DateTime.tryParse((raw['detectedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      resolved: raw['resolved'] == true,
    );
  }
}

/// 单个 `(accountKey, termId)` 下的完整用户变更层。
class ScheduleOverlay {
  ScheduleOverlay({
    this.schemaVersion = scheduleOverlaySchemaVersion,
    required this.accountKey,
    required this.termId,
    this.customCourses = const <CustomCourse>[],
    this.dayOverrides = const <DayOverrideRule>[],
    this.coursePatches = const <CoursePatch>[],
    this.lessonPatches = const <LessonPatch>[],
    this.syncConflicts = const <SyncConflictRecord>[],
    this.pinnedInstances = const <String, String>{},
  });

  factory ScheduleOverlay.empty({
    required String accountKey,
    required String termId,
  }) => ScheduleOverlay(accountKey: accountKey, termId: termId);

  final int schemaVersion;
  final String accountKey;
  final String termId;
  final List<CustomCourse> customCourses;
  final List<DayOverrideRule> dayOverrides;
  final List<CoursePatch> coursePatches;
  final List<LessonPatch> lessonPatches;
  final List<SyncConflictRecord> syncConflicts;

  /// 重叠簇置顶记忆：`clusterKey -> instanceId`（全端与提醒共享）。
  final Map<String, String> pinnedInstances;

  /// 缓存后的未解决同步冲突只读列表，避免每次投影与 UI 读取重复分配。
  late final List<SyncConflictRecord> unresolvedConflicts =
      syncConflicts.isEmpty
      ? const <SyncConflictRecord>[]
      : List<SyncConflictRecord>.unmodifiable(
          syncConflicts.where((c) => !c.resolved),
        );

  int get totalModificationCount =>
      customCourses.length +
      dayOverrides.length +
      coursePatches.length +
      lessonPatches.length;

  ScheduleOverlay copyWith({
    List<CustomCourse>? customCourses,
    List<DayOverrideRule>? dayOverrides,
    List<CoursePatch>? coursePatches,
    List<LessonPatch>? lessonPatches,
    List<SyncConflictRecord>? syncConflicts,
    Map<String, String>? pinnedInstances,
  }) => ScheduleOverlay(
    schemaVersion: schemaVersion,
    accountKey: accountKey,
    termId: termId,
    customCourses: customCourses ?? this.customCourses,
    dayOverrides: dayOverrides ?? this.dayOverrides,
    coursePatches: coursePatches ?? this.coursePatches,
    lessonPatches: lessonPatches ?? this.lessonPatches,
    syncConflicts: syncConflicts ?? this.syncConflicts,
    pinnedInstances: pinnedInstances ?? this.pinnedInstances,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'accountKey': accountKey,
    'termId': termId,
    'customCourses': <Object?>[for (final c in customCourses) c.toJson()],
    'dayOverrides': <Object?>[for (final d in dayOverrides) d.toJson()],
    'coursePatches': <Object?>[for (final p in coursePatches) p.toJson()],
    'lessonPatches': <Object?>[for (final p in lessonPatches) p.toJson()],
    'syncConflicts': <Object?>[for (final c in syncConflicts) c.toJson()],
    'pinnedInstances': pinnedInstances,
  };

  static ScheduleOverlay? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final accountKey = (raw['accountKey'] as String?) ?? '';
    final termId = (raw['termId'] as String?) ?? '';
    if (termId.isEmpty) return null;

    List<T> parseList<T>(Object? field, T? Function(Object?) parser) {
      if (field is! List<dynamic>) return <T>[];
      return <T>[for (final item in field) ?parser(item)];
    }

    final rawPins = raw['pinnedInstances'];
    final pins = <String, String>{};
    if (rawPins is Map<String, dynamic>) {
      for (final entry in rawPins.entries) {
        if (entry.value is String && (entry.value as String).isNotEmpty) {
          pins[entry.key] = entry.value as String;
        }
      }
    }

    return ScheduleOverlay(
      schemaVersion:
          (raw['schemaVersion'] as num?)?.toInt() ??
          scheduleOverlaySchemaVersion,
      accountKey: accountKey,
      termId: termId,
      customCourses: parseList(raw['customCourses'], CustomCourse.fromJson),
      dayOverrides: parseList(raw['dayOverrides'], DayOverrideRule.fromJson),
      coursePatches: parseList(raw['coursePatches'], CoursePatch.fromJson),
      lessonPatches: parseList(raw['lessonPatches'], LessonPatch.fromJson),
      syncConflicts: parseList(
        raw['syncConflicts'],
        SyncConflictRecord.fromJson,
      ),
      pinnedInstances: pins,
    );
  }
}
