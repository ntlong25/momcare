import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import 'maternal_habit_service.dart';
import 'thai_giao_reminder_service.dart';

/// Thai giáo and habit reminders ("Vitamin trước sinh", "Kiểm tra lịch khám")
/// belong to a pregnancy. Outside pregnancy mode they must stay silent: the
/// user may have switched after a loss.
class PregnancyReminders {
  const PregnancyReminders._();

  /// Schedules the reminders the user enabled, or cancels them in
  /// pre-pregnancy mode. The user's settings are kept either way.
  static Future<void> sync() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(AppConstants.appModeKey) == 'prePregnancy') {
      await ThaiGiaoReminderService.pause();
      await MaternalHabitService.pauseReminders();
    } else {
      await ThaiGiaoReminderService.rescheduleIfEnabled();
      await MaternalHabitService.rescheduleEnabledReminders();
    }
  }
}
