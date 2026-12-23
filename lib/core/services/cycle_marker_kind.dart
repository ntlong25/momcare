import '../models/menstrual_cycle_model.dart';
import 'cycle_prediction.dart';

/// What a day on the Chu kỳ calendar is marked as. The calendar, its legend,
/// "Dự đoán" and the Android home-screen widget all read it from here.
///
/// [logged] and [intimacy] are small corner marks for what the user wrote
/// down; the others are the one mark under the day number.
enum CycleMarkerKind {
  period('Kỳ kinh'),
  ovulation('Rụng trứng'),
  fertile('Dễ thụ thai'),
  predictedPeriod('Kỳ kinh dự kiến'),
  logged('Đã ghi'),
  intimacy('Ngày gần gũi');

  /// Legend label.
  final String label;

  const CycleMarkerKind(this.label);

  /// The one mark under [date] on the Chu kỳ calendar: a recorded period day
  /// first, then the ranges of [prediction] (null while late or stale, when
  /// only recorded periods are marked).
  static CycleMarkerKind? on(
    DateTime date, {
    required List<MenstrualCycleModel> cycles,
    required CyclePrediction? prediction,
  }) {
    final normalizedDate = DateTime(date.year, date.month, date.day);
    bool within(DateTime start, DateTime end) =>
        !normalizedDate.isBefore(start) && !normalizedDate.isAfter(end);

    for (final cycle in cycles) {
      final start = DateTime(
        cycle.startDate.year,
        cycle.startDate.month,
        cycle.startDate.day,
      );
      final end = cycle.endDate != null
          ? DateTime(
              cycle.endDate!.year,
              cycle.endDate!.month,
              cycle.endDate!.day,
            )
          : start.add(const Duration(days: 5)); // Default 5 days if no end

      if ((normalizedDate.isAtSameMomentAs(start) ||
              normalizedDate.isAfter(start)) &&
          normalizedDate.isBefore(end.add(const Duration(days: 1)))) {
        return period;
      }
    }

    if (prediction == null) return null;
    if (within(prediction.earliestOvulation, prediction.latestOvulation)) {
      return ovulation;
    }
    if (within(prediction.fertileStart, prediction.fertileEnd)) {
      return fertile;
    }
    if (within(prediction.earliestPeriod, prediction.latestPeriod)) {
      return predictedPeriod;
    }
    return null;
  }
}
