import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../data/content_pack_service.dart';
import '../models/fertile_guidance.dart';
import '../models/fertility_log_model.dart';
import '../models/menstrual_cycle_model.dart';
import 'cycle_marker_kind.dart';
import 'cycle_prediction.dart';
import 'database_service.dart';
import 'fertility_log_service.dart';
import 'fertility_reminder_service.dart';

/// The widget's line on one day: what Hôm nay shows that day.
@immutable
class CycleWidgetDay {
  /// 1 on the first day of the last recorded period.
  final int cycleDay;
  final FertilityLevel level;

  const CycleWidgetDay(this.cycleDay, this.level);

  @override
  bool operator ==(Object other) =>
      other is CycleWidgetDay &&
      other.cycleDay == cycleDay &&
      other.level == level;

  @override
  int get hashCode => Object.hash(cycleDay, level);

  @override
  String toString() => 'CycleWidgetDay($cycleDay, ${level.name})';
}

/// Day states of the Android home-screen widget, precomputed so the widget
/// stays correct without running Dart: it picks today's entry at midnight.
///
/// Every entry is what [CyclePrediction.compute] gives on that day with the
/// data recorded now, so Hôm nay and Chu kỳ agree with it on every day. The
/// horizon is the reach of the fertile notifications: they take
/// [FertilityReminderService.horizonCycles] cycles, starting with the next
/// one once this cycle's window has passed, so it ends on the latest period
/// of the cycle that many after the current one. Days that are late or stale
/// on that day (and days past the horizon) have no entry: the widget then
/// asks the user to open the app. With no new period recorded, every day
/// after the expected period is late, so in practice only the current cycle
/// has entries.
@immutable
class CycleWidgetPlan {
  /// Today and the next 6 days on the large widget.
  static const int stripDays = 7;

  /// Format of [toStored], read by `CycleWidget.kt`.
  static const int storedVersion = 1;

  /// The day the plan was made on.
  final DateTime firstDay;

  /// Last day of the horizon; null without cycles.
  final DateTime? lastDay;

  /// Days with a current estimate, by [key].
  final Map<String, CycleWidgetDay> days;

  /// The Chu kỳ mark of every day the strip can show, by [key].
  final Map<String, CycleMarkerKind> marks;

  const CycleWidgetPlan._(this.firstDay, this.lastDay, this.days, this.marks);

  /// `2026-12-07`, as `LocalDate.toString()` on Android.
  static String key(DateTime day) => FertilityLogModel.dayKey(day);

  CycleWidgetDay? dayOn(DateTime day) => days[key(day)];
  CycleMarkerKind? markOn(DateTime day) => marks[key(day)];

  /// [positiveLhDays] as for [CyclePrediction.compute].
  factory CycleWidgetPlan.build(
    List<MenstrualCycleModel> cycles, {
    required DateTime today,
    Iterable<DateTime> positiveLhDays = const [],
  }) {
    final first = CycleStats.dateOnly(today);
    final calendar = CyclePrediction.compute(cycles, today: first);
    if (calendar == null) {
      return CycleWidgetPlan._(first, null, const {}, const {});
    }
    final last = calendar
        .laterCycle(FertilityReminderService.horizonCycles)
        .latestPeriod;
    final lastStart = CycleStats.dateOnly(
      CycleStats.sortedByStart(cycles).last.startDate,
    );
    final positives = positiveLhDays.toList();

    final days = <String, CycleWidgetDay>{};
    final marks = <String, CycleMarkerKind>{};
    for (
      var day = first;
      !day.isAfter(last);
      day = CycleStats.addDays(day, 1)
    ) {
      final prediction = CyclePrediction.compute(
        cycles,
        today: day,
        positiveLhDays: positives,
      )!;
      // Null while late or stale: the app then asks about the period.
      final level = prediction.todayLevel;
      final cycleDay = CycleStats.daysBetween(lastStart, day) + 1;
      if (level == null || cycleDay < 1) continue;
      days[key(day)] = CycleWidgetDay(cycleDay, level);
      for (var offset = 0; offset < stripDays; offset++) {
        final shown = CycleStats.addDays(day, offset);
        final mark = CycleMarkerKind.on(
          shown,
          cycles: cycles,
          prediction: prediction,
        );
        if (mark == null) {
          marks.remove(key(shown));
        } else {
          marks[key(shown)] = mark;
        }
      }
    }
    return CycleWidgetPlan._(first, last, days, marks);
  }

  /// What `CycleWidget.kt` stores and shows. Kín đáo keeps the cycle day and
  /// the marks only, so no fertility word is ever stored for the widget;
  /// Đầy đủ adds the level as the Hôm nay card words it.
  Map<String, Object> toStored(
    FertilityNotificationStyle style,
    FertileGuidance guidance,
  ) {
    final full = style == FertilityNotificationStyle.full && !guidance.isEmpty;
    return {
      'v': storedVersion,
      'days': {
        for (final MapEntry(:key, :value) in days.entries)
          key: {
            'title': CycleWidgetService.cycleDayText(value.cycleDay),
            if (full) 'level': guidance.levelText(value.level),
            if (full)
              'line':
                  '${guidance.text('title')}: '
                  '${guidance.levelText(value.level)}',
          },
      },
      'marks': {
        for (final MapEntry(:key, :value) in marks.entries) key: value.name,
      },
      if (full) 'levelTitle': guidance.text('title'),
      if (full)
        'markLabels': {
          for (final kind in marks.values.toSet()) kind.name: kind.label,
        },
    };
  }
}

