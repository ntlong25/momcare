import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:momcare/core/constants/app_constants.dart';
import 'package:momcare/core/models/pregnancy_model.dart';
import 'package:momcare/core/services/maternal_habit_service.dart';
import 'package:momcare/core/services/pregnancy_reminders.dart';
import 'package:momcare/core/services/thai_giao_reminder_service.dart';
import 'package:momcare/core/theme/app_theme.dart';
import 'package:momcare/core/utils/health_validators.dart';
import 'package:momcare/features/appointments/screens/add_appointment_screen.dart';
import 'package:momcare/features/home/widgets/pregnancy_progress_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pregnancy-only reminders', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final cancelled = <int>[];

    setUpAll(AndroidFlutterLocalNotificationsPlugin.registerWith);

    setUp(() {
      cancelled.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'cancel') {
              final args = call.arguments;
              cancelled.add(args is Map ? args['id'] as int : args as int);
            }
            return null;
          });
    });

    Future<void> enableAll(String mode) async {
      SharedPreferences.setMockInitialValues({AppConstants.appModeKey: mode});
      await ThaiGiaoReminderService.save(
        const ThaiGiaoReminderSettings(enabled: true, hour: 20, minute: 0),
      );
      final habit = (await MaternalHabitService.loadHabits()).first;
      await MaternalHabitService.saveHabit(
        habit.copyWith(reminderEnabled: true),
      );
    }

    test('are cancelled in pre-pregnancy mode, settings kept', () async {
      await enableAll('prePregnancy');
      final habit = (await MaternalHabitService.loadHabits()).first;

      await PregnancyReminders.sync();

      expect(cancelled, contains(ThaiGiaoReminderService.notificationId));
      expect(
        cancelled,
        contains(MaternalHabitService.notificationIdFor(habit.id)),
      );
      expect((await ThaiGiaoReminderService.load()).enabled, isTrue);
      expect(
        (await MaternalHabitService.loadHabits()).first.reminderEnabled,
        isTrue,
      );
    });

    test('are not cancelled in pregnancy mode', () async {
      await enableAll('pregnancy');
      try {
        await PregnancyReminders.sync();
      } catch (_) {
        // No time zone or plugin in unit tests; only the cancel matters.
      }
      expect(
        cancelled,
        isNot(contains(ThaiGiaoReminderService.notificationId)),
      );
    });

    test('app start and mode switch both go through the sync', () {
      final main = File('lib/main.dart').readAsStringSync();
      final mode = File(
        'lib/core/providers/app_mode_provider.dart',
      ).readAsStringSync();
      expect(main, contains('PregnancyReminders.sync()'));
      expect(main, isNot(contains('ThaiGiaoReminderService')));
      expect(mode, contains('PregnancyReminders.sync()'));
    });
  });

  Widget app(Widget home) => ProviderScope(
    child: MaterialApp(theme: AppTheme.light(), home: home),
  );

  group('appointments', () {
    testWidgets('a past suggestion moves to tomorrow 8:00', (tester) async {
      final now = DateTime.now();
      await tester.pumpWidget(
        app(
          AddAppointmentScreen(
            initialTitle: 'Khám',
            initialDate: now.subtract(const Duration(days: 2)),
          ),
        ),
      );
      final t = DateTime(now.year, now.month, now.day + 1);
      expect(find.text('${t.day}/${t.month}/${t.year}'), findsOneWidget);
    });

    testWidgets('a time that is over cannot be saved', (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      // Without a prefill the form starts at a fixed time today.
      await tester.pumpWidget(app(const AddAppointmentScreen()));
      final state = tester.state(find.byType(AddAppointmentScreen)) as dynamic;
      state.setSelectionForTest(
        DateTime.now().subtract(const Duration(hours: 1)),
      );
      await tester.enterText(find.byType(TextFormField).first, 'Khám');
      await tester.tap(find.text('Lưu lịch hẹn'));
      await tester.pump();
      expect(find.textContaining('Giờ hẹn đã qua'), findsOneWidget);
      expect(find.byType(AddAppointmentScreen), findsOneWidget);
    });

    test('reminder text names the time, not "in 1 hour"', () {
      final source = File(
        'lib/core/services/notification_service.dart',
      ).readAsStringSync();
      expect(source, contains(r"body: '$title lúc "));
      expect(source, isNot(contains('_formatLeadTime')));
    });
  });

  testWidgets('progress card shows the same share as days/280', (tester) async {
    final now = DateTime.now();
    final pregnancy = PregnancyModel(
      id: 'p',
      dueDate: DateTime(now.year, now.month, now.day + 157),
      createdAt: now,
      updatedAt: now,
    );
    await tester.pumpWidget(
      app(Scaffold(body: PregnancyProgressCard(pregnancy: pregnancy))),
    );
    final share =
        pregnancy.pregnancyDayAt(now) / PregnancyModel.gestationDays * 100;
    expect(find.text('Hoàn thành ${share.round()}%'), findsOneWidget);
  });

  test('numbers are written the Vietnamese way', () {
    expect(HealthValidators.formatNumber(55), '55');
    expect(HealthValidators.formatNumber(55.5), '55,5');
    expect(HealthValidators.validateHeight('20'), contains('100-250 cm'));
  });

  test('release build never falls back silently to the debug key', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('if (hasUploadKey) "release" else "debug"'));
    expect(
      File('android/.gitignore').readAsStringSync(),
      contains('key.properties'),
    );
  });

  test('published privacy page matches the in-app policy', () {
    final page = File('docs/privacy-policy.html').readAsStringSync();
    final screen = File(
      'lib/features/legal/screens/privacy_policy_screen.dart',
    ).readAsStringSync();
    expect(page, contains('mailto:${AppConstants.supportEmail}'));
    expect(page, isNot(contains('ĐIỀN')));

    // Titles and every body literal of the screen are on the page.
    final sections = RegExp(
      r"title: '([^']+)',\s*body:\s*((?:'[^']*'\s*)+)",
    ).allMatches(screen).toList();
    expect(sections, hasLength(8));
    for (final section in sections) {
      expect(page, contains(section[1]!));
      for (final part in RegExp("'([^']*)'").allMatches(section[2]!)) {
        if (part[1]!.contains(r'${')) continue;
        expect(page, contains(part[1]!));
      }
    }
  });
}
