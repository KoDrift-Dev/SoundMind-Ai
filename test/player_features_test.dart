import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/models/track.dart';
import 'package:soundmindai/services/lyrics_service.dart';
import 'package:soundmindai/services/playlist_m3u_service.dart';
import 'package:soundmindai/services/sponsorblock_service.dart';

void main() {
  group('Lyrics', () {
    test('parses LRC with fractions and multi-stamps', () {
      final lines = LyricsService.parseLrc(
          '[00:12.50]First line\n[01:05.123][02:05.00]Chorus\nno stamp');
      expect(lines.length, 3);
      expect(lines[0].time, const Duration(seconds: 12, milliseconds: 500));
      expect(lines[1].text, 'Chorus');
      expect(lines[2].time, const Duration(minutes: 2, seconds: 5));
    });

    test('cleans titles and artists for matching', () {
      expect(LyricsService.cleanTitle('Arijit Singh - Tum Hi Ho (Official Video)'),
          'Tum Hi Ho');
      expect(LyricsService.cleanArtist('Atif Aslam - Topic'), 'Atif Aslam');
      expect(LyricsService.cleanArtist('Someone feat. Other'), 'Someone');
    });
  });

  group('SponsorBlock', () {
    test('finds segment at position, ignores outside', () {
      const segments = [
        SponsorSegment(Duration(seconds: 10), Duration(seconds: 25), 'sponsor'),
        SponsorSegment(Duration(seconds: 100), Duration(seconds: 110), 'selfpromo'),
      ];
      expect(SponsorBlockService.segmentAt(segments, const Duration(seconds: 15))?.category,
          'sponsor');
      expect(SponsorBlockService.segmentAt(segments, const Duration(seconds: 50)), isNull);
      expect(SponsorBlockService.segmentAt(segments, const Duration(seconds: 105))?.category,
          'selfpromo');
    });
  });

  group('Playlist M3U', () {
    test('export then parse round-trips online and local tracks', () {
      final service = PlaylistM3uService.instance;
      final m3u = service.exportPlaylist('Favourites', [
        Track(
          onlineId: 'abc123',
          title: 'Online Song',
          artist: 'Singer',
          duration: 210000,
        ),
        Track(
          filePath: '/storage/music/local.mp3',
          title: 'Local Song',
          artist: 'Local Artist',
          duration: 180000,
        ),
      ]);
      final entries = PlaylistM3uService.parse(m3u);
      expect(entries.length, 2);
      expect(entries[0].onlineId, 'abc123');
      expect(entries[0].title, 'Online Song');
      expect(entries[0].artist, 'Singer');
      expect(entries[1].location, '/storage/music/local.mp3');
      expect(entries[1].onlineId, isNull);
    });
  });
}
