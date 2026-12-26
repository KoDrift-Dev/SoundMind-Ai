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

  static String indexedMessage(int trackCount) {
    return 'Engine successfully indexed $trackCount local audio files.';
  }

  static String trackCountLabel(int count) => '$count ${AppStrings.tracksSuffix}';
}
