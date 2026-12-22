import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/services/queue_mix.dart';

class _Song {
  final String title;
  final String artist;
  const _Song(this.title, this.artist);
}

void main() {
  group('normalizeArtistName', () {
    test('strips Topic/VEVO and collaboration tails', () {
      expect(normalizeArtistName('Atif Aslam - Topic'), 'atif aslam');
      expect(normalizeArtistName('Arijit Singh VEVO'), 'arijit singh');
      expect(normalizeArtistName('Rahat Fateh Ali Khan x Momina Mustehsan'),
          'rahat fateh ali khan');
      expect(normalizeArtistName('Ali Zafar feat. Someone'), 'ali zafar');
    });
  });

  group('pickDiverseArtists', () {
    final pool = [
      const _Song('S1', 'Atif Aslam'),
      const _Song('S2', 'Atif Aslam - Topic'),
      const _Song('S3', 'Atif Aslam'),
      const _Song('S4', 'Arijit Singh'),
      const _Song('S5', 'Shreya Ghoshal'),
      const _Song('S6', 'Ali Zafar'),
    ];

    test('queue is a mix, not one singer in a row', () {
      final picked = pickDiverseArtists(
        pool,
        artistOf: (s) => s.artist,
        count: 3,
        avoidArtists: {'Atif Aslam'},
      );
      expect(picked.map((s) => s.title), ['S4', 'S5', 'S6']);
    });

    test('seed singer allowed once when alternatives run out', () {
      final picked = pickDiverseArtists(
        pool,
        artistOf: (s) => s.artist,
        count: 4,
        avoidArtists: {'Atif Aslam'},
      );
      expect(picked.map((s) => s.title), ['S4', 'S5', 'S6', 'S1']);
    });

    test('all-same-artist pool still fills the queue', () {
      final picked = pickDiverseArtists(
        pool.take(3).toList(),
        artistOf: (s) => s.artist,
        count: 3,
        avoidArtists: {'Atif Aslam'},
      );
      expect(picked.length, 3);
    });
  });

  group('spreadByArtist', () {
    test('no two consecutive songs by the same artist when avoidable', () {
      final items = [
        const _Song('A1', 'Atif Aslam'),
        const _Song('A2', 'Atif Aslam'),
        const _Song('B1', 'Arijit Singh'),
        const _Song('A3', 'Atif Aslam'),
        const _Song('C1', 'Ali Zafar'),
      ];
      final spread = spreadByArtist(items, artistOf: (s) => s.artist);
      for (var i = 1; i < spread.length; i++) {
        expect(spread[i].artist, isNot(spread[i - 1].artist));
      }
      expect(spread.length, items.length);
    });
  });
}
