import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/core/helpers/greeting_helper.dart';

void main() {
  test('greeting matches time of day', () {
    DateTime at(int hour) => DateTime(2026, 12, 26, hour);
    expect(GreetingHelper.forCurrentTime(at(6)), 'Good Morning');
    expect(GreetingHelper.forCurrentTime(at(11)), 'Good Morning');
    expect(GreetingHelper.forCurrentTime(at(12)), 'Good Afternoon');
    expect(GreetingHelper.forCurrentTime(at(16)), 'Good Afternoon');
    expect(GreetingHelper.forCurrentTime(at(17)), 'Good Evening');
    expect(GreetingHelper.forCurrentTime(at(20)), 'Good Evening');
    expect(GreetingHelper.forCurrentTime(at(21)), 'Good Night');
    expect(GreetingHelper.forCurrentTime(at(23)), 'Good Night');
    expect(GreetingHelper.forCurrentTime(at(2)), 'Good Night');
  });

  test('vibe line is mazay wala, time-aware and stable within a day', () {
    DateTime at(int hour) => DateTime(2026, 12, 27, hour);
    for (final h in [6, 13, 18, 23]) {
      final line = GreetingHelper.vibeLine(at(h));
      expect(line, isNotEmpty);
      expect(line, isNot(contains('Good')));
      // Same day, same line — no flicker between rebuilds.
      expect(GreetingHelper.vibeLine(at(h)), line);
    }
    // Rotates across days.
    final week = {
      for (var d = 20; d < 27; d++)
        GreetingHelper.vibeLine(DateTime(2026, 12, d, 18)),
    };
    expect(week.length, greaterThan(1));
  });
}
