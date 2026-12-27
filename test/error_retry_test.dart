import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/services/audio_player_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('error auto-retry backoff is paced and bounded', () {
    expect(AudioPlayerService.errorAutoRetryDelay(0),
        const Duration(seconds: 5));
    expect(AudioPlayerService.errorAutoRetryDelay(1),
        const Duration(seconds: 15));
    expect(AudioPlayerService.errorAutoRetryDelay(2),
        const Duration(seconds: 30));
    // After that the manual Retry button stays; no hammer loop.
    expect(AudioPlayerService.errorAutoRetryDelay(3), isNull);
  });

  test('retry with no current track is a safe no-op', () async {
    final service = AudioPlayerService.instance;
    service.currentPlaylist = [];
    expect(await service.retryCurrentTrack(), isFalse);
  });
}
