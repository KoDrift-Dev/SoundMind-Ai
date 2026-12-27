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

  group('same-song dedupe', () {
    test('Afreen Afreen variants are one song', () {
      expect(isSameSongTitle('Afreen Afreen', 'Afreen Afreen NEW Dance'), isTrue);
      expect(isSameSongTitle('Afreen Afreen', 'Afreen Afreen | Official Video'), isTrue);
      expect(isSameSongTitle('Afreen Afreen', 'x ~ Afreen Afreen anime'), isTrue);
      expect(isSameSongTitle('Afreen Afreen', 'Kahani Suno 2.0'), isFalse);
    });
    test('same song from different channels is one song (Kadi Takre)', () {
      // Screenshot 26 Dec: queue had Kadi Takre 3x from 3 channels.
      expect(
          isSameSongTitle('KADI TAKRE - NUSRAT FATEH ALI KHAN',
              'Kadi Takre Te Haal Suna',
              artistA: 'ARSH BEATZ', artistB: 'Mateen Bhat'),
          isTrue);
      expect(
          isSameSongTitle('KADI TAKRE - NUSRAT FATEH ALI KHAN',
              'KADI TAKRE - NUSRAT FATEH ALI KHAN',
              artistA: 'ARSH BEATZ', artistB: 'Qawali X'),
          isTrue);
      // Different song by the same singer must NOT collapse.
      expect(
          isSameSongTitle('KADI TAKRE - NUSRAT FATEH ALI KHAN',
              'INJH VICHRE - Nusrat Fateh Ali Khan',
              artistA: 'ARSH BEATZ', artistB: 'Prod Synth'),
          isFalse);
      expect(
          isSameSongTitle('Atif Aslam - Aadat', 'Atif Aslam - Tajdar e Haram',
              artistA: 'Atif Aslam', artistB: 'Atif Aslam'),
          isFalse);
      expect(isSameSongTitle('Tum Hi Ho', 'Tum Hi Aana'), isFalse);
      final pool = [
        const _Song('Kadi Takre Te Haal Suna', 'Mateen Bhat'),
        const _Song('KADI TAKRE - NUSRAT FATEH ALI KHAN', 'Qawali X'),
        const _Song('INJH VICHRE - Nusrat Fateh Ali Khan', 'Prod Synth'),
        const _Song('Pasoori', 'Ali Sethi'),
        const _Song('Tu Jhoom', 'Abida Parveen'),
      ];
      final picked = pickDiverseArtists(pool,
          artistOf: (s) => s.artist, count: 3,
          titleOf: (s) => s.title,
          avoidTitles: ['KADI TAKRE - NUSRAT FATEH ALI KHAN']);
      expect(picked.map((s) => s.title), [
        'INJH VICHRE - Nusrat Fateh Ali Khan',
        'Pasoori',
        'Tu Jhoom'
      ]);
    });
    test('queue excludes current variants and repeats, mixes artists', () {
      final pool = [
        const _Song('Afreen Afreen', 'Rahat Fateh Ali Khan'),
        const _Song('Afreen Afreen NEW Dance', 'Someone'),
        const _Song('Kahani Suno', 'Kaifi Khalil'),
        const _Song('Kahani Suno 2.0', 'Kaifi Khalil'),
        const _Song('Pasoori', 'Ali Sethi'),
        const _Song('Tu Jhoom', 'Abida Parveen'),
      ];
      final picked = pickDiverseArtists(pool,
          artistOf: (s) => s.artist, count: 3,
          titleOf: (s) => s.title, avoidTitles: ['Afreen Afreen']);
      expect(picked.map((s) => s.title),
          ['Kahani Suno', 'Pasoori', 'Tu Jhoom']);
    });
  });

  group('isPlayedSong history exclusion', () {
    test('played song blocked from another channel, new song allowed', () {
      final played = [
        (title: 'KADI TAKRE - NUSRAT FATEH ALI KHAN', artist: 'ARSH BEATZ'),
        (title: 'Afreen Afreen | Official Video', artist: 'Coke Studio'),
      ];
      expect(isPlayedSong('Kadi Takre Te Haal Suna', 'Mateen Bhat', played),
          isTrue);
      expect(isPlayedSong('Afreen Afreen NEW', 'Some Channel', played),
          isTrue);
      expect(isPlayedSong('Injh Vichre - Nusrat Fateh Ali Khan', 'Prod Synth', played),
          isFalse);
      expect(isPlayedSong('Tum Hi Ho', 'Arijit Singh', played), isFalse);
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

  group('non-stop auto-next query plan', () {
    test('selected genres first, universal fallback always present', () {
      final plan = buildAutoNextQueryPlan(
        genreQueries: ['qawali hits', 'punjabi hits'],
        personalizedQueries: ['atif similar'],
      );
      expect(plan.first, 'qawali hits');
      expect(plan, contains('latest Bollywood Pakistani trending songs mix'));
      expect(plan.toSet().length, plan.length);
    });
    test('attempt rotates genres so queue is not trapped in one', () {
      final plan = buildAutoNextQueryPlan(
        genreQueries: ['qawali hits', 'punjabi hits'],
        attempt: 1,
      );
      expect(plan.first, 'punjabi hits');
    });
    test('no genre = universal mix, never empty', () {
      expect(buildAutoNextQueryPlan(), isNotEmpty);
    });
    test('deeper pages on later attempts', () {
      expect(autoNextPageForAttempt(0), 1);
      expect(autoNextPageForAttempt(1), 2);
      expect(autoNextPageForAttempt(4), 1);
    });
  });
}
