import '../constants/app_strings.dart';

/// Time-of-day greeting used on the home screen header.
abstract final class GreetingHelper {
  static String forCurrentTime([DateTime? now]) {
    final hour = (now ?? DateTime.now()).hour;

    // 5am-12pm Morning, 12-5pm Afternoon, 5-9pm Evening,
    // 9pm-5am Night (11pm par "Good Evening" galat tha).
    if (hour >= 5 && hour < 12) return 'Good Morning';
    if (hour >= 12 && hour < 17) return 'Good Afternoon';
    if (hour >= 17 && hour < 21) return 'Good Evening';

    return 'Good Night';
  }

  /// Mazay wala premium vibe line for the home header eyebrow
  /// (27 Dec ask): time-of-day lines that rotate once a day, so
  /// the greeting feels alive without changing on every rebuild.
  static String vibeLine([DateTime? now]) {
    final t = now ?? DateTime.now();
    final hour = t.hour;
    final lines = switch (hour) {
      >= 5 && < 12 => const [
          'Rise & press play',
          'Fresh beats, fresh start',
          'Morning mood, loading',
          'Coffee first, chorus second',
        ],
      >= 12 && < 17 => const [
          'Your afternoon soundtrack',
          'Midday melodies, just for you',
          'Turn the day up a notch',
          'Good vibes on repeat',
        ],
      >= 17 && < 21 => const [
          'Golden hour, golden tunes',
          'Shaam ka mood, set hai',
          'Sunset sounds, sorted',
          'Evening ears, happy heart',
        ],
      _ => const [
          'Late night, loud feelings',
          'Midnight melodies await',
          'Stars out, volume up',
          'Raat bhar, sirf music',
        ],
    };
    final dayOfYear =
        t.difference(DateTime(t.year)).inDays;
    return lines[dayOfYear % lines.length];
  }

  static String indexedMessage(int trackCount) {
    return 'Engine successfully indexed $trackCount local audio files.';
  }

  static String trackCountLabel(int count) => '$count ${AppStrings.tracksSuffix}';
}
