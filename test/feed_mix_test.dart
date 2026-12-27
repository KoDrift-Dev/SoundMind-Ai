import 'package:flutter_test/flutter_test.dart';
import 'package:soundmindai/services/feed_mix.dart';
import 'package:soundmindai/services/taste_profile_service.dart';
import 'package:soundmindai/services/youtube_service.dart';

typedef Song = ({String id, String title, String artist, String genre});

const _words = [
  'amber', 'breeze', 'cobalt', 'dune', 'ember', 'fjord', 'garnet',
  'harbor', 'indigo', 'jasper', 'keepsake', 'lagoon', 'marble',
  'nectar', 'onyx', 'prairie', 'quartz', 'riverine', 'saffron',
  'tundra',
];

Song song(String genre, int n, {String? artist}) => (
      id: '$genre-$n',
      title:
          '${genre.replaceAll(' ', '')}${_words[n % _words.length]} ${_words[(n * 7 + 3) % _words.length]}${genre.replaceAll(' ', '')}',
      artist: artist ?? '$genre Singer $n',
      genre: genre,
    );

Map<String, List<Song>> poolsFor(List<String> genres, {int each = 20}) => {
      for (final g in genres) g: [for (var i = 0; i < each; i++) song(g, i)],
    };

List<Song> mix(Map<String, List<Song>> pools, List<String> order,
        {Set<String> seen = const {}, int limit = 120, int minKeep = 0}) =>
    interleaveGenrePools(
      poolsByGenre: pools,
      genreOrder: order,
      idOf: (t) => t.id,
      titleOf: (t) => t.title,
      artistOf: (t) => t.artist,
      seenIds: seen,
      limit: limit,
      minKeep: minKeep,
    );

const eligible = [
  'Bollywood', 'Punjabi', 'Coke Studio', 'Qawali', 'Sufi', 'Ghazal',
  'Slow and Reverb', 'Lo-fi', 'Hollywood', 'Pop', 'Hip Hop', 'Rock',
  'Indie', 'Acoustic', 'Folk', 'Classical', 'Jazz', 'EDM', 'R&B',
  'Trap', 'Instrumental', 'Ambient', 'Devotional',
];

void main() {
  group('user situations', () {
    test('3 genres selected: whole feed is those 3 interleaved', () {
      final picks = ['Punjabi', 'Coke Studio', 'Qawali'];
      final effective = effectiveFeedGenres(
          preferredGenres: picks, eligibleGenres: eligible);
      expect(effective, picks);
      final window = genreWindow(effective, rotation: 0);
      expect(window.toSet(), picks.toSet());
      final feed = mix(poolsFor(picks), window, limit: 30);
      // A B C A B C ... every section slice contains all 3 genres.
      expect(feed.take(3).map((t) => t.genre).toSet(), picks.toSet());
      for (final section in allocateSections(feed, const [6, 12, 12])) {
        expect(section.map((t) => t.genre).toSet(), picks.toSet());
      }
      final counts = <String, int>{};
      for (final t in feed) {
        counts[t.genre] = (counts[t.genre] ?? 0) + 1;
      }
      expect(counts.values.toSet(), {10});
    });

    test('1 genre selected: feed is only that genre', () {
      final effective = effectiveFeedGenres(
          preferredGenres: const ['Ghazal'], eligibleGenres: eligible);
      expect(effective, ['Ghazal']);
      expect(genreWindow(effective, rotation: 5), ['Ghazal']);
    });

    test('7 genres selected: windows rotate, every genre gets a turn',
        () {
      final picks = eligible.take(7).toList();
      final covered = <String>{};
      for (var rotation = 0; rotation < 4; rotation++) {
        final window = genreWindow(picks, rotation: rotation);
        expect(window.length, 4);
        expect(window.every(picks.contains), isTrue);
        covered.addAll(window);
      }
      expect(covered, picks.toSet());
    });

    test('universal: all genres mix over refreshes, no devotional push',
        () {
      final effective = effectiveFeedGenres(
          preferredGenres: const [], eligibleGenres: eligible);
      expect(effective, isNot(contains('Devotional')));
      expect(effective.length, eligible.length - 1);
      final covered = <String>{};
      for (var rotation = 0; rotation < 8; rotation++) {
        covered.addAll(genreWindow(effective, rotation: rotation));
      }
      expect(covered, effective.toSet());
    });

    test('explicit Devotional pick is honoured', () {
      expect(
        effectiveFeedGenres(
            preferredGenres: const ['Devotional'],
            eligibleGenres: eligible),
        ['Devotional'],
      );
    });

    test('refresh: seen songs excluded, query variant changes', () {
      final picks = ['Bollywood', 'Punjabi', 'Coke Studio'];
      final first = mix(poolsFor(picks), picks, limit: 18);
      final seen = first.map((t) => t.id).toSet();
      final refreshed =
          mix(poolsFor(picks), picks, seen: seen, limit: 18, minKeep: 12);
      expect(refreshed.any((t) => seen.contains(t.id)), isFalse);
      expect(genreQueryForRotation('Punjabi', 0),
          isNot(genreQueryForRotation('Punjabi', 1)));
      final history = mergeSeenHistory(
          seen.toList(), refreshed.map((t) => t.id),
          cap: 20);
      expect(history.length, 20);
      expect(history.first, refreshed.first.id);
    });

    test('sections are disjoint: no song repeats across sections', () {
      final picks = ['Bollywood', 'Punjabi', 'Sufi'];
      final feed = mix(poolsFor(picks), picks, limit: 60);
      final sections = allocateSections(feed, const [18, 24, 18]);
      final ids = sections.expand((s) => s).map((t) => t.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('same artist does not run back-to-back when alternatives exist',
        () {
      final pools = {
        'Punjabi': [
          song('Punjabi', 1, artist: 'Same Singer'),
          song('Punjabi', 2, artist: 'Same Singer'),
          song('Punjabi', 3, artist: 'Other Singer'),
        ],
        'Bollywood': [song('Bollywood', 1), song('Bollywood', 2)],
      };
      final feed = mix(pools, const ['Punjabi', 'Bollywood'], limit: 5);
      for (var i = 1; i < feed.length; i++) {
        expect(feed[i].artist, isNot(feed[i - 1].artist));
      }
    });
  });

  group('Coke Studio singles regression', () {
    test('season titles are songs, not TV episodes', () {
      expect(
        YoutubeService.isLikelyNonMusicTitle(
            'Pasoori | Ali Sethi x Shae Gill | Coke Studio | Season 14',
            targetGenre: 'Coke Studio'),
        isFalse,
      );
      expect(
        YoutubeService.isLikelyNonMusicTitle(
            'Stranger Things Season 4 Episode 1'),
        isTrue,
      );
    });

    test('query variants stay on Coke Studio Pakistan', () {
      final variants = genreQueryVariants('Coke Studio');
      expect(variants.length, greaterThanOrEqualTo(4));
      expect(
          variants.every((q) => q.contains('Coke Studio Pakistan')), isTrue);
      expect(variants.toSet().length, variants.length);
    });

    test('strict filter keeps real Coke Studio songs', () {
      expect(
        TasteProfileService.matchesGenre(
            'Tu Jhoom | Coke Studio Season 14', 'Abida Parveen',
            'Coke Studio'),
        isTrue,
      );
      expect(
        TasteProfileService.matchesGenre(
            'Afreen Afreen', 'Coke Studio Pakistan', 'Coke Studio'),
        isTrue,
      );
    });
  });
}
