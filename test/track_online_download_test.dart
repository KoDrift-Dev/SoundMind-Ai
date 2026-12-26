import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/models/track.dart';

void main() {
  group('Track.isOnlineTrack (download option visibility)', () {
    test('online track stays online after favorite rewrites filePath', () {
      // Regression: player screen download button vanished on favorite tap.
      // AudioRepository.toggleFavoriteTrack inserts the online track into
      // the DB and sets filePath = 'online:<onlineId>'.
      final track = Track(
        title: 'Online Song',
        artist: 'Artist',
        onlineId: 'abc123',
        isMusic: true,
      );
      expect(track.isOnlineTrack, isTrue);

      track.isFavorite = true;
      track.filePath = 'online:abc123';
      expect(track.isOnlineTrack, isTrue);
    });

    test('online:// form (M3U import) counts as online', () {
      final track = Track(
        title: 'Imported Song',
        artist: 'Artist',
        filePath: 'online://xyz789',
        isMusic: true,
      );
      expect(track.isOnlineTrack, isTrue);
    });

    test('stream URL counts as online', () {
      final track = Track(
        title: 'Stream Song',
        artist: 'Artist',
        filePath: 'https://example.com/stream?id=1',
        isMusic: true,
      );
      expect(track.isOnlineTrack, isTrue);
    });

    test('offline = local/downloaded file only (All Songs)', () {
      final local = Track(
        id: 1,
        title: 'Local',
        artist: 'Artist',
        filePath: '/storage/emulated/0/Music/song.mp3',
        isMusic: true,
      );
      final downloaded = Track(
        title: 'Downloaded',
        artist: 'Artist',
        onlineId: 'abc123',
        filePath: '/data/user/0/app/downloads/song.m4a',
        isDownloaded: true,
        isMusic: true,
      );
      final onlineFav = Track(
        title: 'Online Fav',
        artist: 'Artist',
        onlineId: 'abc123',
        filePath: 'online:abc123',
        isFavorite: true,
        isMusic: true,
      );
      final stream = Track(
        title: 'Stream',
        artist: 'Artist',
        filePath: 'https://example.com/stream?id=1',
        isMusic: true,
      );
      expect(local.isOfflineTrack, isTrue);
      expect(downloaded.isOfflineTrack, isTrue);
      expect(onlineFav.isOfflineTrack, isFalse);
      expect(stream.isOfflineTrack, isFalse);
    });

    test('local file is not online', () {
      final track = Track(
        id: 1,
        title: 'Local Song',
        artist: 'Artist',
        filePath: '/storage/emulated/0/Music/song.mp3',
        isMusic: true,
      );
      expect(track.isOnlineTrack, isFalse);
    });
  });
}