/// What the widget needs from the platform; replaced in tests.
abstract class CycleWidgetBackend {
  /// Stores [plan] (JSON of [CycleWidgetPlan.toStored]) and redraws.
  Future<void> save(String plan);

  /// Deletes the stored plan; the widget then shows only 'MomCare+'.
  Future<void> clear();
}

/// Android: `CycleWidget.kt`, over the reminder channel. The reply is not
/// awaited: messages reach the platform in the order sent, and nothing that
/// rebuilds the reminders or switches mode should wait for the widget.
class _AndroidCycleWidgetBackend implements CycleWidgetBackend {
  const _AndroidCycleWidgetBackend();

  static void _send(String method, [Object? arguments]) {
    unawaited(
      FertilityReminderService.channel
          .invokeMethod<void>(method, arguments)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  @override
  Future<void> save(String plan) async =>
      _send('setCycleWidget', {'plan': plan});

  @override
  Future<void> clear() async => _send('clearCycleWidget');
}

/// iOS has no widget (it needs a Mac to build).
class _NoCycleWidgetBackend implements CycleWidgetBackend {
  const _NoCycleWidgetBackend();

  @override
  Future<void> save(String plan) async {}

  @override
  Future<void> clear() async {}
}

/// Keeps the Android cycle widget's stored plan current. Rebuilt by
/// [FertilityReminderService.reschedule] (app start, period and log changes,
/// an LH test, the style setting), on switching mode, on consent and on a
/// new day; deleted on delete-all and on leaving pre-pregnancy. Nothing
/// here is logged.
class CycleWidgetService {
  const CycleWidgetService._();

  /// 'Ngày 12 của chu kỳ'.
  static String cycleDayText(int day) => 'Ngày $day của chu kỳ';

  /// Under the Đầy đủ / Kín đáo choice on Chu kỳ: the style is also the
  /// privacy setting of the widget.
  static const String styleScope =
      'Áp dụng cho thông báo và tiện ích Lịch chu kỳ trên màn hình chính.';

  /// What each style shows on the widget. Neutral UI text, no new estimate.
  static const String styleWidgetNote =
      'Trên tiện ích, Kín đáo chỉ hiện ngày của chu kỳ và các dấu như trên '
      'lịch; Đầy đủ hiện thêm khả năng thụ thai hôm nay (ước tính).';

  /// Replaced in tests.
  @visibleForTesting
  static CycleWidgetBackend backend =
      defaultTargetPlatform == TargetPlatform.android
      ? const _AndroidCycleWidgetBackend()
      : const _NoCycleWidgetBackend();

  /// Each refresh or clear takes a number; a refresh that a newer call
  /// overtook while it read the settings sends nothing.
  static int _generation = 0;

  /// The day the stored plan was made on.
  static DateTime? _builtDay;

  /// Cycle information is shown only past the app's gates, in pre-pregnancy.
  static Future<bool> _isShown() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(AppConstants.disclaimerAcceptedVersionKey) ==
            AppConstants.disclaimerVersion &&
        (prefs.getBool(AppConstants.onboardingKey) ?? false) &&
        prefs.getString(AppConstants.appModeKey) == 'prePregnancy';
  }

  /// Rebuilds the plan from the stored data, or deletes it when cycle
  /// information must not be shown. Never throws.
  static Future<void> refresh({DateTime? now}) async {
    final generation = ++_generation;
    try {
      final shown = await _isShown();
      if (generation != _generation) return;
      if (!shown) {
        _builtDay = null;
        await backend.clear();
        return;
      }
      final moment = now ?? DateTime.now();
      final List<MenstrualCycleModel> cycles =
          Hive.isBoxOpen(AppConstants.menstrualCycleBox)
          ? DatabaseService.getAllMenstrualCycles()
          : const [];
      final plan = CycleWidgetPlan.build(
        cycles,
        today: moment,
        positiveLhDays: FertilityLogService.positiveLhDays(),
      );
      _builtDay = plan.firstDay;
      await backend.save(
        jsonEncode(
          plan.toStored(
            FertilityReminderService.load().style,
            ContentPackService.fertileGuidance,
          ),
        ),
      );
    } catch (_) {
      // No platform side (tests, iOS): the next rebuild tries again.
    }
  }

  /// Deletes the stored plan. Never throws.
  static Future<void> clear() async {
    ++_generation;
    _builtDay = null;
    try {
      await backend.clear();
    } catch (_) {
      // No platform side.
    }
  }

  /// On return to the app: a new day rebuilds the plan, so its horizon
  /// moves with the date.
  @visibleForTesting
  static Future<void> onResumed({DateTime? now}) async {
    final built = _builtDay;
    if (built == null) return;
    final today = CycleStats.dateOnly(now ?? DateTime.now());
    if (today != built) await refresh(now: now);
  }

  static AppLifecycleListener? _lifecycle;

  /// Starts [onResumed]; on the boot path, after the first frame.
  static void watchDateChanges() {
    _lifecycle ??= AppLifecycleListener(onResume: () => unawaited(onResumed()));
  }
}
