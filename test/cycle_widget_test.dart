// Phase 32: the Android cycle home-screen widget. Dart precomputes the day
// states; these tests check them against CyclePrediction, the style filter,
// when the plan is rebuilt or deleted, and the native pieces by source.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:momcare/core/constants/app_constants.dart';
import 'package:momcare/core/data/content_pack_service.dart';
import 'package:momcare/core/models/fertile_guidance.dart';
import 'package:momcare/core/models/fertility_log_model.dart';
import 'package:momcare/core/models/menstrual_cycle_model.dart';
import 'package:momcare/core/providers/app_mode_provider.dart';
import 'package:momcare/core/providers/disclaimer_consent_provider.dart';
import 'package:momcare/core/services/cycle_marker_kind.dart';
import 'package:momcare/core/services/cycle_prediction.dart';
import 'package:momcare/core/services/cycle_widget_service.dart';
import 'package:momcare/core/services/database_service.dart';
import 'package:momcare/core/services/fertility_reminder_service.dart';
import 'package:momcare/core/theme/app_theme.dart';
import 'package:momcare/core/theme/app_tokens.dart';
import 'package:momcare/features/fertility/widgets/fertility_log_sheet.dart';
import 'package:momcare/features/home/widgets/fertile_today_card.dart';

DateTime _d(int y, int m, int d) => DateTime(y, m, d);

List<MenstrualCycleModel> _cycles(DateTime first, List<int> gaps) {
  final starts = <DateTime>[first];
  for (final gap in gaps) {
    final last = starts.last;
    starts.add(DateTime(last.year, last.month, last.day + gap));
  }
  return [
    for (final start in starts)
      MenstrualCycleModel(
        id: start.toIso8601String(),
        startDate: start,
        createdAt: start,
        updatedAt: start,
      ),
  ];
}

/// The words Kín đáo must never put on the widget.
const _fertilityWords = ['thụ thai', 'rụng trứng', 'kỳ kinh'];

class _FakeWidgetBackend implements CycleWidgetBackend {
  final List<Map<String, dynamic>> saved = [];
  int cleared = 0;

  Map<String, dynamic> get last => saved.last;

  @override
  Future<void> save(String plan) async {
    saved.add(jsonDecode(plan) as Map<String, dynamic>);
  }

  @override
  Future<void> clear() async => cleared++;
}

class _FakeReminderBackend implements ReminderBackend {
  int permissionRequests = 0;

  bool alreadyAllowed = false;

  @override
  Future<bool> isAllowed() async => alreadyAllowed;

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return true;
  }

  @override
  Future<void> schedule(ReminderNotification notification) async {}

  @override
  Future<void> cancel(int id) async {}
}

