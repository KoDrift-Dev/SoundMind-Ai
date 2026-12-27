import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/models/track.dart';
import 'package:soundmindai/services/audio_player_service.dart';
import 'package:soundmindai/services/youtube_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

  test('expired break wording is cleared, real stream errors stay', () {
    final service = AudioPlayerService.instance;
    final stale = Track(
      title: 'Luxury',
      artist: 'Cheema Y',
      onlineId: 'abc',
      resolutionError: YoutubeService.coolPeriodMessage(
          const Duration(minutes: 2)),
    );
    final realError = Track(
      title: 'Other',
      artist: 'Someone',
      onlineId: 'def',
      resolutionError: 'Stream failed to play. Tap Retry.',
    );
    service.currentPlaylist = [stale, realError];
    // No cooldown is running in a fresh session, so last night's
    // break must clear while a genuine stream error remains.
    expect(service.clearStaleCoolPeriodErrors(), isTrue);
    expect(stale.resolutionError, isNull);
    expect(realError.resolutionError, isNotNull);
    expect(AudioPlayerService.isCoolPeriodError(stale.resolutionError),
        isFalse);
    service.currentPlaylist = [];
  });
}
