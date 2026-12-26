import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/services/youtube_service.dart';

void main() {
  test('cool period message is a break, not a stream error', () {
    final msg = YoutubeService.coolPeriodMessage(const Duration(minutes: 2));
    expect(msg, contains('short break'));
    expect(msg, contains('about 2 minutes'));
    expect(msg, contains('resume automatically'));
    expect(msg, contains('Offline songs still work'));
    expect(msg.toLowerCase(), isNot(contains('error')));
  });

  test('cool period message rounds up to whole minutes', () {
    expect(
      YoutubeService.coolPeriodMessage(const Duration(seconds: 30)),
      contains('about a minute'),
    );
    expect(
      YoutubeService.coolPeriodMessage(const Duration(minutes: 4, seconds: 10)),
      contains('about 5 minutes'),
    );
  });
}
