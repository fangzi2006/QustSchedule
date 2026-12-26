/// 状态频道隔离验证。
library;

import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';

AppModel _buildReadyModel() {
  final fake = FakeBackend();
  final model = AppModel(
    service: ScheduleService(
      credentials: InMemoryCredentialStore(),
      cookieStorage: FakeSessionRepository(),
      backendFactory: (_) => fake,
      baseUrl: 'https://jw.example.edu.cn/jwglxt',
    ),
    preferences: Preferences.inMemory(),
    schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
  );
  model.hydrateForTest(
    schedule: sampleSchedule(),
    terms: const Terms(
      currentId: '2026-2027-1',
      items: <Term>[
        Term(id: '2026-2027-1', name: '2026-2027-1'),
        Term(id: '2025-2026-2', name: '2025-2026-2'),
      ],
    ),
    week: 1,
    termStart: DateTime(2026, 9, 7),
    exams: sampleExams(),
    grades: sampleGrades(),
  );
  return model;
}

void main() {
  test('提示、刷新状态、切周与学业通道相互隔离（AppModel 非 Listenable）', () {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    expect(model, isNot(isA<Listenable>()));

    var routeCount = 0;
    var hintsCount = 0;
    var scheduleCount = 0;
    var academicCount = 0;
    var refreshCount = 0;
    var weekCount = 0;
    var prefsCount = 0;

    model.routeNotifier.addListener(() => routeCount++);
    model.hints.addListener(() => hintsCount++);
    model.scheduleState.addListener(() => scheduleCount++);
    model.academic.addListener(() => academicCount++);
    model.scheduleState.refreshingNotifier.addListener(() => refreshCount++);
    model.scheduleState.weekNotifier.addListener(() => weekCount++);
    model.prefs.prefsNotifier.addListener(() => prefsCount++);

    model.hints.showHint('更新中...', scope: HintScope.schedule);
    expect(hintsCount, 1);
    expect(routeCount, 0);
    expect(scheduleCount, 0);
    expect(academicCount, 0);
    expect(refreshCount, 0);
    expect(weekCount, 0);
    expect(prefsCount, 0);

    model.hints.clearHint();
    expect(hintsCount, 2);
    expect(routeCount, 0);

    model.scheduleState.setRefreshing(true);
    model.scheduleState.setRefreshing(false);
    expect(refreshCount, 2);
    expect(routeCount, 0);
    expect(scheduleCount, 0);

    model.scheduleState.goToWeek(2);
    expect(weekCount, 1);
    expect(routeCount, 0);
    expect(scheduleCount, 0);

    model.academic.notifyDayChanged();
    expect(academicCount, 1);
    expect(routeCount, 0);
    expect(scheduleCount, 0);
  });

  test(
    '外观滑块草稿与 setShow* 开关仅通知 appearanceNotifier（单次），不唤醒 prefsNotifier',
    () async {
      final model = _buildReadyModel();
      addTearDown(model.dispose);

      var prefsNotifies = 0;
      var appearanceNotifies = 0;
      var showExamsNotifies = 0;
      model.prefs.prefsNotifier.addListener(() => prefsNotifies++);
      model.prefs.appearanceNotifier.addListener(() => appearanceNotifies++);
      model.prefs.showExamsInScheduleNotifier.addListener(
        () => showExamsNotifies++,
      );

      model.prefs.setCellHeight(72);
      model.prefs.setCourseTextScale(1.15);
      model.prefs.setAutoFitCellHeight(true);

      expect(appearanceNotifies, 3);
      expect(prefsNotifies, 0);
      expect(showExamsNotifies, 0);

      // 切换显示字段开关：每次严格仅触发 1 次 appearanceNotifier，0 次 prefsNotifier（消除连环重建）。
      await model.prefs.setShowTeacher(false);
      await model.prefs.setShowLocation(false);
      await model.prefs.setShowScheduleRemarks(true);
      expect(appearanceNotifies, 6);
      expect(prefsNotifies, 0);
      expect(showExamsNotifies, 0);

      // 切换显示考试开关：触发 1 次 appearanceNotifier + 1 次 showExamsInScheduleNotifier，0 次 prefsNotifier。
      await model.prefs.setShowExamsInSchedule(false);
      expect(appearanceNotifies, 7);
      expect(prefsNotifies, 0);
      expect(showExamsNotifies, 1);

      // 切换主题模式：仅通知 themeModeNotifier 与 prefsNotifier，不唤醒课表外观或小组件考试开关。
      var themeModeNotifies = 0;
      model.prefs.themeModeNotifier.addListener(() => themeModeNotifies++);
      await model.prefs.setThemeMode(AppThemeMode.dark);
      expect(themeModeNotifies, 1);
      expect(prefsNotifies, 1);
      expect(appearanceNotifies, 7);
      expect(showExamsNotifies, 1);
      expect(model.prefs.themeModeNotifier.value, AppThemeMode.dark);
    },
  );
}