Future<void> _openMemoryBoxes() async {
  if (!Hive.isAdapterRegistered(MenstrualCycleModelAdapter().typeId)) {
    Hive.registerAdapter(MenstrualCycleModelAdapter());
  }
  if (!Hive.isAdapterRegistered(FertilityLogModelAdapter().typeId)) {
    Hive.registerAdapter(FertilityLogModelAdapter());
  }
  await Hive.openBox<MenstrualCycleModel>(
    AppConstants.menstrualCycleBox,
    bytes: Uint8List(0),
  );
  await Hive.openBox<FertilityLogModel>(
    AppConstants.fertilityLogBox,
    bytes: Uint8List(0),
  );
  await Hive.openBox<dynamic>(
    AppConstants.fertilityPrefsBox,
    bytes: Uint8List(0),
  );
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// `<color name="...">#RRGGBB</color>` entries of an Android values file.
Map<String, Color> _androidColors(String path) {
  final xml = File(path).readAsStringSync();
  return {
    for (final m in RegExp(
      r'<color name="(\w+)">#([0-9A-Fa-f]{6})</color>',
    ).allMatches(xml))
      m.group(1)!: Color(int.parse('FF${m.group(2)}', radix: 16)),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final guidance = FertileGuidance.parse(
    File('assets/content/fertile_guidance.json').readAsStringSync(),
  );

  /// The real Android backend, before any test replaces it.
  final androidBackend = CycleWidgetService.backend;

  // Last start 26/3; window 4/4-4/9, peak 7/4-9/4, period expected 23/4.
  final regular = _cycles(_d(2026, 1, 1), [28, 28, 28]);

  /// Checks every day of [plan]'s horizon, and 10 days past it, against what
  /// Hôm nay ([CyclePrediction.todayLevel]) and Chu kỳ
  /// ([CycleMarkerKind.on] with the on-track prediction) show that day.
  /// Returns the number of days with an entry.
  int expectMatchesPrediction(
    List<MenstrualCycleModel> cycles,
    DateTime today, {
    List<DateTime> positives = const [],
  }) {
    final plan = CycleWidgetPlan.build(
      cycles,
      today: today,
      positiveLhDays: positives,
    );
    expect(plan.firstDay, CycleStats.dateOnly(today));
    final calendar = CyclePrediction.compute(cycles, today: today);
    if (calendar == null) {
      expect(plan.lastDay, isNull);
      expect(plan.days, isEmpty);
      expect(plan.marks, isEmpty);
      return 0;
    }
    final last = plan.lastDay!;
    expect(
      last,
      calendar.laterCycle(FertilityReminderService.horizonCycles).latestPeriod,
    );
    final lastStart = CycleStats.dateOnly(
      CycleStats.sortedByStart(cycles).last.startDate,
    );
    final shownDays = <String>{};
    var entries = 0;
    for (
      var day = plan.firstDay;
      !day.isAfter(CycleStats.addDays(last, 10));
      day = CycleStats.addDays(day, 1)
    ) {
      final entry = plan.dayOn(day);
      if (day.isAfter(last)) {
        expect(entry, isNull, reason: 'past the horizon: $day');
        continue;
      }
      final prediction = CyclePrediction.compute(
        cycles,
        today: day,
        positiveLhDays: positives,
      )!;
      final level = prediction.todayLevel;
      if (level == null) {
        expect(prediction.isLateOrStale, isTrue);
        expect(entry, isNull, reason: 'late or stale: $day');
        continue;
      }
      entries++;
      expect(
        entry,
        CycleWidgetDay(CycleStats.daysBetween(lastStart, day) + 1, level),
        reason: '$day',
      );
      for (var offset = 0; offset < CycleWidgetPlan.stripDays; offset++) {
        final shown = CycleStats.addDays(day, offset);
        shownDays.add(CycleWidgetPlan.key(shown));
        expect(
          plan.markOn(shown),
          CycleMarkerKind.on(shown, cycles: cycles, prediction: prediction),
          reason: 'strip of $day: $shown',
        );
      }
    }
    // Only what the widget can show is stored.
    expect(plan.days.length, entries);
    expect(shownDays.containsAll(plan.marks.keys), isTrue);
    return entries;
  }

  group('plan matches CyclePrediction', () {
    test('regular cycles: every day of the horizon', () {
      final today = DateTime(2026, 3, 27, 10);
      // On track until the expected period, late after it.
      expect(expectMatchesPrediction(regular, today), 28);

      final plan = CycleWidgetPlan.build(regular, today: today);
      expect(plan.lastDay, _d(2026, 6, 18));
      expect(
        plan.dayOn(_d(2026, 3, 27)),
        const CycleWidgetDay(2, FertilityLevel.low),
      );
      expect(
        plan.dayOn(_d(2026, 4, 4)),
        const CycleWidgetDay(10, FertilityLevel.high),
      );
      expect(
        plan.dayOn(_d(2026, 4, 7)),
        const CycleWidgetDay(13, FertilityLevel.peak),
      );
      expect(
        plan.dayOn(_d(2026, 4, 9)),
        const CycleWidgetDay(15, FertilityLevel.peak),
      );
      expect(
        plan.dayOn(_d(2026, 4, 10)),
        const CycleWidgetDay(16, FertilityLevel.low),
      );
      expect(
        plan.dayOn(_d(2026, 4, 23)),
        const CycleWidgetDay(29, FertilityLevel.low),
      );
      // The day after the expected period Hôm nay asks about the period.
      expect(plan.dayOn(_d(2026, 4, 24)), isNull);

      expect(plan.markOn(_d(2026, 3, 27)), CycleMarkerKind.period);
      expect(plan.markOn(_d(2026, 3, 31)), CycleMarkerKind.period);
      expect(plan.markOn(_d(2026, 4, 1)), isNull);
      expect(plan.markOn(_d(2026, 4, 4)), CycleMarkerKind.fertile);
      expect(plan.markOn(_d(2026, 4, 8)), CycleMarkerKind.fertile);
      expect(plan.markOn(_d(2026, 4, 9)), CycleMarkerKind.ovulation);
      expect(plan.markOn(_d(2026, 4, 23)), CycleMarkerKind.predictedPeriod);
      expect(plan.markOn(_d(2026, 4, 29)), isNull);
      expect(plan.markOn(_d(2026, 4, 30)), isNull);
    });

    test('a positive LH test moves the current cycle only', () {
      final today = DateTime(2026, 4, 3, 8);
      final positives = [_d(2026, 4, 2)];
      expect(
        expectMatchesPrediction(regular, today, positives: positives),
        greaterThan(0),
      );
      final calendar = CyclePrediction.compute(regular, today: today)!;
      final lh = CycleWidgetPlan.build(
        regular,
        today: today,
        positiveLhDays: positives,
      );
      final plain = CycleWidgetPlan.build(regular, today: today);
      // Expected within 2 days of the test: peak 2/4-4/4.
      expect(lh.dayOn(_d(2026, 4, 3))!.level, FertilityLevel.peak);
      expect(lh.dayOn(_d(2026, 4, 4))!.level, FertilityLevel.peak);
      expect(lh.dayOn(_d(2026, 4, 7))!.level, FertilityLevel.low);
      expect(plain.dayOn(_d(2026, 4, 3))!.level, FertilityLevel.low);
      expect(plain.dayOn(_d(2026, 4, 7))!.level, FertilityLevel.peak);
      expect(lh.markOn(_d(2026, 4, 3)), CycleMarkerKind.ovulation);
      // The next period stays calendar based.
      expect(lh.markOn(calendar.nextPeriod), CycleMarkerKind.predictedPeriod);
      // A positive of the previous cycle does not count.
      expect(
        CycleWidgetPlan.build(
          regular,
          today: today,
          positiveLhDays: [_d(2026, 3, 10)],
        ).days,
        plain.days,
      );
    });

    test('irregular cycles give no peak days', () {
      final irregular = _cycles(_d(2026, 1, 1), [24, 33, 27, 30, 23]);
      final today = CycleStats.dateOnly(irregular.last.startDate);
      expect(expectMatchesPrediction(irregular, today), greaterThan(0));
      final levels = CycleWidgetPlan.build(
        irregular,
        today: today,
      ).days.values.map((d) => d.level).toSet();
      expect(levels, {FertilityLevel.low, FertilityLevel.high});
    });

    test('one cycle, and month and year boundaries', () {
      final single = _cycles(_d(2026, 12, 20), const []);
      expect(expectMatchesPrediction(single, _d(2026, 12, 20)), 29);
      final yearEnd = _cycles(_d(2026, 10, 30), [30, 29]);
      expect(
        expectMatchesPrediction(yearEnd, _d(2026, 12, 31)),
        greaterThan(0),
      );
      final plan = CycleWidgetPlan.build(yearEnd, today: _d(2026, 12, 31));
      expect(plan.dayOn(_d(2026, 12, 31))!.cycleDay, 4);
      expect(plan.dayOn(_d(2027, 1, 1))!.cycleDay, 5);
    });

    test('late: no day has an entry', () {
      final today = DateTime(2026, 4, 25, 10); // Expected 23/4.
      expect(
        CyclePrediction.compute(regular, today: today)!.status,
        CycleStatus.late,
      );
      expect(expectMatchesPrediction(regular, today), 0);
      final plan = CycleWidgetPlan.build(regular, today: today);
      expect(plan.days, isEmpty);
      expect(plan.marks, isEmpty);
      expect(
        plan.toStored(FertilityNotificationStyle.full, guidance)['days'],
        isEmpty,
      );
    });

    test('stale: no day has an entry', () {
      final today = DateTime(2026, 7, 1, 10);
      expect(
        CyclePrediction.compute(regular, today: today)!.status,
        CycleStatus.stale,
      );
      expect(expectMatchesPrediction(regular, today), 0);
      expect(CycleWidgetPlan.build(regular, today: today).days, isEmpty);
    });

    test('no cycles: an empty plan', () {
      expect(expectMatchesPrediction(const [], _d(2026, 3, 27)), 0);
      final stored = CycleWidgetPlan.build(
        const [],
        today: _d(2026, 3, 27),
      ).toStored(FertilityNotificationStyle.full, guidance);
      expect(stored['days'], isEmpty);
      expect(stored['marks'], isEmpty);
    });

    test('the horizon end is the reach of the fertile notifications', () {
      const settings = FertilityReminderSettings(windowEnabled: true);

      /// The last day the notifications cover: the day before their nudge
      /// to update the data.
      DateTime notificationsEnd(DateTime now) {
        final current = CyclePrediction.compute(regular, today: now)!;
        final nudge = FertilityReminderService.plan(
          current,
          current,
          settings,
          now,
        ).singleWhere((r) => r.kind == ReminderKind.updateData);
        return CycleStats.addDays(CycleStats.dateOnly(nudge.when), -1);
      }

      // This cycle's window has passed: the next two cycles, the furthest
      // the notifications reach, and the widget's horizon.
      final passed = DateTime(2026, 4, 15, 10);
      expect(
        CycleWidgetPlan.build(regular, today: passed).lastDay,
        notificationsEnd(passed),
      );
      // The window is ahead: this cycle and the next; the widget's horizon
      // still covers them.
      final ahead = DateTime(2026, 3, 27, 10);
      expect(
        CycleWidgetPlan.build(
          regular,
          today: ahead,
        ).lastDay!.isBefore(notificationsEnd(ahead)),
        isFalse,
      );
      // Past the end there is nothing, even with data that is on track.
      final plan = CycleWidgetPlan.build(regular, today: _d(2026, 3, 27));
      expect(plan.dayOn(CycleStats.addDays(plan.lastDay!, 1)), isNull);
      expect(plan.markOn(CycleStats.addDays(plan.lastDay!, 1)), isNull);
    });
  });

  group('style', () {
    final plan = CycleWidgetPlan.build(regular, today: _d(2026, 3, 27));

    test('Kín đáo stores the cycle day and the marks only', () {
      final stored = plan.toStored(
        FertilityNotificationStyle.discreet,
        guidance,
      );
      final text = jsonEncode(stored).toLowerCase();
      for (final word in _fertilityWords) {
        expect(text.contains(word), isFalse, reason: word);
      }
      expect(stored.keys.toSet(), {'v', 'days', 'marks'});
      final days = stored['days']! as Map<String, Object?>;
      expect(days['2026-04-07'], {'title': 'Ngày 13 của chu kỳ'});
      for (final day in days.values) {
        expect((day! as Map).keys, ['title']);
      }
      expect((stored['marks']! as Map)['2026-04-09'], 'ovulation');
    });

    test('no contraception note on the widget; the estimate mark stays', () {
      // No room on a widget: the note stays on Hôm nay and Chu kỳ.
      final full = jsonEncode(
        plan.toStored(FertilityNotificationStyle.full, guidance),
      );
      expect(full.contains('tránh thai'), isFalse);
      expect(full.contains(guidance.text('not_contraception')), isFalse);
      final days =
          plan.toStored(FertilityNotificationStyle.full, guidance)['days']!
              as Map<String, Object?>;
      for (final day in days.values) {
        final entry = day! as Map;
        expect(entry['level'], endsWith(' (ước tính)'));
        expect(entry['line'], endsWith(' (ước tính)'));
      }
    });

    test('Đầy đủ adds the level as the Hôm nay card words it', () {
      final stored = plan.toStored(FertilityNotificationStyle.full, guidance);
      final days = stored['days']! as Map<String, Object?>;
      expect(days['2026-04-07'], {
        'title': 'Ngày 13 của chu kỳ',
        'level': 'Đỉnh (ước tính)',
        'line': 'Khả năng thụ thai hôm nay: Đỉnh (ước tính)',
      });
      expect(
        (days['2026-04-04']! as Map)['level'],
        guidance.levelText(FertilityLevel.high),
      );
      expect(stored['levelTitle'], guidance.text('title'));
      final labels = stored['markLabels']! as Map<String, Object?>;
      expect(labels, {
        for (final kind in plan.marks.values.toSet()) kind.name: kind.label,
      });
      expect(labels['ovulation'], 'Rụng trứng');
    });

    test('without the wording pack Đầy đủ falls back to Kín đáo', () {
      expect(
        plan.toStored(
          FertilityNotificationStyle.full,
          const FertileGuidance.empty(),
        ),
        plan.toStored(FertilityNotificationStyle.discreet, guidance),
      );
    });

    testWidgets('the level reads as on the Hôm nay card', (tester) async {
      final prediction = CyclePrediction.compute(
        regular,
        today: _d(2026, 4, 7),
      )!;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: FertileTodayCard(
                prediction: prediction,
                guidance: guidance,
              ),
            ),
          ),
        ),
      );
      final stored = CycleWidgetPlan.build(
        regular,
        today: _d(2026, 4, 7),
      ).toStored(FertilityNotificationStyle.full, guidance);
      final today = (stored['days']! as Map)['2026-04-07'] as Map;
      expect(find.text(today['level'] as String), findsOneWidget);
      expect(today['line'], startsWith(guidance.text('title')));
    });
  });

  group('rebuild and delete', () {
    late _FakeWidgetBackend widget;
    late _FakeReminderBackend reminders;

    setUpAll(() async {
      Hive.init(Directory.systemTemp.path);
      await _openMemoryBoxes();
    });

    tearDownAll(() async {
      await Hive.close();
    });

    Map<String, Object> shownPrefs({String mode = 'prePregnancy'}) => {
      AppConstants.disclaimerAcceptedVersionKey: AppConstants.disclaimerVersion,
      AppConstants.onboardingKey: true,
      AppConstants.appModeKey: mode,
    };

    setUp(() async {
      await DatabaseService.menstrualCycleBox.clear();
      await DatabaseService.fertilityLogBox.clear();
      await DatabaseService.fertilityPrefsBox.clear();
      widget = _FakeWidgetBackend();
      CycleWidgetService.backend = widget;
      reminders = _FakeReminderBackend();
      FertilityReminderService.backend = reminders;
      SharedPreferences.setMockInitialValues(shownPrefs());
      ContentPackService.debugFertileGuidance = guidance;
    });

    tearDown(() {
      ContentPackService.debugFertileGuidance = const FertileGuidance.empty();
    });

    Future<void> seed(List<MenstrualCycleModel> cycles) async {
      for (final cycle in cycles) {
        await DatabaseService.menstrualCycleBox.put(cycle.id, cycle);
      }
    }

    Map<String, dynamic>? dayOf(Map<String, dynamic> stored, DateTime day) =>
        (stored['days'] as Map<String, dynamic>)[CycleWidgetPlan.key(day)]
            as Map<String, dynamic>?;

    test(
      'app start stores today, whether or not notifications are on',
      () async {
        await seed(regular);
        await FertilityReminderService.reschedule(
          now: DateTime(2026, 4, 7, 10),
        );
        expect(FertilityReminderService.load().anyEnabled, isFalse);
        expect(widget.saved, hasLength(1));
        // Android defaults to Đầy đủ.
        expect(dayOf(widget.last, _d(2026, 4, 7)), {
          'title': 'Ngày 13 của chu kỳ',
          'level': 'Đỉnh (ước tính)',
          'line': 'Khả năng thụ thai hôm nay: Đỉnh (ước tính)',
        });
        expect(dayOf(widget.last, _d(2026, 4, 24)), isNull);
      },
    );

    test('no cycles: a plan without days (the update message)', () async {
      await CycleWidgetService.refresh(now: DateTime(2026, 4, 7, 10));
      expect(widget.saved.single['days'], isEmpty);
      expect(widget.cleared, 0);
    });

    test('pregnancy, no consent or no onboarding: nothing is stored', () async {
      await seed(regular);
      for (final prefs in <Map<String, Object>>[
        shownPrefs(mode: 'pregnancy'),
        {...shownPrefs()}..remove(AppConstants.appModeKey),
        {...shownPrefs()}..remove(AppConstants.disclaimerAcceptedVersionKey),
        {
          ...shownPrefs(),
          AppConstants.disclaimerAcceptedVersionKey:
              AppConstants.disclaimerVersion - 1,
        },
        {...shownPrefs()}..remove(AppConstants.onboardingKey),
      ]) {
        SharedPreferences.setMockInitialValues(prefs);
        widget.cleared = 0;
        await FertilityReminderService.reschedule(now: DateTime(2026, 4, 7));
        expect(widget.saved, isEmpty, reason: '$prefs');
        expect(widget.cleared, 1, reason: '$prefs');
      }
    });

    test('a period or an LH test rebuilds through the box watcher', () async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      // Regular, started 10 days ago: today is high, peak from day 13.
      await seed(_cycles(CycleStats.addDays(today, -66), [28, 28]));
      await CycleWidgetService.refresh();
      expect(dayOf(widget.last, today)!['level'], 'Cao (ước tính)');

      FertilityReminderService.startWatching();
      addTearDown(FertilityReminderService.stopWatching);
      final saves = widget.saved.length;
      await DatabaseService.fertilityLogBox.put(
        FertilityLogModel.dayKey(today),
        FertilityLogModel(date: today, lh: LhResult.positive, updatedAt: now),
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(widget.saved.length, saves + 1);
      expect(dayOf(widget.last, today)!['level'], 'Đỉnh (ước tính)');

      // A new period today: day 1.
      final period = _cycles(today, const []).single;
      await DatabaseService.menstrualCycleBox.put(period.id, period);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(dayOf(widget.last, today)!['title'], 'Ngày 1 của chu kỳ');
    });

    test('the style setting decides the stored words', () async {
      await seed(regular);
      final now = DateTime(2026, 4, 7, 10);
      await FertilityReminderService.update(
        const FertilityReminderSettings(
          windowEnabled: true,
          chosenStyle: FertilityNotificationStyle.discreet,
        ),
        now: now,
      );
      final discreet = jsonEncode(widget.last).toLowerCase();
      for (final word in _fertilityWords) {
        expect(discreet.contains(word), isFalse, reason: word);
      }
      expect(dayOf(widget.last, _d(2026, 4, 7)), {
        'title': 'Ngày 13 của chu kỳ',
      });

      await FertilityReminderService.update(
        FertilityReminderService.load().copyWith(
          style: FertilityNotificationStyle.full,
        ),
        now: now,
      );
      expect(dayOf(widget.last, _d(2026, 4, 7))!['level'], 'Đỉnh (ước tính)');
    });

    test('delete-all deletes the plan', () async {
      await seed(regular);
      await CycleWidgetService.refresh(now: DateTime(2026, 4, 7));
      await FertilityReminderService.onDataDeleted();
      expect(widget.cleared, 1);
      // Delete-all ends by clearing the mode, which deletes it again.
      await AppModeNotifier().clearMode();
      expect(widget.cleared, 2);
      expect(widget.saved, hasLength(1));
      expect(
        File(
          'lib/features/settings/screens/settings_screen.dart',
        ).readAsStringSync(),
        allOf(
          contains('FertilityReminderService.onDataDeleted()'),
          contains('appMode.clearMode()'),
        ),
      );
    });

    test('switching mode deletes and rebuilds the plan', () async {
      await seed(regular);
      // Notifications off: the plan is deleted all the same.
      await AppModeNotifier().setMode(AppMode.pregnancy);
      expect(widget.cleared, 1);
      expect(widget.saved, isEmpty);

      await AppModeNotifier().setMode(AppMode.prePregnancy);
      expect(widget.saved, hasLength(1));
    });

    test('accepting the disclaimer rebuilds the plan', () async {
      await seed(regular);
      SharedPreferences.setMockInitialValues(
        {...shownPrefs()}..remove(AppConstants.disclaimerAcceptedVersionKey),
      );
      await DisclaimerConsentNotifier().accept();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(widget.saved, hasLength(1));
    });

    test('a new day rebuilds on return to the app', () async {
      await seed(regular);
      await CycleWidgetService.refresh(now: DateTime(2026, 4, 7, 9));
      await CycleWidgetService.onResumed(now: DateTime(2026, 4, 7, 23));
      expect(widget.saved, hasLength(1));
      await CycleWidgetService.onResumed(now: DateTime(2026, 4, 8, 7));
      expect(widget.saved, hasLength(2));
      expect(dayOf(widget.last, _d(2026, 4, 7)), isNull);
      expect(dayOf(widget.last, _d(2026, 4, 8)), isNotNull);
      // Not after a delete: nothing to move forward.
      await CycleWidgetService.clear();
      await CycleWidgetService.onResumed(now: DateTime(2026, 4, 9, 7));
      expect(widget.saved, hasLength(2));
    });

    test('a refresh overtaken by a delete sends nothing', () async {
      await seed(regular);
      final pending = CycleWidgetService.refresh(now: DateTime(2026, 4, 7));
      await CycleWidgetService.clear();
      await pending;
      expect(widget.saved, isEmpty);
      expect(widget.cleared, 1);
    });

    testWidgets('Chu kỳ settings offer the style with notifications off', (
      tester,
    ) async {
      await seed(regular);
      tester.view.physicalSize = const Size(412, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: FertilitySettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();
      expect(FertilityReminderService.load().anyEnabled, isFalse);

      // Labelled as the setting of the notifications and the widget.
      expect(find.text(guidance.text('style_label')), findsOneWidget);
      expect(find.text(CycleWidgetService.styleScope), findsOneWidget);
      expect(CycleWidgetService.styleScope, contains('thông báo'));
      expect(CycleWidgetService.styleScope, contains('tiện ích'));
      expect(
        find.byKey(const ValueKey('fertility-style-widget-note')),
        findsOneWidget,
      );
      ChoiceChip chip(String name) => tester.widget<ChoiceChip>(
        find.byKey(ValueKey('fertility-style-$name')),
      );
      expect(chip('full').selected, isTrue); // Android default.

      await tester.ensureVisible(
        find.byKey(const ValueKey('fertility-style-discreet')),
      );
      await tester.tap(find.byKey(const ValueKey('fertility-style-discreet')));
      await tester.pumpAndSettle();
      expect(chip('discreet').selected, isTrue);
      final settings = FertilityReminderService.load();
      expect(settings.chosenStyle, FertilityNotificationStyle.discreet);
      // The notifications stay off and nothing asks for permission.
      expect(settings.anyEnabled, isFalse);
      expect(reminders.permissionRequests, 0);
      // The widget plan was rebuilt without the fertility words.
      expect(widget.saved, isNotEmpty);
      expect(widget.last.keys.toSet(), {'v', 'days', 'marks'});
      final discreet = jsonEncode(widget.last).toLowerCase();
      for (final word in _fertilityWords) {
        expect(discreet.contains(word), isFalse, reason: word);
      }

      final saves = widget.saved.length;
      await tester.tap(find.byKey(const ValueKey('fertility-style-full')));
      await tester.pumpAndSettle();
      expect(chip('full').selected, isTrue);
      expect(widget.saved.length, saves + 1);
      expect(widget.last['levelTitle'], guidance.text('title'));
    });

    testWidgets('the Android backend never waits for the platform', (
      tester,
    ) async {
      // Mode switches and reminder rebuilds must not hang on the widget,
      // even where the channel never answers.
      CycleWidgetService.backend = androidBackend;
      await seed(regular);
      var refreshed = false;
      var cleared = false;
      var switched = false;
      unawaited(
        CycleWidgetService.refresh(
          now: DateTime(2026, 4, 7),
        ).then((_) => refreshed = true),
      );
      unawaited(CycleWidgetService.clear().then((_) => cleared = true));
      unawaited(
        AppModeNotifier()
            .setMode(AppMode.pregnancy)
            .then((_) => switched = true),
      );
      await tester.pump();
      expect([refreshed, cleared, switched], [true, true, true]);
    });

    test('a missing platform side never throws', () async {
      CycleWidgetService.backend = _ThrowingBackend();
      await seed(regular);
      await CycleWidgetService.refresh(now: DateTime(2026, 4, 7));
      await CycleWidgetService.clear();
    });
  });

  group('native widget', () {
    String read(String path) => File(path).readAsStringSync();
    const kotlinDir = 'android/app/src/main/kotlin/com/ntlong25/momcare';
    final widget = read('$kotlinDir/CycleWidget.kt');

    test('picks today from the stored plan, never runs Dart', () {
      expect(widget, contains('private const val PREFS = "cycle_widget"'));
      expect(widget, contains('LocalDate.now()'));
      expect(widget, contains('optJSONObject(today.toString())'));
      expect(
        widget,
        contains('private const val STRIP_DAYS = ${CycleWidgetPlan.stripDays}'),
      );
      expect(widget.contains('FlutterEngine'), isFalse);
      expect(widget.contains('Log.'), isFalse);
      // Every key of a full plan is read by name.
      final stored = CycleWidgetPlan.build(
        regular,
        today: _d(2026, 4, 7),
      ).toStored(FertilityNotificationStyle.full, guidance);
      final keys = {
        ...stored.keys,
        ...((stored['days']! as Map).values.first as Map).keys,
      }..remove('v');
      for (final key in keys) {
        expect(widget, contains('"$key"'), reason: key);
      }
      for (final kind in [
        CycleMarkerKind.period,
        CycleMarkerKind.ovulation,
        CycleMarkerKind.fertile,
        CycleMarkerKind.predictedPeriod,
      ]) {
        expect(widget, contains('"${kind.name}" ->'), reason: kind.name);
      }
    });

    test('neutral states: no plan is MomCare+, no entry asks to update', () {
      expect(
        widget,
        contains(
          'message(views, context.getString(R.string.cycle_widget_brand))',
        ),
      );
      expect(
        widget,
        contains(
          'message(views, context.getString(R.string.cycle_widget_update))',
        ),
      );
      final strings = read('android/app/src/main/res/values/strings.xml');
      expect(
        strings,
        contains('<string name="cycle_widget_brand">MomCare+</string>'),
      );
      expect(
        strings,
        contains(
          '<string name="cycle_widget_update">Mở MomCare+ để cập nhật</string>',
        ),
      );
    });

    test('midnight, boot, update and clock changes redraw it', () {
      expect(widget, contains('setWindow('));
      expect(widget, contains('AlarmManager.RTC,'));
      expect(widget.contains('RTC_WAKEUP'), isFalse);
      expect(widget.contains('setExact'), isFalse);
      final reminders = read('$kotlinDir/CalendarReminders.kt');
      final receiver = reminders.substring(
        reminders.indexOf('class CalendarReminderReceiver'),
      );
      expect(
        RegExp(
          r'ACTION_MY_PACKAGE_REPLACED,\s*-> \{\s*CalendarReminders\.rearm\(context\)\s*CycleWidgets\.refresh\(context\)',
        ).hasMatch(receiver),
        isTrue,
      );
      expect(receiver, contains('CycleWidgets.ACTION_MIDNIGHT,'));
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('android.intent.action.TIME_SET'));
      expect(manifest, contains('android.intent.action.TIMEZONE_CHANGED'));
    });

    test('the app pushes and deletes the plan over the reminder channel', () {
      final activity = read('$kotlinDir/MainActivity.kt');
      expect(activity, contains('"setCycleWidget" -> {'));
      expect(activity, contains('CycleWidgets.save('));
      expect(activity, contains('"clearCycleWidget" -> {'));
      expect(activity, contains('CycleWidgets.clear(applicationContext)'));
      final service = read('lib/core/services/cycle_widget_service.dart');
      expect(service, contains("_send('setCycleWidget', {'plan': plan})"));
      expect(service, contains("_send('clearCycleWidget')"));
      expect(service, contains('FertilityReminderService.channel'));
    });

    test('a tap opens Chu kỳ through the notification path and its gates', () {
      expect(widget, contains('CalendarReminders.openCycleIntent(context)'));
      expect(widget.contains('QUICK_CAMERA_ENTRY'), isFalse);
      final reminders = read('$kotlinDir/CalendarReminders.kt');
      expect(reminders, contains('fun openCycleIntent(context: Context)'));
      expect(reminders, contains('openCycleIntent(context),'));
      // MainActivity turns ACTION_OPEN_CYCLE into openCycleRequestProvider,
      // which QuickCameraListener handles past consent and onboarding, in
      // pre-pregnancy mode only.
      expect(
        read('lib/features/bump_journal/quick_camera.dart'),
        contains(
          'if (ref.read(appModeProvider) != AppMode.prePregnancy) return;',
        ),
      );
    });

    test('two providers, not exported, no new permission', () {
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      for (final name in ['CycleWidgetLarge', 'CycleWidgetSmall']) {
        expect(
          RegExp(
            '<receiver\\s+android:name="\\.$name"\\s+android:exported="false"',
          ).hasMatch(manifest),
          isTrue,
          reason: name,
        );
        expect(widget, contains('class $name : AppWidgetProvider()'));
      }
      expect(manifest, contains('@xml/cycle_widget_large_info'));
      expect(manifest, contains('@xml/cycle_widget_small_info'));
      final permissions = {
        for (final m in RegExp(
          r'<uses-permission android:name="([\w.]+)" />',
        ).allMatches(manifest))
          m.group(1)!,
      };
      expect(permissions, {
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.health.READ_MENSTRUATION',
        'android.permission.RECEIVE_BOOT_COMPLETED',
        'android.permission.CAMERA',
      });
      expect(manifest.contains('SCHEDULE_EXACT_ALARM'), isFalse);
    });

    test('sizes, previews and no periodic updates', () {
      final large = read(
        'android/app/src/main/res/xml/cycle_widget_large_info.xml',
      );
      final small = read(
        'android/app/src/main/res/xml/cycle_widget_small_info.xml',
      );
      expect(large, contains('android:targetCellWidth="4"'));
      expect(large, contains('android:targetCellHeight="2"'));
      expect(small, contains('android:targetCellWidth="2"'));
      expect(small, contains('android:targetCellHeight="2"'));
      for (final info in [large, small]) {
        expect(info, contains('android:updatePeriodMillis="0"'));
        expect(info, contains('android:previewLayout="@layout/'));
        expect(info, contains('android:previewImage="@drawable/'));
      }
    });

    test('Vietnamese labels with no fertility words', () {
      final strings = read('android/app/src/main/res/values/strings.xml');
      final widgetStrings = RegExp(
        r'<string name="cycle_widget_\w+">([^<]*)</string>',
      ).allMatches(strings).map((m) => m.group(1)!.toLowerCase()).toList();
      expect(widgetStrings, isNotEmpty);
      expect(widgetStrings, containsAll(['t2', 't7', 'cn']));
      for (final text in widgetStrings) {
        for (final word in _fertilityWords) {
          expect(text.contains(word), isFalse, reason: text);
        }
      }
      for (final layout in [
        'cycle_widget_large',
        'cycle_widget_small',
        'cycle_widget_day',
        'cycle_widget_large_preview',
        'cycle_widget_small_preview',
      ]) {
        final xml = read('android/app/src/main/res/layout/$layout.xml');
        final texts = RegExp(r'android:text="([^"@]*)"').allMatches(xml);
        for (final m in texts) {
          expect(
            RegExp(r'^\d+$').hasMatch(m.group(1)!),
            isTrue,
            reason: layout,
          );
        }
      }
    });
  });

  group('widget colours', () {
    final light = _androidColors('android/app/src/main/res/values/colors.xml');
    final dark = _androidColors(
      'android/app/src/main/res/values-night/colors.xml',
    );

    Map<String, Color> tokens(ColorScheme scheme) {
      final semantic = AppSemanticColors.of(scheme);
      return {
        'cycle_widget_background': scheme.surfaceContainerLow,
        'cycle_widget_on_background': scheme.onSurface,
        'cycle_widget_on_background_variant': scheme.onSurfaceVariant,
        'cycle_widget_today': scheme.primaryContainer,
        'cycle_widget_on_today': scheme.onPrimaryContainer,
        'cycle_widget_period': scheme.error,
        'cycle_widget_fertile': semantic.info,
        'cycle_widget_ovulation': semantic.warning,
      };
    }

    for (final (name, colors, scheme) in [
      ('light', light, AppTheme.lightColorScheme),
      ('dark', dark, AppTheme.darkColorScheme),
    ]) {
      test('$name values mirror the app tokens', () {
        final expected = tokens(scheme);
        final widgetColors = {
          for (final e in colors.entries)
            if (e.key.startsWith('cycle_widget_')) e.key: e.value,
        };
        expect(widgetColors.keys.toSet(), expected.keys.toSet());
        for (final MapEntry(:key, :value) in expected.entries) {
          expect(
            widgetColors[key]!.toARGB32(),
            value.toARGB32(),
            reason: '$name $key',
          );
        }
      });

      test('$name text >= 4.5:1 and marks >= 3:1', () {
        final background = colors['cycle_widget_background']!;
        for (final text in [
          'cycle_widget_on_background',
          'cycle_widget_on_background_variant',
        ]) {
          expect(
            _contrast(colors[text]!, background),
            greaterThanOrEqualTo(4.5),
            reason: '$name $text',
          );
        }
        expect(
          _contrast(
            colors['cycle_widget_on_today']!,
            colors['cycle_widget_today']!,
          ),
          greaterThanOrEqualTo(4.5),
        );
        for (final mark in [
          'cycle_widget_period',
          'cycle_widget_fertile',
          'cycle_widget_ovulation',
        ]) {
          expect(
            _contrast(colors[mark]!, background),
            greaterThanOrEqualTo(3),
            reason: '$name $mark',
          );
        }
      });
    }

    test('widget resources use the widget colours only', () {
      final dir = Directory('android/app/src/main/res');
      final files = dir.listSync(recursive: true).whereType<File>().where((f) {
        final name = f.uri.pathSegments.last;
        return name.startsWith('cycle_widget') || name.startsWith('cycle_mark');
      }).toList();
      expect(files.length, greaterThanOrEqualTo(13));
      for (final file in files) {
        final xml = file.readAsStringSync();
        final name = file.uri.pathSegments.last;
        expect(
          RegExp(r'"#[0-9A-Fa-f]{3,8}"').hasMatch(xml),
          isFalse,
          reason: name,
        );
        for (final m in RegExp(r'@color/(\w+)').allMatches(xml)) {
          expect(m.group(1), startsWith('cycle_widget_'), reason: name);
        }
      }
    });
  });

  group('one source', () {
    test('Chu kỳ marks days with the function the widget plan uses', () {
      final planner = File(
        'lib/features/fertility/screens/fertility_planner_screen.dart',
      ).readAsStringSync();
      expect(planner, contains('CycleMarkerKind.on('));
      expect(planner.contains('isPeriodDay'), isFalse);
    });

    test('rebuilt on the reminder rebuild path, watched from main', () {
      final reminders = File(
        'lib/core/services/fertility_reminder_service.dart',
      ).readAsStringSync();
      expect(
        reminders,
        contains('await CycleWidgetService.refresh(now: now);'),
      );
      expect(reminders, contains('await CycleWidgetService.clear();'));
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains('FertilityReminderService.reschedule()'));
      expect(main, contains('CycleWidgetService.watchDateChanges()'));
    });

    test('nothing is logged, sent or put into SharedPreferences', () {
      final source = File(
        'lib/core/services/cycle_widget_service.dart',
      ).readAsStringSync();
      for (final banned in ['print(', 'AppLogger', 'http', 'analytics']) {
        expect(source.contains(banned), isFalse, reason: banned);
      }
      expect(RegExp(r'prefs\.set').hasMatch(source), isFalse);
    });
  });
}

class _ThrowingBackend implements CycleWidgetBackend {
  @override
  Future<void> save(String plan) => Future.error(MissingPluginException());

  @override
  Future<void> clear() => Future.error(MissingPluginException());
}
